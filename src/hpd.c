/* hpd - low-interaction honeypot listener for an isolated research network.
 *
 * Binds to ONE address and listens on several TCP ports.  For each connection
 * it records the time, the peer's address and MAC, and the bytes the peer
 * sends, presents a fake banner/prompt, then closes.  It NEVER grants access,
 * NEVER starts a shell and NEVER interprets what it receives: input is only
 * ever escaped and written to the log.  It keeps no route anywhere; isolation
 * is enforced by the firewall, and binding to the trap address is a second
 * layer so it can never answer on the management interface.
 *
 *   hpd -a ADDR -l LOGFILE [-m MAXBYTES] PORT:KIND ...
 *     KIND = telnet | ftp | http | ssh | raw
 *
 * Single process, select() based: no fork, so memory stays bounded on 8 MB.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#define MAXPORTS   16
#define MAXCONN    24
#define CAPBYTES   1024      /* most input captured per connection */
#define IDLE_SEC   20        /* close after this long with no data */
#define LIFE_SEC   45        /* and never hold a connection longer */

enum { K_TELNET, K_FTP, K_HTTP, K_SSH, K_RAW };
static const char *knames[] = { "telnet", "ftp", "http", "ssh", "raw" };

struct lport { int fd; int kind; int port; };
struct conn {
	int fd, kind, port;
	time_t start, last;
	int step;                /* prompts sent, for telnet/ftp */
	unsigned char buf[CAPBYTES];
	int len;
	char ip[16];
	int peerport;
};

static struct lport lp[MAXPORTS];
static int nlp;
static struct conn cn[MAXCONN];
static const char *logpath;
static long maxbytes = 262144, written;
static FILE *logf;

static int kind_of(const char *s)
{
	int i;
	for (i = 0; i < 5; i++)
		if (!strcmp(s, knames[i]))
			return i;
	return -1;
}

/* Look the peer's hardware address up in the kernel ARP table. */
static void peer_mac(const char *ip, char *out, int n)
{
	FILE *f = fopen("/proc/net/arp", "r");
	char line[256], a[64], hw[64], dummy[64], mac[64];
	strncpy(out, "unknown", n);
	out[n - 1] = 0;
	if (!f)
		return;
	if (!fgets(line, sizeof line, f)) { fclose(f); return; }   /* header */
	while (fgets(line, sizeof line, f)) {
		/* IP HWtype Flags HWaddress Mask Device */
		if (sscanf(line, "%63s %63s %63s %63s", a, dummy, hw, mac) == 4
		    && !strcmp(a, ip)) {
			strncpy(out, mac, n);
			out[n - 1] = 0;
			break;
		}
	}
	fclose(f);
}

static void rotate(void)
{
	char old[512];
	if (logf)
		fclose(logf);
	snprintf(old, sizeof old, "%s.0", logpath);
	rename(logpath, old);                 /* keep one previous generation */
	logf = fopen(logpath, "w");
	written = 0;
	if (logf)
		chmod(logpath, 0600);
}

static void logline(struct conn *c)
{
	char when[32], mac[32], esc[CAPBYTES * 4 + 1];
	time_t t = time(0);
	struct tm *g = gmtime(&t);
	int i, j = 0;

	strftime(when, sizeof when, "%Y-%m-%dT%H:%M:%SZ", g);
	peer_mac(c->ip, mac, sizeof mac);
	for (i = 0; i < c->len && j < (int)sizeof esc - 5; i++) {
		unsigned char ch = c->buf[i];
		if (ch == '\\' || ch == '"')      esc[j++] = '\\', esc[j++] = ch;
		else if (ch == '\n')              esc[j++] = '\\', esc[j++] = 'n';
		else if (ch == '\r')              esc[j++] = '\\', esc[j++] = 'r';
		else if (ch == '\t')              esc[j++] = '\\', esc[j++] = 't';
		else if (ch >= 32 && ch < 127)    esc[j++] = ch;
		else                              j += sprintf(esc + j, "\\x%02x", ch);
	}
	esc[j] = 0;

	if (!logf || written > maxbytes)
		rotate();
	if (logf) {
		written += fprintf(logf,
			"%s src=%s:%d dport=%d kind=%s mac=%s bytes=%d data=\"%s\"\n",
			when, c->ip, c->peerport, c->port, knames[c->kind], mac, c->len, esc);
		fflush(logf);
	}
}

