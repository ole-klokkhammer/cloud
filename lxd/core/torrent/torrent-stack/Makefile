HOST := core
CONTAINER := torrent
REMOTE := $(HOST):$(CONTAINER)
SERVICE := torrent-stack.service

COMPOSE_CMD := podman compose
COMPOSE_FILE := compose.yaml
STACK_DIR := /ssd/appdata/torrent/stack

# --- Deployment ---

deploy:
	lxc file push $(COMPOSE_FILE) $(REMOTE)$(STACK_DIR)/$(COMPOSE_FILE)
	lxc file push $(SERVICE) $(REMOTE)/etc/systemd/system/$(SERVICE)
	lxc exec $(REMOTE) -- systemctl daemon-reload
	lxc exec $(REMOTE) -- systemctl enable --now $(SERVICE)
	lxc exec $(REMOTE) -- systemctl restart $(SERVICE)
	lxc exec $(REMOTE) -- systemctl status $(SERVICE) --no-pager

pull:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE_CMD) pull'

up:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE_CMD) up -d'

down:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE_CMD) down'

restart:
	lxc exec $(REMOTE) -- systemctl restart $(SERVICE)

stop:
	lxc exec $(REMOTE) -- systemctl stop $(SERVICE)

status:
	@echo "=== Service ==="
	lxc exec $(REMOTE) -- systemctl status $(SERVICE) --no-pager || true
	@echo ""
	@echo "=== Containers ==="
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE_CMD) ps'
	@echo ""

logs:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE_CMD) logs --tail=50'

shell:
	lxc exec $(REMOTE) -- bash
