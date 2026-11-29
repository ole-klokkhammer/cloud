#!/usr/bin/env bash
#
# sandbox.sh — hardened rootless podman sandboxes from ONE image
#              (podman/Dockerfile). No compose, no systemd, no config dir.
#              Generic on purpose: a Debian workbench you drop into, with the
#              tooling and the coding agents set up before you get there.
#
#   sandbox.sh build [podman build args...]                 build sandbox:latest
#   sandbox.sh new <name> [--dir DIR] [--ro] [--fleet]
#                      [--mount HOST:DEST[:ro]]...          create/refresh a sandbox
#   sandbox.sh code <name> [cli] [args...]                  a coding agent TUI inside it
#   sandbox.sh agents                                       what the image has baked in
#   sandbox.sh task <dir> [--ro] [--mount ...] -- <cmd...>  ephemeral, nothing kept
#   sandbox.sh shell <name> | run <name> <cmd...> | logs <name>
#   sandbox.sh list | start <name> | stop <name> | remove <name> [--purge]
#
#   Legacy shorthands still work:
#       sandbox.sh <workspace-dir> [slug]   ==   sandbox.sh new <slug> --dir <dir>
#       sandbox.sh exec <slug>              ==   sandbox.sh code <slug>
#       --agent                             ==   accepted and ignored (see below)
#
# Three coding agents ship in the image, so a fresh sandbox is usable the moment
# it exists: prime-agent, pi and opencode. Run one with 'code <name> [cli]'
# (default $SANDBOX_CLI, else prime-agent). Pin or drop them in the Dockerfile
# with PI_VERSION / OPENCODE_VERSION / INSTALL_PI=0 / INSTALL_OPENCODE=0.
# They share one local gateway through two read-only binds, mounted in every
# sandbox:
#   podman/models.json   -> /root/.prime/agent/models.json   (prime-agent)
#                           /root/.pi/agent/models.json       (pi)
#   podman/opencode.json -> /root/.config/opencode/opencode.json (opencode)
# Both carry base URLs and env-var NAMES, never secrets, which is why the old
# --agent flag became a no-op.
#
# Three tiers, so nothing sits in the wrong place:
#   image                 stable shared tooling + the agent CLIs (rebuild any time;
#                         containers are disposable, they are not immortal)
#   <name>-home volume    /root: agent sessions and caches, CLIs you installed
#                         yourself (npm i -g, installers), ~/.config, ~/.cache and
#                         the LXD client cert. Survives rebuild, reboot and remove;
#                         only --purge kills it.
#   DIR at /workspace     your checkout or task dir: node_modules, .venv, build
#                         output. Belongs to the project, not to the image.
#
# Containers are recreatable: rootless podman does not restore them after a host
# reboot and image updates need a recreate anyway, so re-run 'new' whenever you
# sit down on a project. It is idempotent and the home volume keeps everything.
#
# Security posture (also in the README): isolated rootless network,
# no-new-privileges, capabilities dropped to what apt/npm needs, pids limit,
# bounded /var/tmp. The network is outbound NAT, NOT a firewall, so credentials
# are the boundary: a sandbox holds none unless you hand it some.

set -euo pipefail

IMAGE="${SANDBOX_IMAGE:-sandbox:latest}"
PREFIX="${SANDBOX_PREFIX:-sandbox}"
LEGACY_PREFIX="prime-agent"      # pre-genericization containers; 'list' still shows them
APPLIANCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PODMAN_DIR="${APPLIANCE_DIR}/podman"
MODELS_JSON="${PODMAN_DIR}/models.json"
OPENCODE_JSON="${PODMAN_DIR}/opencode.json"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/sandbox"
AGENT_CLIS=(prime-agent pi opencode)
TZ_NAME="Europe/Oslo"
PIDS_LIMIT=4096
VARTMP_SIZE="8g"
HARDENING_CAPS=(CHOWN DAC_OVERRIDE FOWNER FSETID KILL SETGID SETUID SETPCAP SYS_CHROOT)

PODMAN_HARDENING_FLAGS=(
    --security-opt no-new-privileges
    --cap-drop ALL
    --pids-limit "$PIDS_LIMIT"
    --tmpfs "/var/tmp:rw,nosuid,nodev,size=$VARTMP_SIZE"
)
for _cap in "${HARDENING_CAPS[@]}"; do
    PODMAN_HARDENING_FLAGS+=(--cap-add "$_cap")
done
unset _cap

