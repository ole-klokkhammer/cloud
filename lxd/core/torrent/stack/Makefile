HOST := core
CONTAINER := torrent
REMOTE := $(HOST):$(CONTAINER)
SERVICE := torrent-stack.service
COMPOSE_FILE := docker-compose.yaml
STACK_DIR := /ssd/appdata/torrent/stack
COMPOSE := docker-compose

# --- Deployment ---

install_docker:
	lxc exec $(REMOTE) -- sh -c 'apt update && apt install -y docker.io docker-compose'

deploy:
	lxc file push $(COMPOSE_FILE) $(REMOTE)$(STACK_DIR)/$(COMPOSE_FILE)
	lxc file push $(SERVICE) $(REMOTE)/etc/systemd/system/$(SERVICE)
	lxc exec $(REMOTE) -- systemctl daemon-reload
	lxc exec $(REMOTE) -- systemctl enable --now $(SERVICE)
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
