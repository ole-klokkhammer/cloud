#!/usr/bin/env bash
# Keep a Proton VPN WireGuard port-forward leased and push each new port into
# qBittorrent. Run by proton-port-forward.service inside the torrent LXC
# (`make deploy-port-forward`); do not run it by hand unless you export the
# QBT_* variables yourself.
#
# How the lease works (https://support.protonvpn.com/hc/en-us/articles/
# 4406079025684-Port-forwarding-with-Proton VPN-on-Linux):
#   - One natpmpc call per cycle to the WireGuard gateway requests
#     public=private=0, which means "give me any free port". The gateway
#     replies "map <public> to <private> tcp lifetime <N> second(s)" with a
#     lifetime of 76s - 45s longer than a minute, so renewing every ~45s is
#     race-free. 0/0 always requests a fresh lease, which is what Proton
#     recommends; when the port changes the gateway keeps the old mapping
#     alive for 76s on its own, so nothing here has to cancel it.
#   - The gateway is the tunnel's own address (10.8.0.1), LOCAL inside the
#     tunnel, so natpmpc passes the killswitch without any extra rules.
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
  # The Proton gateway to lease from: the tunnel's own IPv4 address.
  ip -4 -o addr show dev "$WG_IF" 2>/dev/null \
    | awk '{split($4,a,"/"); print a[1]; exit}'
}

# One natpmpc request; sets PUB/PRIV/LIFETIME, fails if the reply is missing
# or nonsense. Older natpmpc builds printed "expires in" instead of "lifetime"
# (and pre-20230423 misread the reply entirely - `make check` guards version).
request_lease() {
  local out
  out=$(natpmpc -g "$(wg_gateway)" 0 0 0 tcp 2>&1) || return 1
  echo "$out" | grep -q 'map [0-9]* to [0-9]* tcp' || return 1
  PUB=$(echo "$out" | awk '/ map / {print $2}')
  PRIV=$(echo "$out" | awk '/ map / {print $4}')
  LIFETIME=$(echo "$out" | grep -oE '(lifetime|expires? in)[^0-9]*[0-9]+' | grep -oE '[0-9]+' | head -1)
  [ -n "$PUB" ] && [ -n "$PRIV" ] && [ -n "$LIFETIME" ] && [ "$PRIV" -gt 0 ]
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
  # net.interface forces qBittorrent to bind wg0 only, so traffic can never
  # announce on eth0; queueing_system_enabled=true is qBittorrent's own
  # workaround for listen_port not sticking unless the queueing system is on.
  qbt_api POST /api/v2/app/setPreferences --data \
    'json={"net.interface":"'"$WG_IF"'","queueing_system_enabled":"true","listen_port":"'"$1"'"}'
}

command -v natpmpc >/dev/null || die "natpmpc missing (>= 20230423): apt install natpmpc"
command -v curl    >/dev/null || die "curl missing: apt install curl"
[ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR"

log "starting: qBittorrent at $QBT_URL, interface $WG_IF"
qbt_login

while :; do
  # No tunnel, no gateway, no lease - wait for wg-quick instead of burning retries.
  while ! wg_gateway | grep -q .; do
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
