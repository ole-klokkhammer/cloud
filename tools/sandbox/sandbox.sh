#!/usr/bin/env bash
#
# sandbox.sh — hardened rootless podman sandboxes.
# Design, security posture and troubleshooting: README.md next to this file.
#
#   sandbox.sh init                        seed .sandbox/ from the *.example
#                                          templates; build + start the proxy
#   sandbox.sh build [args...]             build sandbox:latest
#   sandbox.sh new <name> [--dir DIR] [--ro] [--mount HOST:DEST[:ro]]...
#                [--env KEY[=VALUE]]... [--secret KEY[=VALUE]]...
#                                          register a sandbox in
#                                          .sandbox/compose.yaml and bring it up
#   sandbox.sh render <name> [flags]       print the block 'new' would insert
#   sandbox.sh code <name> [cli] [args]    coding-agent TUI inside it
#   sandbox.sh agents                      version-check the baked-in CLIs
#   sandbox.sh task <dir> [flags] -- cmd   ephemeral run, nothing kept
#   sandbox.sh shell|run|logs <name>       enter / exec / follow logs
#   sandbox.sh list|start|stop <name>      lifecycle
#   sandbox.sh remove <name> [--purge]     drop from registry (--purge: volume too)
#   sandbox.sh proxy build|start|stop|restart|logs|rm
#                                          shared squid egress proxy
#
# Env: --env interpolates into the compose block (bare KEY reads the host
# environment); --secret is stored in .sandbox/<name>.env (600, gitignored,
# referenced via env_file so 'render' never prints it; 'remove' deletes it).
# Egress: automatic through the shared squid proxy while it runs; --proxy /
# --no-proxy override. Legacy: 'sandbox.sh <dir> [slug]' == new; --agent is a
# no-op (provider configs are mounted in every sandbox).
#
# Tiers: image = shared tooling + agent CLIs (rebuild any time); the home
# volume at /root = your installs and sessions (survives rebuild, reboot and
# remove); DIR at /workspace = the project. Containers are disposable —
# re-run 'new' any time; it is idempotent and the volume keeps everything.

set -euo pipefail

# =============================================================================
# CONFIG — everything you would change lives here (the "top of compose.yaml")
# =============================================================================

IMAGE="${SANDBOX_IMAGE:-sandbox:latest}"
LEGACY_PREFIX="prime-agent"      # pre-genericization containers; 'list' still shows them
APPLIANCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# .sandbox/ holds the live, gitignored config seeded from *.example by 'init'.
SANDBOX_CFG_DIR="${APPLIANCE_DIR}/.sandbox"
MODELS_JSON="${SANDBOX_CFG_DIR}/models.json"
OPENCODE_JSON="${SANDBOX_CFG_DIR}/opencode.json"
COMPOSE_FILE="${SANDBOX_CFG_DIR}/compose.yaml"   # service registry; 'new'/'remove' manage blocks
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/sandbox"
AGENT_CLIS=(prime-agent pi opencode)
TZ_NAME="Europe/Oslo"
PIDS_LIMIT=4096
VARTMP_SIZE="8g"

# Shared squid egress proxy: a compose service on the internal sandbox network,
# publishing no host port. The network's real name is pinned by 'name:' in the
# compose file, so the script does not depend on compose's project-prefix rule.
PROXY_IMAGE="${SANDBOX_PROXY_IMAGE:-sandbox-proxy:latest}"
PROXY_NET="sandbox-internal"
PROXY_SUBNET="10.89.100.0/24"   # must match the src acl in squid.conf
PROXY_PORT=3128
PROXY_NO_PROXY="localhost,127.0.0.1,::1,host.containers.internal,.internal"
SQUID_CONF="${SANDBOX_CFG_DIR}/squid.conf"       # live bind; edit + 'proxy restart'
HARDENING_CAPS=(CHOWN DAC_OVERRIDE FOWNER FSETID KILL SETGID SETUID SETPCAP SYS_CHROOT)

# Same hardening as the compose x-hardening anchor, for podman-run paths (task).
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

# =============================================================================
# HELPERS
# =============================================================================

