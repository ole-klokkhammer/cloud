LXC := core:torrent
QUADLET_NAME := traefik
QUADLET_DIR := etc/containers/systemd
DYNAMIC_DIR := appdata/traefik/dynamic

# must match the router names in dynamic/routes.yaml
APPS := qbittorrent radarr sonarr lidarr jackett jellyseerr dashboard

.PHONY: deploy sync restart stop status logs check

oneshot: sync deploy

deploy:
	lxc exec $(LXC) -- test -x /usr/bin/podman || lxc exec $(LXC) -- sh -c 'apt-get update && apt-get install -y podman'
	lxc exec $(LXC) -- mkdir -p /$(QUADLET_DIR)
	lxc file push $(QUADLET_NAME).container $(LXC)/$(QUADLET_DIR)/$(QUADLET_NAME).container
	lxc exec $(LXC) -- chown root:root /$(QUADLET_DIR)/$(QUADLET_NAME).container
	lxc exec $(LXC) -- chmod 644 /$(QUADLET_DIR)/$(QUADLET_NAME).container
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

# routes only; watch=true normally hot-reloads them, no restart needed
sync:
	lxc exec $(LXC) -- mkdir -p /$(DYNAMIC_DIR)
	lxc file push dynamic/* $(LXC)/$(DYNAMIC_DIR)/

restart:
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

stop:
	lxc exec $(LXC) -- systemctl stop $(QUADLET_NAME)

status:
	lxc exec $(LXC) -- systemctl status $(QUADLET_NAME) --no-pager

logs:
	lxc exec $(LXC) -- journalctl -u $(QUADLET_NAME) -f

# every router must reach its upstream. 502 = Traefik cannot reach 127.0.0.1:<port>,
# 000 = Traefik not listening on :80.
check:
	lxc exec $(LXC) -- sh -c 'for a in $(APPS); do printf "%-12s " $$a; \
		curl -sS -o /dev/null -m 8 -w "%{http_code}\n" -H "Host: $$a.torrent.homelan" http://127.0.0.1/; done'

