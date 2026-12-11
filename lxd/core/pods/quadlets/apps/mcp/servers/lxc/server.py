"""MCP server exposing homelab LXD operations via the `lxc` CLI.

Install:  uv pip install "mcp[cli]"
Run:      python server.py          (stdio; used by an MCP client)
Dev UI:   mcp dev server.py
"""

import json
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


@mcp.tool()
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


@mcp.tool()
def lxc_exec(instance: str, command: str, timeout: int = 60) -> str:
    """Run a command inside an instance, e.g. instance='core:cloud', command='podman ps'.

    The command is run via `sh -c`, so pipes and shell features work.
    """
    return _lxc(["exec", instance, "--", "sh", "-c", command], timeout=timeout)


@mcp.tool()
def lxc_info(instance: str) -> str:
    """Show detailed info (config, state, devices) for one instance, e.g. 'core:cloud'."""
    return _lxc(["info", instance])


@mcp.tool()
def lxc_file_pull(remote_path: str, local_path: str, recursive: bool = False) -> str:
    """Pull a file from an instance to the sandbox, e.g. 'core:cloud/etc/hosts' -> '/tmp/hosts'."""
    args = ["file", "pull"] + (["-r"] if recursive else []) + [remote_path, local_path]
    return _lxc(args) or f"OK: pulled {remote_path} to {local_path}"


@mcp.tool()
def lxc_file_push(local_path: str, remote_path: str, recursive: bool = False, create_dirs: bool = False) -> str:
    """Push a file from the sandbox into an instance, e.g. '/tmp/x.conf' -> 'core:mqtt/etc/x.conf'."""
    args = ["file", "push"] + (["-r"] if recursive else []) + (["--create-dirs"] if create_dirs else []) + [local_path, remote_path]
    return _lxc(args) or f"OK: pushed {local_path} to {remote_path}"


@mcp.tool()
def lxc_control(instance: str, action: str) -> str:
    """Start, stop, restart, or freeze an instance. action: start|stop|restart|freeze|unfreeze."""
    if action not in {"start", "stop", "restart", "freeze", "unfreeze"}:
        return f"ERROR: unsupported action '{action}'"
    return _lxc([action, instance]) or f"OK: {action} {instance}"


if __name__ == "__main__":
    mcp.run()  # stdio transport
