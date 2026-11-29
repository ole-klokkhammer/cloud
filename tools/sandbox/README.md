# sandbox

Local **sandbox appliance**: hardened **rootless podman** workbenches built from
**one image** and driven by **one script** ([`sandbox.sh`](sandbox.sh)). No
compose, no systemd units, no config dir. Not a headless service — each sandbox
is a keep-alive box you drop into, either into a coding agent's TUI or a plain
shell for whatever the task is.

Generic by design: nothing per-project, per-provider or per-host is baked into
the image. What *is* baked in is the stuff that costs a minute every time — the
toolset for ad-hoc work (ripgrep, jq, yq, sqlite3, build-essential, curl/ssh,
mosquitto-clients, …), the homelab `lxc` client, and three coding agents:
**prime-agent**, **pi** and **opencode**.

```
/workspace                  <- your project or task dir (RW bind) = the agent's CWD
/root                       <- per-sandbox named volume: agent sessions, installed CLIs,
                              dotfiles, LXD client cert
podman/models.json          <- provider config for prime-agent + pi, bound :ro
podman/opencode.json        <- provider config for opencode, bound :ro
/var/tmp                    <- bounded tmpfs (build scratch self-cleans)
```

| File | Purpose |
| :-- | :-- |
| [`sandbox.sh`](sandbox.sh) | build / create / enter / run / remove — plain `podman run`, nothing else |
| [`podman/Dockerfile`](podman/Dockerfile) | the one image: Debian trixie + toolset + `lxc` + the three agents |
| [`podman/models.json`](podman/models.json) | provider and model config read by prime-agent and pi |
| [`podman/opencode.json`](podman/opencode.json) | the same gateway in opencode's own config format |

## Three tiers — put things in the right one

| Tier | What lives there | Lifetime |
| :-- | :-- | :-- |
| image | stable shared tooling, the `lxc` client, the three agent CLIs | rebuilt any time; containers are disposable |
| `sandbox-<name>-home` volume | `/root`: agent sessions and caches, `npm i -g` / installer output, `~/.config`, `~/.cache`, LXD cert | survives rebuild, reboot and `remove` |
| the bound dir at `/workspace` | `node_modules`, `.venv`, build output | the project itself |

Containers are **recreatable, not immortal**: rootless podman does not restore
them after a host reboot, and an image update needs a recreate anyway (`podman
exec` never picks up a new image). So `new` is the command you re-run whenever
you sit down on a project — it is idempotent and the home volume keeps the state.

## Use it

```bash
sandbox.sh build                                   # = podman build -t sandbox:latest podman/

sandbox.sh new cloud --dir ~/repos/cloud           # long-lived project sandbox
sandbox.sh code cloud                              # prime-agent TUI (default agent)
sandbox.sh code cloud pi                           # or pi
sandbox.sh code cloud opencode                     # or opencode
sandbox.sh shell cloud                             # or just a shell

sandbox.sh new probe --dir ~/work/mqtt-debug       # parallel sandbox, same image
sandbox.sh new probe --dir ~/work/ics              # same name, new project (state kept)
sandbox.sh run probe jq --version
sandbox.sh agents                                  # versions of everything the image ships

sandbox.sh task ~/repos/cloud -- make lint         # ephemeral --rm, nothing kept
sandbox.sh list
sandbox.sh remove probe                            # container only (home volume kept)
sandbox.sh remove probe --purge                    # + home volume + default work dir
```

`--ro` mounts `/workspace` read-only; `--mount HOST:DEST[:ro]` adds extra binds;
`--dir` defaults to a per-sandbox directory under `~/.local/share/sandbox`.
`SANDBOX_CLI=pi` changes the default agent for `code`; `SANDBOX_IMAGE` and
`SANDBOX_PREFIX` change the image tag and the container/volume prefix.

Old habits still work: `sandbox.sh <workspace-dir> [slug]` means
`new <slug> --dir <dir>`, and `sandbox.sh exec <slug>` means `sandbox.sh code <slug>`.

## Agents

Pinned in the Dockerfile, installed under `/opt/agents/<name>` with a one-line
wrapper in `/usr/local/bin`, and each one `--version`-checked during the build.
All three are self-contained binaries, so the image carries no node base and no
agent needs npm at run time.