static void sendz(int fd, const char *s)
{
	int n = strlen(s), off = 0, w;
	while (off < n) {
		w = write(fd, s + off, n - off);
		if (w <= 0)
			break;
		off += w;
	}
}

static void banner(struct conn *c)
{
	switch (c->kind) {
	case K_TELNET:
		sendz(c->fd, "\r\nUnauthorized access is prohibited.\r\n\r\nlogin: ");
		break;
	case K_FTP:
		sendz(c->fd, "220 (vsFTPd 2.3.4)\r\n");
		break;
	case K_SSH:
		sendz(c->fd, "SSH-2.0-OpenSSH_5.1\r\n");
		break;
	/* http and raw say nothing until the peer speaks */
	}
}

/* React to one chunk of input.  Returns 1 when the connection should close. */
static int react(struct conn *c)
{
	if (c->kind == K_TELNET || c->kind == K_FTP) {
		int lines = 0, i;
		for (i = 0; i < c->len; i++)
			if (c->buf[i] == '\n')
				lines++;
		if (lines >= 1 && c->step == 0) {
			c->step = 1;
			sendz(c->fd, c->kind == K_FTP ? "331 Please specify the password.\r\n" : "Password: ");
		}
		if (lines >= 2) {
			sendz(c->fd, c->kind == K_FTP ? "530 Login incorrect.\r\n" : "\r\nLogin incorrect\r\n");
			return 1;
		}
	} else if (c->kind == K_HTTP) {
		if (c->len >= 4 && !memcmp(c->buf + c->len - 4, "\r\n\r\n", 4)) {
			sendz(c->fd,
				"HTTP/1.1 401 Unauthorized\r\n"
				"WWW-Authenticate: Basic realm=\"Router\"\r\n"
				"Content-Type: text/html\r\n"
				"Connection: close\r\n\r\n"
				"<html><head><title>Login</title></head><body>"
				"<h2>Router administration</h2>"
				"<form method=\"post\"><input name=\"user\"><input name=\"pass\" type=\"password\">"
				"<input type=\"submit\"></form></body></html>\r\n");
			return 1;
		}
	}
	return 0;
}

static void closeconn(struct conn *c)
{
	logline(c);
	close(c->fd);
	c->fd = -1;
}