die() { echo "sandbox.sh: error: $*" >&2; exit 1; }
sanitize() { echo "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }
# Sandbox services: workload-<name> (compose service key; container_name pins it).
# The proxy is a fixed service named 'proxy' in the compose file.
unit() {
    if [ "$1" = "proxy" ]; then
        echo "proxy"
    else
        echo "workload-$1"
    fi
}
require_image() {
    podman image exists "$IMAGE" >/dev/null 2>&1 \
        || die "image ${IMAGE} missing: ${APPLIANCE_DIR}/sandbox.sh build"
}

# init: seed .sandbox/ (gitignored local config) from the committed
# *.example templates. Idempotent: existing files are left untouched unless
# --force, so your edits survive re-runs.
init() {
    local force="${1:-}"
    mkdir -p "$SANDBOX_CFG_DIR"
    local pair src dst
    for pair in "models.json:workload/models.json.example" "opencode.json:workload/opencode.json.example" "squid.conf:egress/squid.conf.example" "compose.yaml:compose.yaml.example"; do
        dst="${SANDBOX_CFG_DIR}/${pair%%:*}"
        src="${APPLIANCE_DIR}/${pair##*:}"
        [ -f "$src" ] || die "template missing: ${src}"
        if [ -e "$dst" ] && [ "$force" != "--force" ]; then
            echo "kept     : ${dst} (exists; --force to overwrite)"
        else
            cp "$src" "$dst"
            echo "created  : ${dst}"
        fi
    done
    # Default-on: build both images and start the proxy, so a fresh checkout
    # only needs 'new' to be usable. Output streams live; init stays tolerant
    # of failures (re-run 'build' / 'proxy build' if a step fails).
    echo
    if command -v podman >/dev/null 2>&1; then
        podman build -t "$PROXY_IMAGE" "${APPLIANCE_DIR}/egress" \
            || echo "warning: proxy image build failed; retry with 'sandbox.sh proxy build'"
        podman build -t "$IMAGE" "${APPLIANCE_DIR}/workload" \
            || echo "warning: sandbox image build failed; retry with 'sandbox.sh build'"
        "${APPLIANCE_DIR}/sandbox.sh" proxy start \
            || echo "warning: proxy did not start; run 'sandbox.sh proxy start'"
    else
        echo "warning: podman not found; build steps skipped"
    fi

    echo
    echo "edit ${MODELS_JSON}, ${OPENCODE_JSON}, ${SQUID_CONF}, then:"
    echo "  ./sandbox.sh new <name> --dir <project>"
}

proxy_up() {
    [ "$(podman inspect -f '{{.State.Running}}' "$(unit proxy)" 2>/dev/null)" = true ]
}

# ensure_net: the internal network is the egress enforcement (no route out
# except through squid). Created here, not by compose, so the flags are stable;
# compose reuses an existing network. See README 'Shared egress proxy'.
ensure_net() {
    podman network exists "${PROXY_NET}" 2>/dev/null && return 0
    podman network create --internal --subnet "$PROXY_SUBNET" \
        "${PROXY_NET}" >/dev/null \
        || die "could not create network ${PROXY_NET} (try: podman network rm -f ${PROXY_NET})"
}

# proxy_dns_check: exercise the full egress path (alias -> squid ACLs ->
# squid's dns_nameservers -> tunnel). A broken path otherwise shows up as a
# mystery "retry failed" inside agents. Needs curl in the proxy image; skips
# with a note if absent.
proxy_dns_check() {
    local probe="${1:-https://github.com}"
    podman run --rm --network "${PROXY_NET}" "$PROXY_IMAGE" \
        curl -sf -o /dev/null -m 10 -x "http://proxy:${PROXY_PORT}" "$probe" >/dev/null 2>&1 \
        && return 0
    # Distinguish "no curl in image" from "egress broken" before warning.
    podman run --rm --entrypoint sh "$PROXY_IMAGE" -c 'command -v curl' >/dev/null 2>&1 || {
        echo "note: proxy image has no curl; egress health-check skipped (rebuild via 'init' or 'proxy build')"
        return 0
    }
    echo "warning: egress health-check failed (client -> squid -> DNS -> ${probe})."
    echo "  check: '${BASH_SOURCE[0]##*/} proxy logs'; ensure dns_nameservers in ${SQUID_CONF} points at reachable DNS."
    return 1
}

require_compose() {
    [ -f "$COMPOSE_FILE" ] || die "compose file missing at ${COMPOSE_FILE} — run: sandbox.sh init"
}

compose() { podman compose -f "$COMPOSE_FILE" "$@"; }

# compose_upsert: insert or delete a sandbox's service + volume blocks in the
# compose file (BEGIN/END marker pairs; new blocks go below the <<< markers).
# Re-running 'new' for the same unit replaces its blocks in place.
compose_upsert() {
    local mode="$1" unit="$2" svcfile="$3" volfile="$4"
    local tmp has vhas
    tmp="$(mktemp)"
    # Does a block for this unit already exist? If yes, replace it in place;
    # only insert at the marker when it does not (checking during the single
    # awk pass would emit twice: the marker line comes BEFORE the block).
    has=0; vhas=0
    grep -q "  # BEGIN sandbox:${unit}" "$COMPOSE_FILE" && has=1
    grep -q "  # BEGIN volume:${unit}"  "$COMPOSE_FILE" && vhas=1
    if [ "$mode" = add ]; then
        grep -q '^  # <<< SANDBOX_SERVICES <<<' "$COMPOSE_FILE" \
            || { rm -f "$tmp"; die "services marker missing in ${COMPOSE_FILE} — re-run: sandbox.sh init --force"; }
        grep -q '^  # <<< SANDBOX_VOLUMES <<<' "$COMPOSE_FILE" \
            || { rm -f "$tmp"; die "volumes marker missing in ${COMPOSE_FILE} — re-run: sandbox.sh init --force"; }
    fi
    awk -v mode="$mode" -v unit="$unit" -v svcfile="$svcfile" -v volfile="$volfile" \
        -v has="$has" -v vhas="$vhas" '
        function emit(f,   line) { while ((getline line < f) > 0) print line; close(f) }
        # prefix match: the BEGIN lines carry a trailing "(generated by ...)" note
        index($0, "  # BEGIN sandbox:" unit) == 1 { skip=1; if (mode=="add") emit(svcfile); next }
        skip { if (index($0, "  # END sandbox:" unit) == 1) skip=0; next }
        index($0, "  # BEGIN volume:" unit) == 1  { vskip=1; if (mode=="add") emit(volfile); next }
        vskip { if (index($0, "  # END volume:" unit) == 1) vskip=0; next }
        $0 == "  # <<< SANDBOX_SERVICES <<<" { print; if (mode=="add" && !has) emit(svcfile); next }
        # A never-used registry can hold "volumes: {}" (valid empty mapping,
        # possibly with a trailing comment); first insert converts it to a
        # block mapping so the volume entries below are valid YAML.
        $0 ~ /^volumes: \{\}/ { print "volumes:"; next }
        $0 == "  # <<< SANDBOX_VOLUMES <<<"  { print; if (mode=="add" && !vhas) emit(volfile); next }
        { print }
    ' "$COMPOSE_FILE" > "$tmp" || { rm -f "$tmp"; return 3; }
    # If 'remove' emptied the volumes registry, a bare 'volumes:' is invalid
    # to compose ("volumes must be a mapping"); restore the empty flow mapping.
    if awk '/^volumes:$/{found=1; next}
            found && $0 !~ /^[ \t]*#/ && $0 !~ /^[ \t]*$/ {found=0}
            END{exit found ? 0 : 1}' "$tmp"; then
        sed -i 's/^volumes:$/volumes: {}  # empty registry/' "$tmp"
    fi
    mv "$tmp" "$COMPOSE_FILE"
}

# resolve_proxy: decide whether egress goes through the shared squid proxy and,
# if so, fill PROXY_FLAGS/PROXY_URL. Explicit --proxy/--no-proxy wins; otherwise
# it is automatic: on when the proxy container is running.
resolve_proxy() {
    PROXY_FLAGS=() PROXY_URL=""
    local use="${PROXY_MODE:-}"
    if [ -z "$use" ]; then
        if proxy_up; then use=1; else use=0; fi
        # Never degrade silently: without the proxy, egress is direct.
        [ "$use" -eq 1 ] || echo "warning: egress proxy not running — sandbox gets direct egress;" \
            "run 'sandbox.sh proxy start', then re-run 'new' to switch." >&2
    fi
    [ "$use" -eq 1 ] || return 0
    ensure_net
    PROXY_URL="http://proxy:${PROXY_PORT}"
    PROXY_FLAGS=(
        --network "${PROXY_NET}" --network podman
        -e "http_proxy=${PROXY_URL}" -e "https_proxy=${PROXY_URL}"
        -e "HTTP_PROXY=${PROXY_URL}" -e "HTTPS_PROXY=${PROXY_URL}"
        -e "no_proxy=${PROXY_NO_PROXY}"
    )
}

# =============================================================================
# PROXY — the shared squid egress subsystem (self-contained: own image, own
# network, own config file; everything below only serves 'sandbox.sh proxy …')
# =============================================================================

proxy() {
    local action="${1:-start}"
    case "$action" in
        build)
            shift
            podman build -t "$PROXY_IMAGE" "${APPLIANCE_DIR}/egress" "$@" ;;
        start)
            podman image exists "$PROXY_IMAGE" >/dev/null 2>&1 \
                || die "image ${PROXY_IMAGE} missing: ${APPLIANCE_DIR}/sandbox.sh proxy build"
            # Fail fast if the squid ACL and PROXY_SUBNET have drifted apart:
            # a container on the network would simply get "access denied".
            grep -q "src ${PROXY_SUBNET}" "$SQUID_CONF" \
                || die "PROXY_SUBNET (${PROXY_SUBNET}) does not match the src acl in ${SQUID_CONF}"
            require_compose
            podman rm -f "$(unit proxy)" >/dev/null 2>&1 || true   # stale namesake
            ensure_net
            compose up -d proxy >/dev/null
            sleep 2            # let aardvark-dns settle
            proxy_dns_check || true
            echo "proxy up on ${PROXY_NET} (config: ${SQUID_CONF}, live bind — edit + 'proxy restart')" ;;
        stop)    podman stop "$(unit proxy)" ;;
        restart) "${APPLIANCE_DIR}/sandbox.sh" proxy stop >/dev/null 2>&1 || true; "${APPLIANCE_DIR}/sandbox.sh" proxy start ;;
        rm)      podman rm -f "$(unit proxy)" >/dev/null ;;
        logs)    podman logs -f --tail 40 "$(unit proxy)" ;;
        *)       die "unknown proxy action: ${action} (build|start|stop|restart|logs|rm)" ;;
    esac
}