die() { echo "sandbox.sh: error: $*" >&2; exit 1; }
sanitize() { echo "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }
unit() { echo "${PREFIX}-$1"; }
require_image() {
    podman image exists "$IMAGE" >/dev/null 2>&1 \
        || die "image ${IMAGE} missing: ${APPLIANCE_DIR}/sandbox.sh build"
}

# parse_opts: --agent/--ro/--fleet/--dir/--mount may appear anywhere; plain words
# land in POS; everything after a bare -- lands in CMD (the command for 'task').
parse_opts() {
    RO="" MOUNT_ARGS=() FLEET=0 DIR="" POS=() CMD=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --)        shift; CMD=("$@"); break ;;
            --agent)   shift ;;   # no-op: provider config is mounted in every sandbox
            --ro)      RO=":ro"; shift ;;
            --fleet)   FLEET=1; shift ;;
            --dir)     [ $# -ge 2 ] || die "--dir needs a path"; DIR="$2"; shift 2 ;;
            --dir=*)   DIR="${1#--dir=}"; shift ;;
            --mount)   [ $# -ge 2 ] || die "--mount needs HOST:DEST[:ro]"; MOUNT_ARGS+=(-v "$2"); shift 2 ;;
            --mount=*) MOUNT_ARGS+=(-v "${1#--mount=}"); shift ;;
            -*)        die "unknown option: $1" ;;
            *)         POS+=("$1"); shift ;;
        esac
    done
}

