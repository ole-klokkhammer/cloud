# sandbox

Local coding sandboxes: hardened rootless podman workbenches from one image,
driven by one script (`sandbox.sh`). Each sandbox is a keep-alive box you drop
into — a coding agent's TUI or a plain shell — with your project mounted at
`/workspace`. Containers are disposable; your state lives in a per-sandbox
volume and in the project itself.

The image bakes in the stuff that costs a minute every time: a work toolset
(ripgrep, jq, yq, sqlite3, build-essential, curl/ssh, …) and three coding
agents — **prime-agent**, **pi** and **opencode**.

## Get started

```bash
cd ~/workspace/sysint-knowledge

./sandbox.sh init       # once: seed .sandbox/ configs, build both images,
                        #        start the egress proxy (~5-10 min first run)

./sandbox.sh new sysint-knowledge --dir ~/workspace/sysint-knowledge   # create a sandbox for a project
./sandbox.sh code sysint-knowledge                          # start the default agent (prime-agent)
```

Then, inside or outside the sandbox:

```bash
./sandbox.sh code sysint-knowledge pi          # or pi, or opencode
./sandbox.sh shell sysint-knowledge            # or a plain shell
./sandbox.sh run sysint-knowledge make test    # a one-off command
```

The sandbox stays alive between sessions. Next time you sit down on a project,
just re-run `new` — it is idempotent, and the home volume keeps agent sessions
and anything you installed.

```bash
./sandbox.sh list                        # what exists
./sandbox.sh remove sysint-knowledge                 # drop the container (state kept)
./sandbox.sh remove sysint-knowledge --purge         # drop everything for that sandbox
```

Prefer to see before you create? `./sandbox.sh render sysint-knowledge --dir ~/workspace/sysint-knowledge/tools`
prints the exact `podman run` command without running it.

## What is where

| Where | What | Lifetime |
| :-- | :-- | :-- |
| the image | toolset + the three agent CLIs | rebuilt any time; containers are disposable |
| `sandbox-<name>-home` volume (`/root`) | agent sessions, installed CLIs, dotfiles | survives rebuild, reboot and `remove` |
| the bound dir (`/workspace`) | your project: `node_modules`, `.venv`, build output | the project itself |
| `.sandbox/` (gitignored) | your live configs, seeded by `init` | until you delete it |

Containers are **recreatable, not immortal**: rootless podman does not restore
them after a host reboot, and image updates need a recreate anyway. That is
why `new` is the command you re-run — not `start`.

## The files

| File | Purpose |
| :-- | :-- |
| [`sandbox.sh`](sandbox.sh) | the whole CLI: init / build / new / code / shell / run / task / proxy / remove |
| [`workload/Dockerfile`](workload/Dockerfile) | the one image: Debian trixie + toolset + the three agents |
| `workload/*.example` | templates for the agent gateway configs |
| `compose.yaml.example` | template for the service registry — seeded to `.sandbox/compose.yaml` by `init`; `new` inserts a service per sandbox, `remove` strips it |
| `egress/Dockerfile`, `egress/squid.conf.example` | the shared egress proxy (optional, see below) |
| `.sandbox/models.json` | (live) provider + model config for prime-agent and pi |
| `.sandbox/opencode.json` | (live) the same gateway in opencode's config format |
| `.sandbox/squid.conf` | (live) proxy access rules |

`sandbox.sh init` copies the `*.example` templates into `.sandbox/`. Re-run it
after pulling changes; it never overwrites your edits unless you pass `--force`.

## Agents

Pinned in the Dockerfile, installed under `/opt/agents/<name>` with a wrapper
in `/usr/local/bin`, each `--version`-checked at build time. All three are
self-contained binaries — no node base, no npm at run time.

