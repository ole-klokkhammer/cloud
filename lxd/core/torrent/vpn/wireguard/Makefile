LXC := core:torrent
IFACE := wg0
CONF := $(IFACE).conf
REMOTE_CONF_DIR := ssd/appdata/torrent/wireguard
PORT_UNIT := proton-port-forward

.PHONY: install check deploy restart status egress logs remove

oneshot: install check deploy status

install:
	lxc exec $(LXC) -- apt-get update
	lxc exec $(LXC) -- apt-get install -y wireguard-tools iptables natpmpc

# Prereqs that are easy to forget and painful to debug from the inside. The
# three file checks are deliberately split: the local $(CONF) is what you edit,
# /$(REMOTE_CONF_DIR)/$(CONF) is what deploy pushed, and /etc/wireguard/$(CONF)
# is the only path wg-quick ever reads. Each line says which of the three to fix.
check:
	@lxc exec $(LXC) --  lsmod | grep -q '^wireguard' && echo "ok: wireguard module loaded on core" \
		|| echo "MISSING: sudo modprobe wireguard on core, then add 'wireguard' to /etc/modules-load.d/ to survive a reboot"
	@lxc exec $(LXC) -- test -c /dev/net/tun && echo "ok: /dev/net/tun in $(LXC)" \
		|| echo "MISSING: lxc config device add torrent tun unix-char path=/dev/net/tun"
	@lxc exec $(LXC) -- test -f /$(REMOTE_CONF_DIR)/$(CONF) && echo "ok: /$(REMOTE_CONF_DIR)/$(CONF) deployed" \
		|| echo "MISSING: run 'make deploy'"
	@lxc exec $(LXC) -- test -e /etc/wireguard/$(CONF) && echo "ok: /etc/wireguard/$(CONF) linked for wg-quick" \
		|| echo "MISSING: run 'make deploy' (wg-quick only reads /etc/wireguard/)"
	@raw=$$(lxc exec $(LXC) -- dpkg-query -W -f='$${Version}' natpmpc 2>/dev/null); \
	v=$$(echo "$$raw" | grep -oE '^[0-9]+'); \
	if [ -z "$$v" ]; then echo "MISSING: apt install natpmpc (>= 20230423 - older builds misread the gateway reply)"; \
	elif [ "$$v" -lt 20230423 ]; then echo "WARNING: natpmpc $$raw predates 20230423, which Proton says misreads the reply"; \
	else echo "ok: natpmpc $$raw"; fi
	# The killswitch is its own component (../killswitch) because it must be
	# armed even when the tunnel is not, but 'make check' is the pre-flight
	# you run before trusting this box with your real IP, so verify it here too.
	@lxc exec $(LXC) -- systemctl is-enabled killswitch.service >/dev/null 2>&1 \
		&& echo "ok: killswitch.service enabled (see ../killswitch)" \
		|| echo "MISSING: run 'make deploy' in ../killswitch - without it a failed tunnel start leaks"

# The real file lives on the appdata ZFS dataset (0600 - it holds your private
# key), and wg-quick is handed a symlink, since /etc/wireguard/ is the only
# directory it ever reads. One file to edit, and no copy of the key in /etc.
deploy:
	lxc exec $(LXC) -- mkdir -p /$(REMOTE_CONF_DIR) /etc/wireguard
	lxc exec $(LXC) -- rsync /$(REMOTE_CONF_DIR)/$(CONF) /etc/wireguard/$(CONF)
	lxc exec $(LXC) -- ln -sf /$(REMOTE_CONF_DIR)/$(CONF) /etc/wireguard/$(CONF)
	lxc exec $(LXC) -- systemctl enable --now wg-quick@$(IFACE)

restart:
	lxc exec $(LXC) -- systemctl restart wg-quick@$(IFACE)
	lxc exec $(LXC) -- systemctl restart $(PORT_UNIT)

status:
	lxc exec $(LXC) -- wg show $(IFACE)
	lxc exec $(LXC) -- ip -br addr show $(IFACE)
	lxc exec $(LXC) -- ip route show default
	lxc exec $(LXC) -- cat /etc/resolv.conf

# egress as core sees it (your real IP) vs as the internet sees the LXC (should
# be a Proton IP once the tunnel is up). Run make on core, like the other folders.
egress:
	@echo "core:   $$(curl -fsS https://ifconfig.co || true)"
	@echo "$(LXC): $$(lxc exec $(LXC) -- curl -fsS https://ifconfig.co || true)"

logs:
	lxc exec $(LXC) -- journalctl -u wg-quick@$(IFACE) -u $(PORT_UNIT) -f --no-pager

remove:
	lxc exec $(LXC) -- systemctl disable --now wg-quick@$(IFACE)
	lxc exec $(LXC) -- rm -f /etc/wireguard/$(CONF)
	lxc exec $(LXC) -- rm -f /$(REMOTE_CONF_DIR)/$(CONF)
