#!/usr/bin/env bash
# Keep a Proton VPN WireGuard port-forward leased and push each new port into
# qBittorrent. Run by proton-port-forward.service inside the torrent LXC
# (`make deploy-port-forward`); do not run it by hand unless you export the
# QBT_* variables yourself.
#
# How the lease works (https://support.protonvpn.com/hc/en-us/articles/
# 4406079025684-Port-forwarding-with-Proton VPN-on-Linux):
#   - One cycle = two natpmpc calls to the Proton gateway: first a UDP
#     mapping request, which makes Proton pick a free port ("Mapped public
#     port N ..."); then a TCP mapping for that same port, whose reply must
#     echo the same port back. Lifetime 60s, so renewing every ~45s is
#     race-free; when the port changes Proton keeps the old mapping alive
#     for a minute on its own, so nothing here has to cancel it.
#     The argument order matters: the mapping args come straight after -a
#     and -g goes LAST; other orders make natpmpc misparse ("Unknown
#     option"), and an unreachable gateway just hangs until timeout.
#   - The gateway is the tunnel's DNS server address from wg0.conf (10.2.0.1
#     on today's Proton infra - it used to be 10.8.0.1; do not hardcode,
#     newer datacenters live in other ranges). It is "LOCAL" only in the
#     sense that the tunnel carries it, so natpmpc passes the killswitch
#     without any extra rules.
#   - If a request fails this loop keeps retrying instead of exiting; the
#     unit restarts it anyway, but staying alive means one failed poll never
#     costs you the mapping.
#
# Credentials come from the unit's EnvironmentFile
# (/ssd/appdata/torrent/wireguard/wireguard.env, from wireguard.env.example).
# Proton says WebUI credentials must not be passed on a command line; they do
# not have to be valid, but credentials make a login more reliable.
set -euo pipefail

QBT_URL="${QBT_URL:-http://127.0.0.1:8080}"
QBT_USER="${QBT_USER:-}"
QBT_PASS="${QBT_PASS:-}"
WG_IF="${WG_IF:-wg0}"
RENEW_INTERVAL="${RENEW_INTERVAL:-45}"
STATE_DIR="${STATE_DIR:-/run/proton-port-forward}"

CIDJAR="$(mktemp)"
SID=""
PRIV=0

log() { echo "[portfwd] $*"; }
die() { log "FATAL: $*"; exit 1; }

wg_gateway() {
  # Proton answers NAT-PMP on the tunnel's DNS server address; take it from
  # the deployed config instead of hardcoding the (now outdated) 10.8.0.1.
  local dns
  dns=$(awk -F' = ' '/^DNS *=/ {print $2; exit}' "/etc/wireguard/$WG_IF.conf" 2>/dev/null)
  echo "${dns:-${GATEWAY:-10.2.0.1}}"
}

# One "Mapped public port N protocol X ... lifetime M" line -> "N M", or fail.
parse_lease() {
  awk '/Mapped public port/ {print $4, $NF; found=1} END {exit !found}' <<<"$1"
}

# UDP first (Proton picks the port), then TCP on the same port; the TCP reply
# must confirm it. Pre-20230423 natpmpc misreads the reply - `check` guards.
request_lease() {
  local gw udp tcp nums
  gw="$(wg_gateway)"
  udp=$(timeout 15 natpmpc -a 1 0 udp 60 -g "$gw" 2>&1) || return 1
  nums="$(parse_lease "$udp")" || return 1
  PUB=${nums% *}
  tcp=$(timeout 15 natpmpc -a "$PUB" 0 tcp 60 -g "$gw" 2>&1) || return 1
  nums="$(parse_lease "$tcp")" || return 1
  [ "${nums% *}" = "$PUB" ] || return 1   # TCP must echo the same port
  PUB="${nums% *}"; PRIV="$PUB"; LIFETIME="${nums#* }"
  [ "$PUB" -gt 0 ] && [ "$LIFETIME" -gt 0 ]
}

qbt_login() {
  local creds
  creds=$(printf 'username=%s&password=%s' "$QBT_USER" "$QBT_PASS")
  SID=$(curl -fsS --cookie-jar "$CIDJAR" --data "$creds" \
        "$QBT_URL/api/v2/auth/login" 2>/dev/null || true)
  if [ "$SID" != "Ok." ]; then
    # WebUI CSRF may be disabled; proceed and let a 403 bring us back here.
    SID=""
    log "qBittorrent login not confirmed (CSRF disabled?) - continuing"
  fi
}

qbt_api() {
  # $1=method $2=path [extra curl args...] - one retry after re-login on 403.
  local method="$1" path="$2"; shift 2
  local args=(-fsS -X "$method" --cookie "$CIDJAR" "$QBT_URL$path")
  [ -n "$SID" ] && args+=(--header "Referer: $QBT_URL" --header "X-CFTOKEN: $SID")
  if ! curl "${args[@]}" "$@" >/dev/null 2>&1; then
    qbt_login
    curl "${args[@]}" "$@" >/dev/null 2>&1 || return 1
  fi
}

qbt_set_port() {
  # current_network_interface forces qBittorrent to bind wg0 only, so peers
  # can never announce via eth0; qBittorrent also refuses to apply
  # listen_port unless the queueing system is enabled.
  qbt_api POST /api/v2/app/setPreferences --data \
    'json={"current_network_interface":"'"$WG_IF"'","queueing_system_enabled":"true","listen_port":"'"$1"'"}'
}

command -v natpmpc >/dev/null || die "natpmpc missing (>= 20230423): apt install natpmpc"
command -v curl    >/dev/null || die "curl missing: apt install curl"
[ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR"

log "starting: qBittorrent at $QBT_URL, interface $WG_IF"
qbt_login

while :; do
  # No tunnel, no gateway, no lease - wait for wg-quick instead of burning retries.
  while ! wg show "$WG_IF" >/dev/null 2>&1; do
    log "$WG_IF is down - waiting for the tunnel"
    sleep 5
  done

  if ! request_lease; then
    log "lease request failed (gateway unreachable?); retrying in 15s"
    sleep 15
    continue
  fi

  if [ ! -f "$STATE_DIR/port" ] || [ "$(cat "$STATE_DIR/port")" != "$PRIV" ]; then
    log "port is $PRIV (lifetime ${LIFETIME}s) - updating qBittorrent"
    if qbt_set_port "$PRIV"; then
      echo "$PRIV" > "$STATE_DIR/port"
      log "qBittorrent listening on $PRIV"
    else
      log "WARNING: could not reach qBittorrent WebUI at $QBT_URL"
    fi
  else
    log "lease renewed: $PRIV (lifetime ${LIFETIME}s)"
  fi

  sleep "$RENEW_INTERVAL"
done
