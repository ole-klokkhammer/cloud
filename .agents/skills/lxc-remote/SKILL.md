---
name: lxc-remote
description: |-
  Drive the homelab's LXD servers (remote `core` = 192.168.10.10, optionally `hub0`) over the network with the `lxc` client - exec commands inside an instance, list/inspect instances, push and pull files, read logs, manage snapshots and profiles. Use for any fleet-side task: "check podman ps on core:cloud", "restart the mqtt quadlet", "push mosquitto.conf to core:mqtt", "why is core:plex crash-looping", "what is running on core".
---

# LXC/LXD remote control

The fleet runs as **LXD instances** on the homelab hosts (LXD on Ubuntu, not
Proxmox). The sandbox reaches each host's LXD REST API over HTTPS
(`https://<host>:8443`) using the `lxc` client and a trusted client certificate.
Instances are addressed as `<remote>:<instance>`, e.g. `core:cloud`, `core:mqtt`.

The repo keeps the declarative side of the fleet under `lxd/<host>/<instance>/`
(profiles, quadlets, configs). This skill is for the *live* side: inspecting and
changing what is actually running.

## Prerequisites (check, do not assume)

```bash
lxc --version                 # 6.x expected; see "Install" if missing
lxc remote list               # want a row for core (and hub0 if used)
lxc list core: --format=json  # proves the client cert is trusted
```

If `lxc list core:` returns `403 Forbidden` or "not found", the certificate for
this sandbox is not trusted yet. Ask the user to run this **on core**, then paste
the printed token back:

```bash
lxc config trust add --name sandbox-cloud --projects default   # = the sandbox's container name
```

Then finish locally (non-interactive, no prompt):

```bash
lxc remote add core '<token>'
lxc list core: --format=json | head
```

The client cert is `$HOME/.config/lxc/client.{crt,key}`, kept in the sandbox's
home volume (`sandbox-<name>-home`) that `tools/sandbox/sandbox.sh` mounts at
`/root`, so it survives `sandbox.sh new <name>` re-creation and image rebuilds.
`sandbox.sh remove <name> --purge` deletes it, which needs a fresh token.

### Install (only if `lxc` is missing)

The image bakes it in (`tools/sandbox/podman/Dockerfile`). A sandbox built
before that, or an ad-hoc container, can self-heal:

```bash
curl -fsSL -o /usr/local/bin/lxc \
  https://github.com/canonical/lxd/releases/download/lxd-6.10.2/bin.linux.lxc.x86_64
chmod 0755 /usr/local/bin/lxc && lxc --version
```

## Day-to-day commands

| Task | Command |
| :-- | :-- |
| Inventory | `lxc list core: --format=json` (`.status`, `.config."limits.cpu"`) |
| Run a command | `lxc exec core:cloud -- uname -a` |
| Shell features | `lxc exec core:cloud -- sh -c 'podman ps \| grep traefik'` |
| Long output | `lxc exec core:cloud -- sh -c 'journalctl -u traefik -n 200 --no-pager'` |
| Instance detail | `lxc info core:cloud --project default` |
| Pull a file | `lxc file pull core:cloud/etc/hosts /tmp/hosts` |
| Push a file | `lxc file push /tmp/mosquitto.conf core:mqtt/etc/mosquitto/conf.d/local.conf` |
| Directory | `lxc file pull -r core:app/opt/app /tmp/app` |
| Snapshots | `lxc snapshot core:cloud pre-change` / `lxc info core:cloud \| grep -A5 Snapshots` |
| Start/stop | `lxc start core:app` / `lxc stop core:app` |
| Config read | `lxc config get core:cloud limits.memory` |
| Which projects | `lxc project list core: --format=json` |

Rules that keep these working:

- `--` separates LXD flags from the in-instance command. Anything after it runs
  as root inside the instance, so `sudo` is unnecessary.
- Pipes, globs and redirections are evaluated **locally** unless wrapped in
  `-- sh -c '...'`.
- Exit codes propagate: `lxc exec core:cloud -- false` exits 1. Use that for
  health checks instead of grepping text.
- No TTY here: `lxc console` and interactive shells do not work. Use `lxc exec`
  with a complete command, and `bash(..., persistent=True)` for anything that
  must outlive one call.
- Instances live in the `default` project unless `lxc project list core:` says
  otherwise; pass `--project <p>` when they do not.
- Prefix every command with the remote (`core:`). A bare name means "the local
  LXD server", which does not exist in this sandbox and fails confusingly.

## Safety

The trust certificate is the only thing between this sandbox and root in every
instance on the host. Act accordingly:

- Read freely: `list`, `info`, `exec` of read-only commands, `file pull`, logs.
- Confirm with the user **before** `stop`, `restart`, `delete`, `snapshot
  delete`, `file push` onto an existing path, `config set/unset`, `profile
  edit`, or any command that writes to a system path or restarts a service.
- Never run `lxc remote remove`, `lxc config trust`, or anything that removes a
  certificate; that is the user's side of the trust boundary.
- Quote the target explicitly when reporting results ("on `core:cloud`: ..."),
  so a wrong instance name cannot be mistaken for a real finding.
- Prefer the repo's own `Makefile` targets in `lxd/<host>/<instance>/` over
  ad-hoc `lxc exec` when one exists - those are the maintained deploy paths.

## More

`references/commands.md` covers config/profile/device/project/image operations
and the failure modes (403, timeouts, `Instance is not running`, exec into a
crash-looping instance).
