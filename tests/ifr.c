/* Test helper: rename a network interface. */
#include <net/if.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <linux/sockios.h>
int main(int c, char **v)
{
	struct ifreq r;
	memset(&r, 0, sizeof r);
	strncpy(r.ifr_name, v[1], IFNAMSIZ - 1);
	strncpy(r.ifr_newname, v[2], IFNAMSIZ - 1);
	return ioctl(socket(AF_INET, SOCK_DGRAM, 0), SIOCSIFNAME, &r) != 0;
}
