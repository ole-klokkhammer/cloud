# LXC client reference (remote LXD servers)

Loaded on demand from `SKILL.md`. Verified against client 6.10.2 against the
`core` server (LXD 6.x, `auth_methods: ["tls"]`).

## Trust and remote management

Trust lives on the **server**. The client sends its certificate
(`$HOME/.config/lxc/client.crt`); the server must have been told to accept it.

On the server (user side, one time per sandbox):

```bash
lxc config trust list                                        # who is trusted now
lxc config trust add --name sandbox-cloud --projects default  # prints a token
lxc config trust add --name x --cert=client.crt --projects default # or: pin a known cert
lxc config trust remove <fingerprint>                        # revoke
```

`--projects default` keeps the cert scoped to the project holding the fleet.
Add more (`--projects default,other`) instead of dropping the flag entirely.
Tokens expire after 3 days by default; if one goes stale, re-run
`lxc config trust add` and paste the new token.

On the client:

```bash
lxc remote add core '<token>'            # non-interactive, preferred
lxc remote list                          # URLs are stored in config.yml
lxc remote get-url core
lxc remote set-url core https://192.168.10.10:8443   # after a host IP change
lxc remote get-default core
```

`lxc remote add` with a plain URL instead of a token blocks on an interactive
trust-token prompt and fails with `Error: EOF` in this sandbox. Always use the
token, or pre-trust the client certificate.

## exec

```bash
lxc exec core:cloud -- uname -a
lxc exec core:cloud -- sh -c 'cd /etc && ls -l | head'
lxc exec core:cloud --env FOO=bar -- printenv FOO
lxc exec core:cloud --cwd /var/log -- ls
lxc exec core:cloud --user 1000 -- id
lxc exec core:cloud --working-dir /root -- /bin/bash -lc 'set -x; make deploy'
```

- Everything after `--` runs on the instance as **root** (UID 0). No `sudo`.
- Shell operators are local unless quoted inside `sh -c`.
- Exit status is that of the in-instance command, so `if lxc exec ... -- grep -q`
  works as a test.
- Always redirect stdin (`</dev/null`) for commands that might read it, or the
  call blocks.
- Inside the fleet's instances, `podman`/quadlet state is readable with
  `lxc exec core:cloud -- podman ps -a`, `podman logs --tail 100 <name>`,
  `systemctl status <unit>`, `journalctl -u <unit> --no-pager -n 200`.

## Files

```bash
lxc file pull core:cloud/etc/hosts /tmp/hosts
lxc file pull core:cloud/etc/hosts -            # to stdout
lxc file push ./local.conf core:app/etc/app.d/local.conf --mode 0644 --create-dirs
lxc file push -r ./dir core:app/opt/dir
lxc file pull -r core:app/var/log /tmp/log
lxc file ls core:app/etc/app.d
```

File operations need the instance to be **running**. `file push` overwrites
silently - pull the original first, or push to a temp path and move it.

## Inspect and change configuration

```bash
lxc info core:cloud                      # state, IPs, last used, snapshots
lxc list core: --format=json             # machine-readable inventory
lxc config get core:cloud limits.memory
lxc config show core:cloud --expanded    # effective config incl. profiles
lxc config set core:cloud limits.cpu 4   # mutating: confirm first
lxc config device add core:cloud data disk source=/data path=/mnt/data
lxc profile list core: ; lxc profile show core:default
lxc profile set core:default limits.memory 8GiB
```

## Lifecycle, snapshots, console

```bash
lxc start core:app ; lxc stop core:app ; lxc restart core:app --force
lxc snapshot core:cloud pre-change ; lxc restore core:cloud pre-change
lxc snapshot core:cloud pre-change --optimized-storage
lxc delete core:app/snap0 ; lxc delete core:app --force
lxc console core:app                       # needs a TTY - unusable here
lxc console core:app --log-file /tmp/console.log
```

## Images, storage, networks, projects

```bash
lxc image list core: ; lxc image list core: local
lxc storage list core: ; lxc storage get core: default zfs.pool_name
lxc network list core: ; lxc network get core: lxdbr0 ipv4.address
lxc project list core: --format=json
lxc launch images:debian/12 web --project default   # creates instances: confirm first
```

## Multiple instances at once

From the REPL, drive the fleet with a Python loop rather than a shell loop:

```python
import json, subprocess
names = [i["name"] for i in json.loads(
    subprocess.run(["lxc", "list", "core:", "--format=json"],
                   capture_output=True, text=True).stdout)]
for n in names:
    r = subprocess.run(["lxc", "exec", f"core:{n}", "--",
                        "systemctl", "is-system-running"],
                       capture_output=True, text=True, timeout=60)
    print(f"{n:20s} {r.stdout.strip() or r.stderr.strip()}")
```

For independent host-side work, hand the list to subagents instead of running
one long serial loop.

## Failure modes

| Symptom | Cause and fix |
| :-- | :-- |
| `LXD unix socket "/var/lib/lxd/unix.socket" not found` | Missing `core:` prefix - the CLI fell back to a local LXD server. |
| `403 Forbidden` | Client cert not trusted, token expired, or the trust entry is restricted to a project you did not pass in `--project`. Re-run the trust bootstrap in `SKILL.md`. |
| `x509: certificate signed by unknown authority` / `tls: failed to verify` | The server certificate changed (LXD reinstall or `lxc config trust` reset). Check the fingerprint, then `lxc remote remove core` + re-add with the token. |
| `The remote "core" does not exist` | Remote never added, or `$HOME/.config/lxc` is not the mounted volume (check `lxc remote list`, then the `sandbox.sh` home-volume mount). |
| `Error: EOF` right after `lxc remote add <name> <url>` | No token supplied, so the CLI waited on a prompt it cannot get. Use the token form. |
| `Instance is not running` | `lxc start core:<i>` first (confirm with the user). For files, start it; for config, `lxc config show` works while stopped. |
| `lxc exec` hangs forever | The command reads stdin. Add `</dev/null`, or give it arguments so it does not. |
| Exit code 0 with empty output | Output went to stderr - capture both streams before concluding "no output". |
| `Internal server error: ... no such file or directory` from exec | The image has no shell (distroless). Exec a real binary, or inspect via `lxc file pull -r` / the image in the registry. |
| Every call is slow (~1s+) | Normal: TLS handshake plus an API round-trip per invocation. Batch commands in one `sh -c` instead of many calls. |