| Agent | Upstream | Pin | Drop it |
| :-- | :-- | :-- | :-- |
| `prime-agent` | [Prime Agent](https://github.com/PrimeIntellect-ai/prime-agent) | `PRIME_AGENT_INSTALL_SH` | `--build-arg INSTALL_PRIME_AGENT=0` |
| `pi` | [pi.dev](https://pi.dev) | `PI_VERSION` | `--build-arg INSTALL_PI=0` |
| `opencode` | [opencode.ai](https://opencode.ai) (OpenCode 2) | `OPENCODE_VERSION` | `--build-arg INSTALL_OPENCODE=0` |

Both provider configs are mounted read-only into **every** sandbox, because
neither one holds a secret: they carry base URLs and the *name* of the key
variable (`LOCAL_LLM_KEY`), never a key. `sandbox.sh new` passes
`LOCAL_LLM_KEY=dummy` unless you export a real value first, which is why the old
`--agent` flag is now a no-op.

| Mounted at | Read by |
| :-- | :-- |
| `/root/.prime/agent/models.json` | prime-agent |
| `/root/.pi/agent/models.json` | pi |
| `/root/.config/opencode/opencode.json` | opencode |

Sessions and caches land in the home volume (`~/.prime/agent`, `~/.pi/agent`,
`~/.local/share/opencode`), so they survive rebuilds. Two caveats:

* **Do not upgrade inside a sandbox.** `pi update`, `opencode upgrade` and the
  prime-agent installer write into `/root`, which shadows the pinned copy for
  that one sandbox and never propagates. Bump the build arg and rebuild.
* **A project's own config wins.** opencode merges an `opencode.json` from the
  mounted workspace over the global one, and pi reads `.pi/` and `AGENTS.md`
  from it. Correct behaviour, but it is how a repo silently changes your model.

## Security posture

* **Isolated rootless network** (not host): the host's own loopback is
  unreachable and there are no inbound ports. Outbound TCP still goes anywhere
  routable, **including the LAN** — measured from the `cloud` sandbox:
  `core:8443` and `core:22` both connect. It is NAT, **not** a firewall, so
  credentials are the boundary: a sandbox holds none unless you hand it some.
* **`no-new-privileges`**, **`--cap-drop ALL`**, re-adding only what apt/npm
  needs (CHOWN, DAC_OVERRIDE, FOWNER, FSETID, KILL, SETGID, SETUID, SETPCAP,
  SYS_CHROOT).
* **`--pids-limit`** contains fork bombs and runaway builds; **`/var/tmp` is a
  bounded tmpfs** so build scratch dies with the container instead of filling
  the SSD (that is what once leaked 325 GB of `container_images_storage*`).
* **Provider configs bound `:ro`**; no host `$HOME` or dotfiles mounted.
* **Per-sandbox home volume** keeps one sandbox's installs, sessions and
  credentials out of every other one.
* **The bound dir is RW by design**: the project is the trust boundary —
  anything the agent can do to it, it will legitimately do.

## Fleet access (LXD)

Every sandbox ships the LXD project's `lxc` client (static, pinned in the
Dockerfile) and reaches a host's API at `https://<host>:8443` over outbound NAT.
Trust is a **client certificate held by that one sandbox**, kept in its home
volume at `/root/.config/lxc`, so it survives rebuilds and re-creates.

```bash
sandbox.sh new probe --fleet                              # prints the flow you need
lxc config trust add --name sandbox-probe --projects default   # ON THE LXD HOST, once
lxc remote add core '<token>'                              # INSIDE THE SANDBOX
lxc list core: --format=json                               # verify
```

Nothing fleet-side works before that trust exists; `403 Forbidden` is the tell.
Tokens expire in ~3 days; trust entries do not, so revoke retired sandboxes
with `lxc config trust remove <fingerprint>` and audit now and then with
`lxc config trust list`. `--purge` destroys the cert, so a re-created sandbox
needs a new token.

**Grant it deliberately.** Since the network reaches the LAN, a sandbox holding
that cert is a fleet operator: any project you mount in it, and any script you
run in it, inherits the credential. Fine for your own repos; give fleet work its
own sandbox (`--fleet`) and keep untrusted code out of that one.

## Changing the LLM / model

One gateway, described twice — once per config dialect:

* [`podman/models.json`](podman/models.json): `providers.local.baseUrl` and
  `providers.local.models[]` — one file, read by both prime-agent and pi (pi's
  schema, if you want editor validation: `https://pi.dev/schemas/models.schema.json`).
* [`podman/opencode.json`](podman/opencode.json): `providers.local.settings.baseURL`,
  its `models{}` and the default `model` (`local/llm`).

Both are live binds, picked up on the next agent start, no rebuild needed.
Caveat: a running agent caches its model catalog, so leave the TUI (or
`sandbox.sh stop`/`start`) after editing. Check what the gateway actually serves
with `curl -s https://llm.linole.org/v1/models`.

`apiKey` in `models.json` is the literal string `LOCAL_LLM_KEY`, which works
because the gateway ignores the key. For an endpoint that checks it, pi
interpolates `$NAME` and `${NAME}` there — write `"${LOCAL_LLM_KEY}"` and export
the value before `sandbox.sh new` so it reaches the container env. prime-agent
shares that file, so re-check it after switching the literal for an
interpolation.

## Updating

```bash
sandbox.sh build                       # re-fetches the pinned agent releases
sandbox.sh new <name> [flags]          # recreate on the new image; home volume survives
sandbox.sh agents                      # confirm the versions you got
```

## Migrating the prime-agent sandbox

Identifiers were generalised: image `prime-agent:latest` → `sandbox:latest`,
containers and volumes `prime-agent-<name>…` → `sandbox-<name>…`, default work
dir `~/.local/share/prime-agent` → `~/.local/share/sandbox`. `sandbox.sh list`
still lists the old containers, so nothing gets orphaned while you migrate.

```bash
podman volume create sandbox-cloud-home
podman run --rm -v prime-agent-cloud-home:/from:ro -v sandbox-cloud-home:/to \
    docker.io/library/debian:trixie-slim sh -c 'cp -a /from/. /to/.'
sandbox.sh build
sandbox.sh new cloud --dir ~/repos/cloud
sandbox.sh code cloud                     # sessions, dotfiles and the lxc cert are there
podman rm -f prime-agent-cloud && podman volume rm prime-agent-cloud-home
podman image rm prime-agent:latest
```

Copying the home volume carries the LXD client cert with it, so the existing
trust entry keeps working; its name still reads `prime-agent-cloud`, which you
can fix on the host with `lxc config trust edit <fingerprint>`.

Older still: before the first merge, state lived in a `prime-agent-<name>-state`
volume mounted at `/home/agent/.prime/agent` and the cert in its own volume.
Seed the home volume from those instead:

```bash
podman run --rm -v prime-agent-cloud-state:/from:ro -v sandbox-cloud-home:/to \
    docker.io/library/debian:trixie-slim sh -c \
    'mkdir -p /to/.prime/agent /to/.config/lxc
     cp -a /from/. /to/.prime/agent/
     cp -a /from/lxc-client/lxc/. /to/.config/lxc/'
```

## Notes / troubleshooting

- **First prime-agent run re-provisions the IPython kernel** into the home
  volume; it is deliberately not baked in, so it survives rebuilds.
- **An agent CLI is missing** — they install to `/opt/agents/<name>` with a
  wrapper in `/usr/local/bin`, never under `/root`: `/root` is a volume, and
  anything installed there freezes at volume-creation time instead of updating
  on rebuild. Keep the wrappers if you restructure the Dockerfile.
- **No node/npm in the image** — the agents are self-contained binaries. If you
  want npm-installed CLIs or npx-based MCP servers:
  `sandbox.sh build --build-arg EXTRA_PACKAGES="nodejs npm"`, or install them
  inside a sandbox so they land in its home volume.
- **Builds inside a sandbox hit the 8 GB `/var/tmp` cap** — raise `VARTMP_SIZE`
  in `sandbox.sh`; the cap bounds leak damage, it is not meant to be tight.
- **Outbound calls fail** — DNS and TCP work by default through slirp4netns. If
  `https://llm.linole.org` is unreachable, fix the host first.

## Out of scope

GPU pass-through (the agents are CPU-only), headless/automation of the TUIs
(`pi --print`, `opencode run` and `prime-agent`'s own modes already cover scripting),
quadlet auto-start on boot (deliberately deferred — the flags translate 1:1 to a
`.container` unit when it ever matters), nested podman inside a sandbox (the
hardening drops the privileges it needs; use the LXD fleet for that).
