# lxc MCP server

MCP server exposing homelab LXD operations (list/exec/info/file push+pull/control)
via the `lxc` CLI. Registered in the ContextForge hub as upstream `lxc`.

- Transport: streamable-HTTP at `/mcp` (env-driven; stdio default for local use)
- MCP tool names are short (`list`, `exec`, `info`, `file_pull`, `file_push`,
  `control`, `logs`); through the hub they appear prefixed by the gateway slug, e.g.
  `lxc-list`, `lxc-exec`
- Auth: `MCP_AUTH_TOKEN` Bearer token, fail-closed in HTTP mode
- Runs on `apps.network` (no published port); only the hub reaches it
- LXD client cert + remote config mounted read-only from
  `/ssd/appdata/env/mcp/lxd-config/` (client.crt, client.key, config.yml)
- Env: `/ssd/appdata/env/mcp/lxc-mcp.env`

## Hub side (ContextForge)

Register as gateway `lxc` (URL `http://lxc-mcp:8000/mcp`, StreamableHTTP,
Authorization header = the token), then compose virtual servers:
`lxc-safe` (lxc-list, lxc-info, lxc-file-pull, lxc-logs) and `lxc-admin`
(all tools), each with its own scoped token. `logs` (journalctl inside the
instance) is read-only and belongs to both sets.

## Build/deploy

`make build` pushes sources + the static lxc binary and builds the image on
`core:pods`. `make deploy` restarts the service. Cert rotation: replace files
in the lxd-config dir and restart.