| Agent | Upstream | Pin | Drop it |
| :-- | :-- | :-- | :-- |
| `prime-agent` | [Prime Agent](https://github.com/PrimeIntellect-ai/prime-agent) | `PRIME_AGENT_INSTALL_SH` | `--build-arg INSTALL_PRIME_AGENT=0` |
| `pi` | [pi.dev](https://pi.dev) | `PI_VERSION` | `--build-arg INSTALL_PI=0` |
| `opencode` | [opencode.ai](https://opencode.ai) (OpenCode 2) | `OPENCODE_VERSION` | `--build-arg INSTALL_OPENCODE=0` |

The gateway configs are mounted read-only into **every** sandbox. Neither holds
a secret: base URLs and the *name* of the key variable (`LOCAL_LLM_KEY`), never
a key. `new` passes `LOCAL_LLM_KEY=dummy` unless you export a real value first.

Two caveats:

* **Do not upgrade inside a sandbox.** `pi update`, `opencode upgrade` and the
  prime-agent installer write into `/root`, which shadows the pinned copy for
  that one sandbox and never propagates. Bump the build arg and rebuild.
* **A project's own config wins.** opencode merges an `opencode.json` from the
  workspace over the global one, and pi reads `.pi/` and `AGENTS.md` from it.
  Correct behaviour, but it is how a repo silently changes your model.

## Shared egress proxy

One squid container that sandboxes route their HTTP(S) through. `init` builds
and starts it automatically, so the default setup path produces sandboxes with
squid-wired egress. Manage it directly with:

```bash
./sandbox.sh proxy build
./sandbox.sh proxy start     # also creates the sandbox-internal network
./sandbox.sh proxy logs      # who went where
./sandbox.sh proxy stop|restart|rm
```

While the proxy is running, `new` and `task` wire into it automatically: the
sandbox joins the internal network and gets `http_proxy`/`https_proxy` set.
`new` **warns** when the proxy is not running, because the sandbox then gets
direct egress instead. Force it per container with `--proxy` / `--no-proxy`.

* The proxy publishes **no host port** and its ACLs only accept the sandbox
  subnet — it cannot be used from the host or from sandboxes that did not join.
* **`sandbox-internal` is an internal network** (no NAT, no gateway): squid is
  the only way out, attached to both it and the internet-capable default
  network. Traffic that honours the proxy env vars goes through squid; traffic
  that ignores them has no route out. The name is pinned by `name:` in the
  compose networks section (the compose *key* is still `sandbox-net`), so
  `sandbox.sh` does not depend on compose's project-prefix rule. `proxy start`
  creates the network itself (`podman network create --internal`) so the flag
  is explicit; compose reuses an existing network.
* **Name resolution:** sandboxes resolve only the `proxy` alias (aardvark-dns
  handles container names on internal networks). squid resolves the actual
  target domains itself, via `dns_nameservers` in `squid.conf` — *not* through
  the container DNS forwarder, whose forwarding is unreliable for internal
  networks (symptom of a broken path: `ERR_DNS_FAIL` in `proxy logs` /
  "retry failed" inside agents). Keep those nameservers reachable from the
  proxy (it has a route via the default network). `proxy start` health-checks
  the full path (client → squid → DNS → target) and warns if it fails.
* `.sandbox/squid.conf` is a live bind: edit it, then `proxy restart`, no rebuild.
* Keep `PROXY_SUBNET` in `sandbox.sh` and the `src` ACL in `squid.conf` equal —
  `proxy start` fails fast if they drift.
* `.sandbox/squid.conf` has a commented `private_dst` block: enable it if
  sandboxes should reach the internet only, never the LAN.

**Enforced while the proxy is up, open when it is not.** A sandbox created
while `sandbox-proxy` runs joins the internal network — its egress really does
go through squid. Recreate it with `--no-proxy` (or while the proxy is down —
`new` warns in that case) and it gets the default network with normal NAT
instead: the choice is made at `new` time, so re-run `new` to switch.

## Changing the model

Edit `.sandbox/models.json` (prime-agent + pi) and `.sandbox/opencode.json`
(opencode). Both are live binds — picked up on the next agent start, no rebuild.
A running agent caches its catalog, so leave the TUI (or `stop`/`start`) after
editing. Check what the gateway serves with `curl -s https://llm.linole.org/v1/models`.

`apiKey` is the literal string `LOCAL_LLM_KEY`, which works because the gateway
ignores it. For an endpoint that checks it, write `"${LOCAL_LLM_KEY}"` and
export the value before `sandbox.sh new` so it reaches the container env.

## Updating

```bash
./sandbox.sh build            # re-fetches the pinned agent releases
./sandbox.sh new <name>       # recreate on the new image; home volume survives
./sandbox.sh agents           # confirm the versions you got
```

## Security posture

* **Isolated rootless network**: no inbound ports, host loopback unreachable.
  Outbound goes anywhere routable, including the LAN — NAT, not a firewall, so
  credentials are the boundary.
* **`no-new-privileges`, `--cap-drop ALL`** plus only what apt/npm needs;
  `--pids-limit` against fork bombs; `/var/tmp` a bounded tmpfs so build
  scratch dies with the container.
* **Configs bound `:ro`**; no host `$HOME` or dotfiles mounted.
* **Per-sandbox home volume** keeps one sandbox's installs and sessions out of
  every other one.
* **The bound dir is RW by design**: the project is the trust boundary.

## Troubleshooting

- **First prime-agent run re-provisions the IPython kernel** into the home
  volume; deliberately not baked in, so it survives rebuilds.
- **An agent CLI is missing** — they live in `/opt/agents/<name>` with wrappers
  in `/usr/local/bin`, never under `/root` (a volume freezes installs made
  there). Keep the wrappers if you restructure the Dockerfile.
- **No node/npm in the image** — for npm CLIs or npx MCP servers:
  `sandbox.sh build --build-arg EXTRA_PACKAGES="nodejs npm"`, or install inside
  a sandbox so they land in its home volume.
- **Builds hit the 8 GB `/var/tmp` cap** — raise `VARTMP_SIZE` in `sandbox.sh`.
- **Outbound calls fail** — DNS and TCP work through pasta/slirp4netns by
  default; if the gateway is unreachable, fix the host first.
- **Agent says "retry failed" / squid logs `ERR_DNS_FAIL`** — squid's
  `dns_nameservers` in `.sandbox/squid.conf` point at unreachable DNS. Fix:
  set them to reachable resolvers (LAN DNS or public), then `proxy restart`.
  `proxy start` warns immediately if the full egress path is broken.
- **`new` says configs are missing** — run `./sandbox.sh init`.

## Flags and environment

`--ro` mounts `/workspace` read-only. `--mount HOST:DEST[:ro]` adds binds.
`--dir` defaults to `~/.local/share/sandbox/<name>/work`. `SANDBOX_CLI=pi`
changes the default agent. `SANDBOX_IMAGE` changes the image tag.

### Env vars for tools (`--env` / `--secret`)

New tools often need env vars (API keys, endpoints, flags). Two flags on
`new` and `task`, matching two trust levels:

```bash
export FOO_API_KEY=sk-...                       # bare KEY reads the host env
sandbox.sh new cloud --env FOO_API_KEY          # -> compose 'environment:' block
                         --env TOOL_MODE=fast   # KEY=VALUE for non-secrets
                         --secret FOO_API_KEY   # -> .sandbox/cloud.env only
```

- **`--env KEY[=VALUE]`** — interpolated into the sandbox's service block in
  `.sandbox/compose.yaml` (gitignored; same trust level as `LOCAL_LLM_KEY`).
  A bare `KEY` is read from the host environment, so the value never lands in
  your shell history or the service block's source.
- **`--secret KEY[=VALUE]`** — written to `.sandbox/<name>.env` (chmod 600,
  gitignored) and referenced via compose `env_file:`; `render` prints only the
  file path, never values. `remove <name>` deletes the file.
- **`task`** accepts both, passed straight through as `-e` (nothing persisted).

Rule of thumb: secret → `--secret`; shared non-secret config → a
`.sandbox/<tool>.json`-style read-only bind (see the agents); fleet-wide
defaults → the image (`EXTRA_PACKAGES`, wrapper env in the Dockerfile). Sandboxes
never inherit the host environment automatically — "a sandbox holds no
credentials unless you hand it some" applies to env vars too.

Legacy shorthands: `sandbox.sh <dir> [slug]` means `new <slug> --dir <dir>`;
`sandbox.sh exec <slug>` means `code <slug>`.

## Out of scope

GPU pass-through (agents are CPU-only), headless TUI automation (`pi --print`,
`opencode run` cover scripting), quadlet auto-start on boot (deferred — the
flags translate 1:1 to a `.container` unit if it ever matters), nested podman
inside a sandbox (the hardening drops the privileges it needs).

## Appendix: migrating from the old prime-agent appliance

Identifiers were generalised: `prime-agent:latest` → `sandbox:latest`,
`prime-agent-<name>…` → `sandbox-<name>…`, work dir
`~/.local/share/prime-agent` → `~/.local/share/sandbox`. `sandbox.sh list`
still shows the old containers, so nothing gets orphaned mid-migration.

```bash
podman volume create sandbox-cloud-home
podman run --rm -v prime-agent-cloud-home:/from:ro -v sandbox-cloud-home:/to \
    docker.io/library/debian:trixie-slim sh -c 'cp -a /from/. /to/.'
./sandbox.sh build
./sandbox.sh new cloud --dir ~/repos/cloud   # sessions and dotfiles are there
podman rm -f prime-agent-cloud && podman volume rm prime-agent-cloud-home
podman image rm prime-agent:latest
```

Older still, state lived in a `prime-agent-<name>-state` volume:

```bash
podman run --rm -v prime-agent-cloud-state:/from:ro -v sandbox-cloud-home:/to \
    docker.io/library/debian:trixie-slim sh -c \
    'mkdir -p /to/.prime/agent
     cp -a /from/. /to/.prime/agent/'
```