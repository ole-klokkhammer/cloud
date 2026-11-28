LXC := core:torrent
UNIT_DIR := etc/systemd/system
SERVICE_UNIT := proton-port-forward.service

SERVICE_SCRIPT_DIR := usr/local/bin
SERVICE_SCRIPT := proton-port-forward.sh


.PHONY: deploy restart status egress logs unblock remove

deploy:
	lxc file push $(SERVICE_UNIT) $(LXC)/$(UNIT_DIR)/$(SERVICE_UNIT)
	lxc file push $(SERVICE_SCRIPT) $(LXC)/$(SERVICE_SCRIPT_DIR)/$(SERVICE_SCRIPT)
	lxc exec $(LXC) -- chmod +x /$(SERVICE_SCRIPT_DIR)/$(SERVICE_SCRIPT)
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl enable --now $(SERVICE_UNIT)
	lxc exec $(LXC) -- systemctl status $(SERVICE_UNIT) --no-pager

remove:
	lxc exec $(LXC) -- systemctl disable --now $(SERVICE_UNIT)
	lxc exec $(LXC) -- rm -f /etc/systemd/system/$(SERVICE_UNIT).service

restart:
	lxc exec $(LXC) -- systemctl restart $(SERVICE_UNIT)

logs:
	lxc exec $(LXC) -- journalctl -u wg-quick@$(IFACE) -u $(SERVICE_UNIT) -f --no-pager
