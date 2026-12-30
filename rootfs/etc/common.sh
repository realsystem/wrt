# Sourced by the scripts in /sbin: settings plus derived names.
export PATH=/sbin:/usr/sbin:/bin:/usr/bin
. /etc/cfg/router.conf          # built-in defaults for anything missing
. /tmp/cfg/router.conf
SWITCH=${SWITCH:-/proc/switch/eth0} WLPROC=${WLPROC:-/proc/net/wl0}
if [ -d $SWITCH ]; then LAN_IF=eth0.0 WAN_IF=eth0.1; else LAN_IF=eth0 WAN_IF=eth1; fi
[ "$MODE" = ap ] && WIFI_ZONE=lan
GUEST=0; [ "$WIFI" = 1 ] && [ "$WIFI_ZONE" != lan ] && [ "$MODE" != honeypot ] && GUEST=1
# Honeypot: switch LAN ports are management; the WAN jack (and optional open
# Wi-Fi) are the trap, in their own bridge with no route anywhere.
TRAP_IF=br-trap