new() {
    local name="${1:?usage: sandbox.sh new <name> [--dir DIR] [--ro] [--fleet] [--mount HOST:DEST[:ro]]...}"
    shift
    parse_opts "$@"
    [ ${#POS[@]} -eq 0 ] || die "unexpected argument: ${POS[0]} ('new' takes only <name>)"
    [ ${#CMD[@]} -eq 0 ] || die "'new' takes no command"
    name="$(sanitize "$name")"
    [ -n "$name" ] || die "could not derive a name"
    [ -z "$DIR" ] || [ -d "$DIR" ] || die "no such directory: $DIR"
    [ -f "$MODELS_JSON" ]   || die "models.json not found at ${MODELS_JSON}"
    [ -f "$OPENCODE_JSON" ] || die "opencode.json not found at ${OPENCODE_JSON}"
    require_image

    local u home work
    u="$(unit "$name")"
    home="${u}-home"
    work="${DIR:-${DATA_DIR}/${name}/work}"
    mkdir -p "$work"

    # Provider config for the three agents: base URLs and env-var names, no secrets.
    local extra=(
        -v "${MODELS_JSON}:/root/.prime/agent/models.json:ro"
        -v "${MODELS_JSON}:/root/.pi/agent/models.json:ro"
        -v "${OPENCODE_JSON}:/root/.config/opencode/opencode.json:ro"
        -e "LOCAL_LLM_KEY=${LOCAL_LLM_KEY:-dummy}"
    )

    podman run -d --replace --name "$u" --hostname "$u" \
        --restart unless-stopped \
        --workdir /workspace \
        "${PODMAN_HARDENING_FLAGS[@]}" \
        -e TZ="$TZ_NAME" \
        -v "${work}:/workspace${RO}" \
        -v "${home}:/root" \
        "${extra[@]}" "${MOUNT_ARGS[@]}" \
        "$IMAGE" sleep infinity >/dev/null

    echo "sandbox ${u}"
    echo "  workspace : ${work} -> /workspace${RO}"
    echo "  home      : volume ${home} -> /root   (survives rebuild, reboot, remove)"
    echo "  agents    : ${AGENT_CLIS[*]}  (provider config mounted ro, holds no secrets)"
    echo "  enter     : ${APPLIANCE_DIR}/sandbox.sh shell ${name}"
    echo "  code      : ${APPLIANCE_DIR}/sandbox.sh code ${name} [${AGENT_CLIS[0]}|pi|opencode]"
    if [ "$FLEET" -eq 1 ]; then
        echo "  fleet     : the lxc client is in the image; its cert lives in the home"
        echo "              volume at /root/.config/lxc. To grant this sandbox the fleet:"
        echo "                host : lxc config trust add --name ${u} --projects default"
        echo "                here : lxc remote add core '<token>'   (inside the sandbox)"
        echo "              revoke: lxc config trust remove <fingerprint>"
    fi
}

# code: run a coding agent TUI in the sandbox. Anything on the image's PATH works,
# so CLIs you installed into the home volume start the same way.
code() {
    local name="${1:?usage: sandbox.sh code <name> [cli] [args...]}"
    shift
    local cli="${1:-${SANDBOX_CLI:-${AGENT_CLIS[0]}}}"
    if [ $# -gt 0 ]; then shift; fi
    podman exec -it "$(unit "$name")" "$cli" "$@"
}

# agents: smoke-test the image — version of every CLI it is supposed to ship.
agents() {
    require_image
    # The version's exit status is the signal: a CLI can print text and still be
    # broken (a wrapper that mangles "$@" makes pi treat --version as a prompt),
    # so the status is kept instead of being swallowed by a pipe into head.
    podman run --rm "${PODMAN_HARDENING_FLAGS[@]}" "$IMAGE" \
        sh -c 'rc=0
               for c in "$@"; do
                   printf "%-14s" "$c"
                   if ! command -v "$c" >/dev/null 2>&1; then echo "not installed"; rc=1; continue; fi
                   out=$("$c" --version 2>&1); st=$?
                   first=$(printf "%s\n" "$out" | head -n 1)
                   if [ "$st" -eq 0 ]; then
                       printf "%s\n" "$first"
                   else
                       printf "%s  (--version exited %s)\n" "$first" "$st"; rc=1
                   fi
               done
               exit "$rc"' sh \
        "${AGENT_CLIS[@]}" lxc
}

task() {
    local dir="${1:?usage: sandbox.sh task <dir> [--ro] [--mount ...] -- <cmd...>}"
    shift
    [ -d "$dir" ] || die "no such directory: $dir"
    parse_opts "$@"
    [ ${#POS[@]} -eq 0 ] || die "unexpected argument: ${POS[0]} (dir is the only positional)"
    [ ${#CMD[@]} -gt 0 ] || die "task needs a command, e.g. sandbox.sh task . -- make lint"
    require_image
    podman run --rm -i \
        --workdir /workspace \
        "${PODMAN_HARDENING_FLAGS[@]}" \
        -e TZ="$TZ_NAME" \
        -v "${dir}:/workspace${RO}" \
        "${MOUNT_ARGS[@]}" \
        "$IMAGE" "${CMD[@]}"
}

remove() {
    local name="${1:?usage: sandbox.sh remove <name> [--purge]}"
    local purge="${2:-}"
    podman rm -f "$(unit "$name")" >/dev/null 2>&1 || true
    if [ "$purge" = "--purge" ]; then
        rm -rf "${DATA_DIR:?}/$(sanitize "$name")"
        podman volume rm "$(unit "$name")-home" >/dev/null 2>&1 || true
        podman volume rm "$(unit "$name")-state" >/dev/null 2>&1 || true
        podman volume rm "$(unit "$name")-lxc-client" >/dev/null 2>&1 || true
        echo "purged $(unit "$name"): container, home volume and default work dir"
    else
        echo "removed $(unit "$name") (home volume and work dir kept; --purge to drop them)"
    fi
}

list() {
    podman ps -a --filter "name=^${PREFIX}-" --filter "name=^${LEGACY_PREFIX}-" \
        --format '{{.Names}}\t{{.Status}}\t{{.Image}}' || true
}

# legacy: sandbox.sh <workspace-dir> [slug]
legacy() {
    local ws="$1" slug="${2:-}"
    [ -z "$slug" ] && slug="$(sanitize "$(basename "$(realpath "$ws")")")"
    new "$slug" --dir "$ws"
}

case "${1:-list}" in
    build)  shift; exec podman build -t "$IMAGE" "${APPLIANCE_DIR}/podman" "$@" ;;
    new)    shift; new "$@" ;;
    code|agent|exec) shift; code "$@" ;;
    agents) agents ;;
    task)   shift; task "$@" ;;
    shell)  shift; podman exec -it "$(unit "${1:?name}")" bash ;;
    run)    shift; podman exec "$(unit "${1:?name}")" "${@:2}" ;;
    list)   list ;;
    logs)   shift; podman logs -f --tail 40 "$(unit "${1:?name}")" ;;
    start)  shift; podman start "$(unit "${1:?name}")" ;;
    stop)   shift; podman stop "$(unit "${1:?name}")" ;;
    remove) shift; remove "$@" ;;
    -h|help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ;;
    *)      [ -d "${1:-}" ] && exec "${BASH_SOURCE[0]}" new "${2:-$(sanitize "$(basename "$(realpath "$1")")")}" --dir "$1" \
                   || die "unknown command: $1 (see 'sandbox.sh help')" ;;
esac
