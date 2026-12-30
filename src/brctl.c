/* Minimal brctl for Linux 2.4: BusyBox's version needs /sys (Linux 2.6+).
 * brctl addbr|delbr BR   addif|delif BR IF   setfd BR SECS   stp BR on|off   show */
#include <net/if.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <linux/sockios.h>
#include <linux/if_bridge.h>

static int fd;

static int dev(const char *br, unsigned long op, unsigned long a, unsigned long b)
{
	unsigned long args[4] = { op, a, b, 0 };
	struct ifreq r;

	memset(&r, 0, sizeof r);
	strncpy(r.ifr_name, br, IFNAMSIZ - 1);
	r.ifr_data = (void *)args;
	return ioctl(fd, SIOCDEVPRIVATE, &r);
}

static int show(void)
{
	int br[16], port[256], n, i, j;
	unsigned long args[3] = { BRCTL_GET_BRIDGES, (unsigned long)br, 16 };
	char name[IFNAMSIZ];

	n = ioctl(fd, SIOCGIFBR, args);
	for (i = 0; i < n; i++) {
		if (!if_indextoname(br[i], name))
			continue;
		printf("%s:", name);
		memset(port, 0, sizeof port);
		dev(name, BRCTL_GET_PORT_LIST, (unsigned long)port, 0);
		for (j = 0; j < 256; j++)
			if (port[j] && if_indextoname(port[j], name))
				printf(" %s", name);
		putchar('\n');
	}
	return n < 0;
}

int main(int c, char **v)
{
	const char *op = c > 1 ? v[1] : "";
	int r = -1;

	fd = socket(AF_INET, SOCK_STREAM, 0);
	if (!strcmp(op, "show"))
		return show();
	if (c == 3 && (!strcmp(op, "addbr") || !strcmp(op, "delbr"))) {
		unsigned long args[3] = { op[0] == 'a' ? BRCTL_ADD_BRIDGE : BRCTL_DEL_BRIDGE, (unsigned long)v[2], 0 };
		r = ioctl(fd, SIOCGIFBR, args);
	} else if (c == 4 && (!strcmp(op, "addif") || !strcmp(op, "delif")))
		r = dev(v[2], op[0] == 'a' ? BRCTL_ADD_IF : BRCTL_DEL_IF, if_nametoindex(v[3]), 0);
	else if (c == 4 && !strcmp(op, "setfd"))	/* unit: 1/100 s */
		r = dev(v[2], BRCTL_SET_BRIDGE_FORWARD_DELAY, atoi(v[3]) * 100, 0);
	else if (c == 4 && !strcmp(op, "stp"))
		r = dev(v[2], BRCTL_SET_BRIDGE_STP_STATE, !strcmp(v[3], "on"), 0);
	else
		fprintf(stderr, "usage: brctl addbr|delbr|addif|delif|setfd|stp|show ...\n");
	if (r < 0)
		perror(op);
	return r < 0;
}
