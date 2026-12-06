LXC := core:llm
QUADLET_NAME := sglang
QUADLET_DIR := etc/containers/systemd

.PHONY: deploy restart status logs stop 

deploy:
	lxc file push $(QUADLET_NAME).container $(LXC)/$(QUADLET_DIR)/$(QUADLET_NAME).container
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

status:
	lxc exec $(LXC) -- systemctl status $(QUADLET_NAME)

stop:
	lxc exec $(LXC) -- systemctl stop $(QUADLET_NAME)

restart:
	lxc exec $(LXC) -- systemctl restart $(QUADLET_NAME)

logs:
	lxc exec $(LXC) -- journalctl -u $(QUADLET_NAME) -f


	