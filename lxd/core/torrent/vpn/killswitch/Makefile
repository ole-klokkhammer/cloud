LXC := core:torrent
UNIT_DIR := etc/systemd/system
SERVICE_UNIT := killswitch.service

SCRIPT_DIR := usr/local/sbin
SCRIPT := killswitch.sh
IFACE := wg0
# pingable neighbour on the LAN proving the box is blocked, not broken
LAN_TEST ?= 192.168.10.1

.PHONY: deploy block unblock status leaktest remove

# Arm the killswitch as early as possible. Independent of wireguard on
# purpose: the rules must be up even when the tunnel is not, so nothing
# here touches wg-quick. 'deploy' pushes, enables, then re-arms, so it is also
# the re-arm after editing the script. The script's own 'armed' line lands in
# the journal, not on your terminal, so every target that changes state reads
# the rules back - that is also how a refused arm (IPv6 assert) becomes
# visible instead of leaving the box unshielded.
# SCOPE: OUTPUT only, which covers everything in this LXC because every quadlet
# is Network=host. Measured, not assumed: a container on a podman bridge leaks
# the real IP when the tunnel drops, since its traffic is forwarded rather than
# locally generated and never traverses OUTPUT. So keep the quadlets on the host
# network; 'make status' names any that are not.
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

# Behaviour proof, not config proof: runs the leak matrix (control -> armed
# refusals -> LAN still alive -> tunnel restore). DESTRUCTIVE by design:
# briefly disarms and drops the tunnel, so the real IP is visible for a few
# seconds and torrents blink. Run deliberately, then re-check 'make status'.
leaktest:
	# tools must exist IN THE LXC; install only when missing, and let a failed
	# install print its own error rather than surfacing as a mysterious FAIL
	lxc exec $(LXC) -- sh -c 'command -v dig >/dev/null && command -v curl >/dev/null && command -v ping >/dev/null || { apt-get update -qq && apt-get install -y -qq dnsutils iputils-ping curl; }'
	KILLSWITCH_LXC=$(LXC) ./leaktest.sh $(LAN_TEST)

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
