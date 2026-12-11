LXC := core:pods

deploy:
	lxc file push mcp-webui.container mcp-webui-redis.container $(LXC)/etc/containers/systemd/
	lxc exec $(LXC) -- systemctl daemon-reload
	lxc exec $(LXC) -- systemctl restart mcp-webui-redis
	lxc exec $(LXC) -- systemctl restart mcp-webui

status:
	lxc exec $(LXC) -- systemctl status mcp-webui

logs:
	lxc exec $(LXC) -- journalctl -u mcp-webui -f