int main(int argc, char **argv)
{
	const char *addr = "0.0.0.0";
	int i, o, on = 1;
	struct in_addr a;

	logpath = "/tmp/honeypot/events.log";
	while ((o = getopt(argc, argv, "a:l:m:")) != -1) {
		if (o == 'a') addr = optarg;
		else if (o == 'l') logpath = optarg;
		else if (o == 'm') maxbytes = atol(optarg);
		else { fprintf(stderr, "usage: hpd -a ADDR -l LOG [-m MAX] PORT:KIND ...\n"); return 2; }
	}
	if (optind >= argc) {
		fprintf(stderr, "usage: hpd -a ADDR -l LOG [-m MAX] PORT:KIND ...\n");
		return 2;
	}
	if (!inet_aton(addr, &a)) { fprintf(stderr, "hpd: bad address %s\n", addr); return 2; }

	signal(SIGPIPE, SIG_IGN);
	for (i = 0; i < MAXCONN; i++)
		cn[i].fd = -1;

	for (; optind < argc && nlp < MAXPORTS; optind++) {
		char *s = argv[optind], *colon = strchr(s, ':');
		int kind = K_RAW, port = atoi(s);
		struct sockaddr_in sin;
		int fd;
		if (colon) {
			kind = kind_of(colon + 1);
			if (kind < 0) { fprintf(stderr, "hpd: bad kind %s\n", colon + 1); return 2; }
		} else if (port == 23 || port == 2323) kind = K_TELNET;
		else if (port == 21) kind = K_FTP;
		else if (port == 80 || port == 8080) kind = K_HTTP;
		else if (port == 22 || port == 2222) kind = K_SSH;

		fd = socket(AF_INET, SOCK_STREAM, 0);
		if (fd < 0) { perror("socket"); return 1; }
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
		memset(&sin, 0, sizeof sin);
		sin.sin_family = AF_INET;
		sin.sin_addr = a;
		sin.sin_port = htons(port);
		if (bind(fd, (struct sockaddr *)&sin, sizeof sin) < 0) {
			fprintf(stderr, "hpd: bind %s:%d: %s\n", addr, port, strerror(errno));
			return 1;                 /* init will respawn us once the address is up */
		}
		listen(fd, 16);
		fcntl(fd, F_SETFL, O_NONBLOCK);
		lp[nlp].fd = fd; lp[nlp].kind = kind; lp[nlp].port = port;
		nlp++;
	}

	for (;;) {
		fd_set rfd;
		struct timeval tv = { 5, 0 };
		int max = 0, r;
		time_t now;

		FD_ZERO(&rfd);
		for (i = 0; i < nlp; i++) { FD_SET(lp[i].fd, &rfd); if (lp[i].fd > max) max = lp[i].fd; }
		for (i = 0; i < MAXCONN; i++)
			if (cn[i].fd >= 0) { FD_SET(cn[i].fd, &rfd); if (cn[i].fd > max) max = cn[i].fd; }

		r = select(max + 1, &rfd, 0, 0, &tv);
		now = time(0);

		if (r > 0) {
			for (i = 0; i < nlp; i++) {
				struct sockaddr_in peer;
				socklen_t pl = sizeof peer;
				int fd, slot;
				if (!FD_ISSET(lp[i].fd, &rfd))
					continue;
				fd = accept(lp[i].fd, (struct sockaddr *)&peer, &pl);
				if (fd < 0)
					continue;
				for (slot = 0; slot < MAXCONN; slot++)
					if (cn[slot].fd < 0)
						break;
				if (slot == MAXCONN) { close(fd); continue; }  /* at capacity */
				fcntl(fd, F_SETFL, O_NONBLOCK);
				memset(&cn[slot], 0, sizeof cn[slot]);
				cn[slot].fd = fd;
				cn[slot].kind = lp[i].kind;
				cn[slot].port = lp[i].port;
				cn[slot].start = cn[slot].last = now;
				strncpy(cn[slot].ip, inet_ntoa(peer.sin_addr), sizeof cn[slot].ip - 1);
				cn[slot].peerport = ntohs(peer.sin_port);
				banner(&cn[slot]);
			}
			for (i = 0; i < MAXCONN; i++) {
				struct conn *c = &cn[i];
				int n, room;
				if (c->fd < 0 || !FD_ISSET(c->fd, &rfd))
					continue;
				room = CAPBYTES - c->len;
				if (room <= 0) { closeconn(c); continue; }
				n = read(c->fd, c->buf + c->len, room);
				if (n <= 0) { if (n == 0 || errno != EAGAIN) closeconn(c); continue; }
				c->len += n;
				c->last = now;
				if (react(c) || c->len >= CAPBYTES)
					closeconn(c);
			}
		}
		for (i = 0; i < MAXCONN; i++) {
			struct conn *c = &cn[i];
			if (c->fd >= 0 && (now - c->last >= IDLE_SEC || now - c->start >= LIFE_SEC))
				closeconn(c);
		}
	}
	return 0;
}
