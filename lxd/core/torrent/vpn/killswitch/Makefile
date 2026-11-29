LXC := core:torrent
UNIT_DIR := etc/systemd/system
SERVICE_UNIT := killswitch.service

SCRIPT_DIR := usr/local/sbin
SCRIPT := killswitch.sh

.PHONY: deploy block unblock status remove

# Arm the killswitch as early as possible. Independent of wireguard on
# purpose: the rules must be up even when the tunnel is not, so nothing
# here touches wg-quick. 'deploy' pushes, enables, then re-arms, so it is also
# the re-arm after editing the script. The script's own 'armed' line lands in
# the journal, not on your terminal, so every target that changes state reads
# the rules back - that is also how a refused arm (IPv6 assert) becomes
# visible instead of leaving the box unshielded.
# SCOPE: the OUTPUT chain covers host-network traffic, which is what the
# stack uses today (measured: a container on a podman bridge leaks the real
# IP when the tunnel drops, because it is forwarded, not locally generated).
# The script also installs a FORWARD twin - but only while a podman bridge
# interface exists, so it is dormant here. Run 'make block' after 'podman
# network create' or a podman restart: netavark inserts its own FORWARD jumps
# at the top too, and one above the twin makes the block inert. 'make status'
# checks the ordering and warns.
deploy:
	lxc file push $(SERVICE_UNIT) $(LXC)/$(UNIT_DIR)/$(SERVICE_UNIT)
	lxc file push $(SCRIPT) $(LXC)/$(SCRIPT_DIR)/$(SCRIPT)
	lxc exec $(LXC) -- chmod 755 /$(SCRIPT_DIR)/$(SCRIPT)
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl enable $(SERVICE_UNIT)
	$(MAKE) block

# Re-arm (or arm) without a full redeploy. The restart is deliberately tolerant
# of failure, with the exit check last: 'start' refuses to arm when its
# preconditions are unmet, and a restart that aborted here would hide the very
# message explaining why.
block:
	-lxc exec $(LXC) -- systemctl restart $(SERVICE_UNIT)
	lxc exec $(LXC) -- journalctl -u $(SERVICE_UNIT) -n 3 --no-pager -o cat
	lxc exec $(LXC) -- /$(SCRIPT_DIR)/$(SCRIPT) status
	@lxc exec $(LXC) -- systemctl is-active --quiet $(SERVICE_UNIT)

# Show the always-on chain.
status:
	lxc exec $(LXC) -- /$(SCRIPT_DIR)/$(SCRIPT) status

# escape hatch: disarm (removes the TORRENT_KS chain and its OUTPUT jump)
# and sweep any legacy rules, including the pre-service pair that
# once lived in wg0.conf PostUp/PreDown. Re-arm with 'make block'.
unblock:
	lxc exec $(LXC) -- systemctl stop $(SERVICE_UNIT)
	# NB: match substrings, not exact rule text - iptables -S normalises the
	# option order (e.g. prints "-d <lan> -o eth0" for an inserted "-o eth0 -d <lan>").
	lxc exec $(LXC) -- sh -c 'iptables -S OUTPUT | grep -e "dst-type LOCAL -j REJECT" -e "192.168.10.0/24" | sed "s/^-A/-D/" | while read -r rule; do iptables $$rule; done; true'
	lxc exec $(LXC) -- /$(SCRIPT_DIR)/$(SCRIPT) status

remove:
	lxc exec $(LXC) -- systemctl disable --now $(SERVICE_UNIT)
	lxc exec $(LXC) -- rm -f /$(UNIT_DIR)/$(SERVICE_UNIT) /$(SCRIPT_DIR)/$(SCRIPT) /etc/default/killswitch
