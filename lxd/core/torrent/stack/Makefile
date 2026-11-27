HOST := core
CONTAINER := torrent
REMOTE := $(HOST):$(CONTAINER)
SERVICE := torrent-stack.service

TRAEFIK_DIR  := traefik
COMPOSE := podman compose
COMPOSE_FILE := compose.yaml
STACK_DIR := /ssd/appdata/torrent/stack

# --- Deployment ---

deploy:
	lxc file push $(COMPOSE_FILE) $(REMOTE)$(STACK_DIR)/$(COMPOSE_FILE)
	lxc file push --recursive $(TRAEFIK_DIR) $(REMOTE)$(STACK_DIR)/
	lxc file push $(SERVICE) $(REMOTE)/etc/systemd/system/$(SERVICE)
	lxc exec $(REMOTE) -- systemctl daemon-reload
	lxc exec $(REMOTE) -- systemctl enable --now $(SERVICE)
	lxc exec $(REMOTE) -- systemctl restart $(SERVICE)
	lxc exec $(REMOTE) -- systemctl status $(SERVICE) --no-pager

pull:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) pull'

up:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) up -d'

down:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) down'

restart:
	lxc exec $(REMOTE) -- systemctl restart $(SERVICE)

stop:
	lxc exec $(REMOTE) -- systemctl stop $(SERVICE)

status:
	@echo "=== Service ==="
	lxc exec $(REMOTE) -- systemctl status $(SERVICE) --no-pager || true
	@echo ""
	@echo "=== Containers ==="
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) ps'
	@echo ""

logs:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) logs --tail=50'

logs-traefik:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) logs traefik --tail=50'

shell:
	lxc exec $(REMOTE) -- bash
