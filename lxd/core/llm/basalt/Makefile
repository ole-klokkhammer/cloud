LXC := core:llm
LXC_BIN ?= lxc
QUADLET_NAME := basalt
QUADLET_DIR := etc/containers/systemd

.PHONY: deploy config status stop start restart logs

deploy: config
	$(LXC_BIN) file push ./$(QUADLET_NAME).container $(LXC)/$(QUADLET_DIR)/$(QUADLET_NAME).container
	$(LXC_BIN) exec $(LXC) -- systemctl daemon-reload
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(QUADLET_NAME)

config:
	$(LXC_BIN) file push ./basalt_config.json $(LXC)/$(QUADLET_DIR)/basalt_config.json

status:
	$(LXC_BIN) exec $(LXC) -- systemctl status $(QUADLET_NAME)

stop:
	$(LXC_BIN) exec $(LXC) -- systemctl stop $(QUADLET_NAME)

start:
	$(LXC_BIN) exec $(LXC) -- systemctl start $(QUADLET_NAME)

restart:
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(QUADLET_NAME)

logs:
	$(LXC_BIN) exec $(LXC) -- journalctl -u $(QUADLET_NAME) -f
