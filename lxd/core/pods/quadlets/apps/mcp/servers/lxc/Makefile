LXC := core:pods
BUILD_DIR := /tmp/lxc-mcp-build
IMAGE := localhost/lxc-mcp:latest

build:
	lxc exec $(LXC) -- mkdir -p $(BUILD_DIR)
	lxc file push server.py Containerfile $(LXC)/$(BUILD_DIR)/
	lxc file push /usr/local/bin/lxc $(LXC)/$(BUILD_DIR)/lxc
	lxc exec $(LXC) -- podman build --network=host -t $(IMAGE) $(BUILD_DIR)

deploy: build
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart lxc-mcp

status:
	lxc exec $(LXC) -- systemctl status lxc-mcp

logs:
	lxc exec $(LXC) -- journalctl -u lxc-mcp -f
