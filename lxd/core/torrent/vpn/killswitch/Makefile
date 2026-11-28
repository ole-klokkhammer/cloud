LXC := core:torrent
UNIT_DIR := etc/systemd/system
SERVICE_UNIT := killswitch.service

SCRIPT_DIR := usr/local/sbin
SCRIPT := killswitch.sh

.PHONY: deploy block unblock status remove

# Arm the killswitch as early as possible. Independent of wireguard on
# purpose: the rules must be up even when the tunnel is not, so nothing
# here touches wg-quick. 'deploy' is also the re-arm after editing the
# script (it restarts the unit).
# SCOPE: OUTPUT chains only = host-network traffic. The torrent stack uses
# network_mode: host everywhere; containers on a podman bridge would use
# FORWARD and would NOT be covered (measured: they leak the real IP when
# the tunnel drops). Bridge support was tried and deliberately reverted -
# it needed a FORWARD twin chain, policy-routing rules per subnet, relaxed
# rp_filter, and still cost container DNS (aardvark) and tunnel MTU. Keep
# internet-facing apps on host network.
deploy:
	lxc file push $(SERVICE_UNIT) $(LXC)/$(UNIT_DIR)/$(SERVICE_UNIT)
	lxc file push $(SCRIPT) $(LXC)/$(SCRIPT_DIR)/$(SCRIPT)
	lxc exec $(LXC) -- chmod 755 /$(SCRIPT_DIR)/$(SCRIPT)
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl enable $(SERVICE_UNIT)
	lxc exec $(LXC) -- /$(SCRIPT_DIR)/$(SCRIPT) status

# Re-arm (or arm) without a full redeploy.
block:
	lxc exec $(LXC) -- systemctl restart $(SERVICE_UNIT)

# Show the always-on chains.
status:
	lxc exec $(LXC) -- /$(SCRIPT_DIR)/$(SCRIPT) status

# escape hatch: disarm (removes the TORRENT_KS chains and their OUTPUT
# jumps) and sweep any legacy rules, including the pre-service pair that
# once lived in wg0.conf PostUp/PreDown. Re-arm with 'make block'.
unblock:
	lxc exec $(LXC) -- systemctl stop $(SERVICE_UNIT)
	# NB: match substrings, not exact rule text - iptables -S normalises the
	# option order (e.g. prints "-d <lan> -o eth0" for an inserted "-o eth0 -d <lan>").
	lxc exec $(LXC) -- sh -c 'for t in iptables ip6tables; do $$t -S OUTPUT | grep -e "dst-type LOCAL -j REJECT" -e "192.168.10.0/24" -e "fd00:10::/64" | sed "s/^-A/-D/" | while read -r rule; do $$t $$rule; done; done; true'

remove:
	lxc exec $(LXC) -- systemctl disable --now $(SERVICE_UNIT)
	lxc exec $(LXC) -- rm -f /$(UNIT_DIR)/$(SERVICE_UNIT) /$(SCRIPT_DIR)/$(SCRIPT) /etc/default/killswitch /etc/sysctl.d/91-killswitch-bridge.conf