# =============================================================================
# SANDBOX LIFECYCLE
# =============================================================================

# parse_opts: flags may appear anywhere; plain words land in POS; everything
# after a bare -- lands in CMD (the command for 'task'). --mount collects raw
# HOST:DEST[:ro] specs (callers add -v themselves). --proxy/--no-proxy set
# PROXY_MODE for resolve_proxy.
parse_opts() {
    RO="" MOUNT_ARGS=() PROXY_MODE="" DIR="" POS=() CMD=() ENV_ARGS=() SECRET_ARGS=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --)        shift; CMD=("$@"); break ;;
            --agent)   shift ;;   # legacy no-op: provider configs are mounted in every sandbox
            --ro)      RO=":ro"; shift ;;
            --proxy)   PROXY_MODE=1; shift ;;
            --no-proxy) PROXY_MODE=0; shift ;;
            --dir|--mount|--env|--secret)
                [ $# -ge 2 ] || die "$1 needs a value"
                case "$1" in
                    --dir)    DIR="$2" ;;
                    --mount)  MOUNT_ARGS+=("$2") ;;
                    --env)    ENV_ARGS+=("$2") ;;
                    --secret) SECRET_ARGS+=("$2") ;;
                esac
                shift 2 ;;
            --dir=*|--mount=*|--env=*|--secret=*)
                case "$1" in
                    --dir=*)    DIR="${1#--dir=}" ;;
                    --mount=*)  MOUNT_ARGS+=("${1#--mount=}") ;;
                    --env=*)    ENV_ARGS+=("${1#--env=}") ;;
                    --secret=*) SECRET_ARGS+=("${1#--secret=}") ;;
                esac
                shift ;;
            -*)        die "unknown option: $1" ;;
            *)         POS+=("$1"); shift ;;
        esac
    done
}

