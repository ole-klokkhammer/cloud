LXC := core:torrent
QUADLET_NAME := traefik
QUADLET_DIR := etc/containers/systemd
DYNAMIC_DIR := ssd/appdata/torrent/traefik/dynamic

.PHONY: deploy sync restart stop status logs

deploy: sync
	lxc file push $(QUADLET_NAME).container $(LXC)/$(QUADLET_DIR)/$(QUADLET_NAME).container
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

# routes only; watch=true normally hot-reloads them, no restart needed
sync:
	lxc file push dynamic/* $(LXC)/$(DYNAMIC_DIR)/

restart:
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

stop:
	lxc exec $(LXC) -- systemctl stop $(QUADLET_NAME)

status:
	lxc exec $(LXC) -- systemctl status $(QUADLET_NAME) --no-pager

logs:
	lxc exec $(LXC) -- journalctl -u $(QUADLET_NAME) -f
