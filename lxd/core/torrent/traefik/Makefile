HOST := core
CONTAINER := torrent
REMOTE := $(HOST):$(CONTAINER)

STACK_DIR := /ssd/appdata/torrent/stack
COMPOSE := podman compose

.PHONY: deploy reload restart stop logs status

# push dynamic config (routes.yaml); traefik watch=true usually picks it up live
deploy:
	lxc file push routes.yaml $(REMOTE)$(STACK_DIR)/

# nudge traefik to reload if watch somehow missed the change
reload: deploy
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) restart traefik'

restart:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) restart traefik'

stop:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) stop traefik'

logs:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) logs traefik --tail=50'

status:
	lxc exec $(REMOTE) -- sh -c 'cd $(STACK_DIR) && $(COMPOSE) ps traefik'
