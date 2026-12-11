"""MCP server exposing homelab LXD operations via the `lxc` CLI.

Transports (env-driven):
  MCP_TRANSPORT=stdio            (default) stdio for local MCP clients
  MCP_TRANSPORT=streamable-http  serve HTTP at /mcp; requires MCP_AUTH_TOKEN
                                 (Bearer), listens on MCP_PORT (default 8000)

HTTP mode needs the lxc CLI plus the LXD client config (client.crt/key and
config.yml from ~/.config/lxc) available in the container - see the
Containerfile and lxc-mcp.container quadlet in this directory.
"""

import json
import os
import subprocess

from mcp.server.mcpserver import MCPServer

DEFAULT_REMOTE = "core"  # the homelab LXD server registered in ~/.config/lxc

mcp = MCPServer("lxc")


def _lxc(args: list[str], timeout: int = 120) -> str:
    """Run the lxc CLI and return stdout, or return an error string on failure."""
    cmd = ["lxc"] + args
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return f"ERROR: command timed out after {timeout}s: {' '.join(cmd)}"
    if p.returncode != 0:
        return f"ERROR (exit {p.returncode}): {p.stderr.strip()}"
    return p.stdout


@mcp.tool(name="list")
def lxc_list(remote: str = DEFAULT_REMOTE) -> str:
    """List LXD instances on a remote server. Returns JSON with name, status, project, ipv4."""
    out = _lxc(["list", f"{remote}:", "--format=json"])
    try:
        rows = json.loads(out)
        return json.dumps(
            [
                {
                    "name": r.get("name"),
                    "status": (r.get("status") or "").strip(),
                    "project": r.get("project"),
                    "ipv4": [a.get("address") for a in r.get("state", {}).get("network", {}).get("eth0", {}).get("addresses", [])],
                }
                for r in rows
            ],
            indent=2,
        )
    except json.JSONDecodeError:
        return out


@mcp.tool(name="exec")
def lxc_exec(instance: str, command: str, timeout: int = 60) -> str:
    """Run a command inside an instance, e.g. instance='core:cloud', command='podman ps'.

    The command is run via `sh -c`, so pipes and shell features work.
    """
    return _lxc(["exec", instance, "--", "sh", "-c", command], timeout=timeout)


@mcp.tool(name="info")
def lxc_info(instance: str) -> str:
    """Show detailed info (config, state, devices) for one instance, e.g. 'core:cloud'."""
    return _lxc(["info", instance])


@mcp.tool(name="file_pull")
def lxc_file_pull(remote_path: str, local_path: str, recursive: bool = False) -> str:
    """Pull a file from an instance to the sandbox, e.g. 'core:cloud/etc/hosts' -> '/tmp/hosts'."""
    args = ["file", "pull"] + (["-r"] if recursive else []) + [remote_path, local_path]
    return _lxc(args) or f"OK: pulled {remote_path} to {local_path}"


@mcp.tool(name="file_push")
def lxc_file_push(local_path: str, remote_path: str, recursive: bool = False, create_dirs: bool = False) -> str:
    """Push a file from the sandbox into an instance, e.g. '/tmp/x.conf' -> 'core:mqtt/etc/x.conf'."""
    args = ["file", "push"] + (["-r"] if recursive else []) + (["--create-dirs"] if create_dirs else []) + [local_path, remote_path]
    return _lxc(args) or f"OK: pushed {local_path} to {remote_path}"


@mcp.tool(name="logs")
def lxc_logs(instance: str, service: str = "", lines: int = 100, since: str = "") -> str:
    """Read recent journal log lines from an instance, e.g. instance='core:plex'.

    Read-only: runs journalctl inside the instance. Optionally filter by
    systemd unit (service) and time (since, e.g. '1 hour ago', '2026-12-01').
    """
    cmd = ["journalctl", "--no-pager", "-n", str(int(lines))]
    if service:
        cmd += ["-u", service]
    if since:
        cmd += ["--since", since]
    return _lxc(["exec", instance, "--"] + cmd)


@mcp.tool(name="control")
def lxc_control(instance: str, action: str) -> str:
    """Start, stop, restart, or freeze an instance. action: start|stop|restart|freeze|unfreeze."""
    if action not in {"start", "stop", "restart", "freeze", "unfreeze"}:
        return f"ERROR: unsupported action '{action}'"
    return _lxc([action, instance]) or f"OK: {action} {instance}"


class _TokenAuthASGI:
    """ASGI wrapper enforcing `Authorization: Bearer <token>` on HTTP requests."""

    def __init__(self, app, token: str):
        self.app = app
        self.token = token

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            headers = {k.decode(): v.decode() for k, v in scope.get("headers", [])}
            if headers.get("authorization") != f"Bearer {self.token}":
                body = b'{"jsonrpc":"2.0","error":{"code":-32001,"message":"unauthorized"},"id":null}'
                await send({
                    "type": "http.response.start",
                    "status": 401,
                    "headers": [
                        (b"content-type", b"application/json"),
                        (b"content-length", str(len(body)).encode()),
                    ],
                })
                await send({"type": "http.response.body", "body": body})
                return
        await self.app(scope, receive, send)


def main():
    transport = os.environ.get("MCP_TRANSPORT", "stdio")
    if transport == "streamable-http":
        import uvicorn

        token = os.environ.get("MCP_AUTH_TOKEN", "")
        if not token:
            raise SystemExit("MCP_AUTH_TOKEN must be set for streamable-http mode")
        port = int(os.environ.get("MCP_PORT", "8000"))
        from mcp.server.transport_security import TransportSecuritySettings

        allowed_hosts = [
            h.strip()
            for h in os.environ.get(
                "MCP_ALLOWED_HOSTS", "lxc-mcp:8000,localhost:8000,127.0.0.1:8000"
            ).split(",")
            if h.strip()
        ]
        app = mcp.streamable_http_app(
            streamable_http_path="/mcp",
            transport_security=TransportSecuritySettings(allowed_hosts=allowed_hosts),
        )
        app = _TokenAuthASGI(app, token)
        print(f"lxc-mcp serving /mcp on 0.0.0.0:{port} (streamable-http, token auth)", flush=True)
        uvicorn.run(app, host="0.0.0.0", port=port)
    else:
        mcp.run()


if __name__ == "__main__":
    main()