# resolve_env_spec: KEY or KEY=VALUE -> "KEY=VALUE\n" on stdout. A bare KEY is
# read from the host environment, so the value never lands in the command line.
resolve_env_spec() {
    local spec="$1" k="${1%%=*}"
    if [ "$spec" = "$k" ]; then
        [ -n "${!k+set}" ] || die "${k}: not set in the host environment (use KEY=VALUE, or export it first)"
        printf '%s=%s\n' "$k" "${!k}"
    else
        printf '%s\n' "$spec"
    fi
}

# yaml_dq: escape a value for "double-quoted" YAML scalars.
yaml_dq() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
    printf '%s' "$s"
}

# prepare_new: validate a 'new'/'render' invocation. Sets SANDBOX_NAME,
# SANDBOX_U (service/container key; compose names the volume sandbox_<it>),
# SANDBOX_WORK and PROXY_URL (empty when egress is direct).
prepare_new() {
    local name="${1:?usage: sandbox.sh new|render <name> [--dir DIR] [--ro] [--mount HOST:DEST[:ro]]...}"
    shift
    parse_opts "$@"
    [ ${#POS[@]} -eq 0 ] || die "unexpected argument: ${POS[0]} ('new' takes only <name>)"
    [ ${#CMD[@]} -eq 0 ] || die "'new' takes no command"
    name="$(sanitize "$name")"
    [ -n "$name" ] || die "could not derive a name"
    [ -z "$DIR" ] || [ -d "$DIR" ] || die "no such directory: $DIR"
    [ -f "$MODELS_JSON" ]   || die "models.json not found at ${MODELS_JSON} — run: sandbox.sh init"
    [ -f "$OPENCODE_JSON" ] || die "opencode.json not found at ${OPENCODE_JSON} — run: sandbox.sh init"
    require_compose
    require_image

    SANDBOX_NAME="$name"
    SANDBOX_U="workload-${name}"
    SANDBOX_WORK="${DIR:-${DATA_DIR}/${name}/work}"
    mkdir -p "$SANDBOX_WORK"
    resolve_proxy
}

# sandbox_service_yaml: the compose service block 'new' inserts — the single
# definition of what a sandbox is. Mirrors the old podman-run spec:
# x-hardening anchor (caps, pids, tmpfs), provider config binds, proxy env and
# network when the proxy is up, the workspace bind and the home volume.
sandbox_service_yaml() {
    local proxyenv="" spec k v
    if [ -n "$PROXY_URL" ]; then
        proxyenv="      http_proxy: \"${PROXY_URL}\"
      https_proxy: \"${PROXY_URL}\"
      HTTP_PROXY: \"${PROXY_URL}\"
      HTTPS_PROXY: \"${PROXY_URL}\"
      no_proxy: \"${PROXY_NO_PROXY}\""
    fi
    # --env: plain entries here. --secret: only referenced via env_file below
    # (new() writes the file; 'render' must never print secrets).
    local envlines=""
    for spec in "${ENV_ARGS[@]:-}"; do
        [ -n "$spec" ] || continue
        k="${spec%%=*}"
        if [ "$spec" = "$k" ]; then v="${!k-}"; else v="${spec#*=}"; fi
        envlines+="      ${k}: \"$(yaml_dq "$v")\""$'\n'
    done
    # The secret file itself is written by new() (render must write nothing);
    # it only references the path here.
    local secret_file="${SANDBOX_CFG_DIR}/${SANDBOX_NAME}.env" envfile_line=""
    if [ "${#SECRET_ARGS[@]}" -gt 0 ]; then
        envfile_line="    env_file:"$'\n'"      - ${secret_file}"
    fi
    cat <<EOF
  # BEGIN sandbox:${SANDBOX_U} (generated by 'sandbox.sh new'; do not edit)
  ${SANDBOX_U}:
    <<: *hardening
    image: ${IMAGE}
    container_name: ${SANDBOX_U}
    hostname: ${SANDBOX_U}
    restart: unless-stopped
    working_dir: /workspace
    command: ["sleep", "infinity"]
    networks: [sandbox-net]
${envfile_line}
    environment:
      TZ: "${TZ_NAME}"
      LOCAL_LLM_KEY: "${LOCAL_LLM_KEY:-dummy}"
${envlines}${proxyenv}
    volumes:
      - ${SANDBOX_WORK}:/workspace${RO}
      - workload-${SANDBOX_NAME}:/root
      - ${MODELS_JSON}:/root/.prime/agent/models.json:ro
      - ${MODELS_JSON}:/root/.pi/agent/models.json:ro
      - ${OPENCODE_JSON}:/root/.config/opencode/opencode.json:ro
EOF
    for spec in "${MOUNT_ARGS[@]:-}"; do
        [ -n "$spec" ] && echo "      - ${spec}"
    done
    echo "  # END sandbox:${SANDBOX_U}"
}

# sandbox_volume_yaml: the home-volume declaration. Compose names it
# sandbox_workload-<name> (project + key); no name: pin needed.
sandbox_volume_yaml() {
    cat <<EOF
  # BEGIN volume:${SANDBOX_U}
  workload-${SANDBOX_NAME}:
    # name: omitted — compose namespaces it as sandbox_workload-${SANDBOX_NAME}
  # END volume:${SANDBOX_U}
EOF
}

new() {
    prepare_new "$@"
    local svcfile volfile
    svcfile="$(mktemp)"; volfile="$(mktemp)"
    sandbox_service_yaml > "$svcfile"
    sandbox_volume_yaml > "$volfile"
    compose_upsert add "$SANDBOX_U" "$svcfile" "$volfile" \
        || { rm -f "$svcfile" "$volfile"; die "compose file markers missing at ${COMPOSE_FILE} — re-run: sandbox.sh init --force"; }
    rm -f "$svcfile" "$volfile"
    # Secret env file (600), written once the registry accepts the block.
    if [ "${#SECRET_ARGS[@]}" -gt 0 ]; then
        local secret_file="${SANDBOX_CFG_DIR}/${SANDBOX_NAME}.env" spec
        mkdir -p "$SANDBOX_CFG_DIR"
        : > "$secret_file"; chmod 600 "$secret_file"
        for spec in "${SECRET_ARGS[@]}"; do
            resolve_env_spec "$spec" >> "$secret_file"
        done
    fi

    # A leftover container from an earlier run must go before compose up.
    podman rm -f "$SANDBOX_U" >/dev/null 2>&1 || true
    compose up -d "$SANDBOX_U" >/dev/null

    echo "sandbox ${SANDBOX_U}"
    echo "  workspace : ${SANDBOX_WORK} -> /workspace${RO}"
    echo "  home      : volume workload-${SANDBOX_NAME} -> /root (survives rebuild/reboot/remove)"
    if [ -n "$PROXY_URL" ]; then
        echo "  egress    : ${PROXY_URL} (shared squid)"
    fi
    echo "  enter     : ${APPLIANCE_DIR}/sandbox.sh shell ${SANDBOX_NAME}"
}

# render: print the compose blocks 'new' would insert, write nothing. The
# declarative view of a sandbox: what it IS, as YAML.
render() {
    prepare_new "$@"
    sandbox_service_yaml
    echo
    sandbox_volume_yaml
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
        "${AGENT_CLIS[@]}"
}

task() {
    local dir="${1:?usage: sandbox.sh task <dir> [--ro] [--mount ...] -- <cmd...>}"
    shift
    [ -d "$dir" ] || die "no such directory: $dir"
    parse_opts "$@"
    [ ${#POS[@]} -eq 0 ] || die "unexpected argument: ${POS[0]} (dir is the only positional)"
    [ ${#CMD[@]} -gt 0 ] || die "task needs a command, e.g. sandbox.sh task . -- make lint"
    require_image
    resolve_proxy
    local envflags=() mountflags=() spec
    for spec in "${ENV_ARGS[@]:-}" "${SECRET_ARGS[@]:-}"; do
        [ -n "$spec" ] || continue
        envflags+=(-e "$(resolve_env_spec "$spec")")
    done
    for spec in "${MOUNT_ARGS[@]:-}"; do
        [ -n "$spec" ] || continue
        mountflags+=(-v "$spec")
    done
    podman run --rm -i \
        --workdir /workspace \
        "${PODMAN_HARDENING_FLAGS[@]}" \
        -e TZ="$TZ_NAME" \
        "${envflags[@]}" \
        -v "${dir}:/workspace${RO}" \
        "${mountflags[@]}" "${PROXY_FLAGS[@]}" \
        "$IMAGE" "${CMD[@]}"
}

remove() {
    local name="${1:?usage: sandbox.sh remove <name> [--purge]}"
    local purge="${2:-}"
    podman rm -f "$(unit "$name")" >/dev/null 2>&1 || true
    # Strip the service from the registry so compose and disk agree.
    if [ -f "$COMPOSE_FILE" ]; then
        local svcfile volfile
        svcfile="$(mktemp)"; volfile="$(mktemp)"
        compose_upsert del "$(unit "$name")" "$svcfile" "$volfile" 2>/dev/null || true
        rm -f "$svcfile" "$volfile"
    fi
    # The secret env file belongs to the sandbox; it goes with it on remove
    # (secrets should not linger after the sandbox is gone).
    rm -f "${SANDBOX_CFG_DIR}/$(sanitize "$name").env" 2>/dev/null || true
    if [ "$purge" = "--purge" ]; then
        rm -rf "${DATA_DIR:?}/$(sanitize "$name")"
        podman volume rm "workload-${name}" >/dev/null 2>&1 || true
        echo "purged $(unit "$name"): container, home volume and default work dir"
    else
        echo "removed $(unit "$name") (home volume and work dir kept; --purge to drop them)"
    fi
}

list() {
    podman ps -a --filter "name=^workload-" --filter "name=^proxy$" --filter "name=^${LEGACY_PREFIX}-" \
        --format '{{.Names}}\t{{.Status}}\t{{.Image}}' || true
}

# legacy: sandbox.sh <workspace-dir> [slug]
legacy() {
    local ws="$1" slug="${2:-}"
    [ -z "$slug" ] && slug="$(sanitize "$(basename "$(realpath "$ws")")")"
    new "$slug" --dir "$ws"
}

# egress: smoke-test that a sandbox can reach the internet through the proxy,
# and show what's reachable (ports/destinations the proxy allows).
egress() {
    local name="${1:?usage: sandbox.sh egress <name>}"
    local u="$(unit "$name")"
    echo "testing egress for ${u}..."
    # Use github.com (on the default allowlist) to test proxied egress
    if podman exec "$u" curl -sI -m 10 https://github.com >/dev/null 2>&1; then
        echo "  ✓ proxied egress works"
    else
        echo "  ✗ proxied egress failed (check if github.com is on the allowlist)"
        return 1
    fi
    if podman exec "$u" env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
        curl -sI -m 5 --noproxy "*" https://github.com >/dev/null 2>&1; then
        echo "  ✗ direct egress should be blocked (internal network), but succeeded"
        return 1
    else
        echo "  ✓ direct egress blocked (internal network enforced)"
    fi

    # Show what the proxy allows (from squid.conf ACLs)
    echo
    echo "proxy allows:"
    if [ -f "$SQUID_CONF" ]; then
        grep -E '^acl (Safe_ports|SSL_ports|sandboxes|allowed_domains)' "$SQUID_CONF" | sed 's/^/  /'
        echo "  (see .sandbox/squid.conf for full ACLs)"
    else
        echo "  (squid.conf not found)"
    fi

    echo
    echo "egress OK"
}

# =============================================================================
# CLI ROUTER
# =============================================================================

case "${1:-list}" in
    init)   shift; init "$@" ;;
    build)  shift; exec podman build -t "$IMAGE" "${APPLIANCE_DIR}/workload" "$@" ;;
    new)    shift; new "$@" ;;
    render) shift; render "$@" ;;
    code|agent|exec) shift; code "$@" ;;
    agents) agents ;;
    egress) shift; egress "$@" ;;
    task)   shift; task "$@" ;;
    shell)  shift; podman exec -it "$(unit "${1:?name}")" bash ;;
    run)    shift; podman exec "$(unit "${1:?name}")" "${@:2}" ;;
    list)   list ;;
    logs)   shift; podman logs -f --tail 40 "$(unit "${1:?name}")" ;;
    start)  shift; podman start "$(unit "${1:?name}")" ;;
    stop)   shift; podman stop "$(unit "${1:?name}")" ;;
    proxy)  shift; proxy "$@" ;;
    remove) shift; remove "$@" ;;
    -h|help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ;;
    *)      [ -d "${1:-}" ] && exec "${BASH_SOURCE[0]}" new "${2:-$(sanitize "$(basename "$(realpath "$1")")")}" --dir "$1" \
                   || die "unknown command: $1 (see 'sandbox.sh help')" ;;
esac
