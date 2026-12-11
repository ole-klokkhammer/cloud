# ContextForge Web UI

The redesigned web experience for the MCP gateway (replaces the built-in Admin UI,
which upstream deprecates 2027-01-27). Separate container connecting to the
gateway API; sessions in a dedicated Redis.

https://github.com/contextforge-org/contextforge-web-ui

- URL: http://192.168.10.152:3001 (published) and mcp-ui.pods.core.homelan
  (traefik route, needs a DNS record) once available
- Sign in with the gateway account (admin@linole.org)
- Env: /ssd/appdata/env/mcp/mcp-webui.env (PORT, HOST, CONTEXTFORGE_URL,
  COOKIE_SECURE, REDIS_URL)
- The old Admin UI keeps running at mcp.pods.core.homelan/admin until you
  disable it (MCPGATEWAY_UI_ENABLED=false in mcp.env)
