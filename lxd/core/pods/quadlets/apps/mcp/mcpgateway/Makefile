LXC := core:pods
QUADLET_NAME := mcpgateway.container
QUADLET_DIR := etc/containers/systemd

deploy:
	lxc file push $(QUADLET_NAME) $(LXC)/$(QUADLET_DIR)/$(QUADLET_NAME)
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart mcpgateway

status:
	lxc exec $(LXC) -- systemctl status mcpgateway

logs:
	lxc exec $(LXC) -- journalctl -u mcpgateway -f
