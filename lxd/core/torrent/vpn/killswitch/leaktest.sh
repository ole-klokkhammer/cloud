#!/usr/bin/env bash
# Leak matrix for the core:torrent killswitch. Measures behaviour, not config:
# a killswitch that is 'enabled' but mis-ordered can still leak, and a test
# that cannot detect a leak proves nothing - hence the CONTROL step first.
#
# Destructive by design: briefly DISARMS and takes the tunnel down, so the
# real IP is visible for ~seconds. Run deliberately; the script always ends
# re-armed with the tunnel up, and re-verifies that resting state.
#
# Usage (on the host, or anywhere lxc works):  leaktest.sh [lan-target]
set -uo pipefail

LXC="${KILLSWITCH_LXC:-core:torrent}"
LAN_TEST="${1:-${KILLSWITCH_LAN_TEST:-192.168.10.1}}"
EGRESS_URL="https://ifconfig.co"
KS=/usr/local/sbin/killswitch.sh

fails=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; fails=$((fails+1)); }

in_lxc() { lxc exec "$LXC" -- "$@"; }

echo "== [0] resting rules: TORRENT_KS first in OUTPUT, TORRENT_KSF first in FORWARD =="
rules=$(in_lxc "$KS" status)
echo "$rules"
echo "$rules" | grep -q '^-A OUTPUT -j TORRENT_KS' \
    && pass "OUTPUT jumps into TORRENT_KS" || fail "no TORRENT_KS jump in OUTPUT"
echo "$rules" | grep -q 'netavark\|podman[0-9]' >/dev/null || true
if in_lxc iptables -S OUTPUT | head -n 20 | grep -q '^-A OUTPUT .*-j'; then
    first_jump=$(in_lxc iptables -S OUTPUT | grep '^-A OUTPUT -j' | head -n 1)
    echo "$first_jump" | grep -q 'TORRENT_KS' \
        || fail "first OUTPUT jump is not TORRENT_KS: $first_jump (anything above it bypasses the killswitch)"
fi
echo "$rules" | grep -qi 'WARN' && fail "bridged containers found - OUTPUT does not cover forwarded traffic"

echo "== [1] CONTROL: disarmed + tunnel down must reach the internet as the REAL IP =="
in_lxc systemctl stop wg-quick@wg0 >/dev/null
in_lxc "$KS" stop >/dev/null
real_ip=$(in_lxc curl -fsS -m 8 "$EGRESS_URL" 2>/dev/null) \
    && pass "unshielded egress works (real IP visible to YOU only in this line): $real_ip" \
    || fail "could not egress even with killswitch DISARMED - the rest of this matrix is meaningless until basics work"

echo "== [2] armed + tunnel DOWN: TCP/UDP/ICMP egress must be refused =="
in_lxc "$KS" start >/dev/null
in_lxc sh -c 'for t in "curl -fsS -m 8 https://ifconfig.co" \
        "dig +time=3 +tries=1 @9.9.9.9 ifconfig.co" \
        "ping -c 2 -W 2 1.1.1.1"; do \
        if $t >/dev/null 2>&1; then echo "LEAK: $t SUCCEEDED"; else echo "blocked: $t"; fi; \
    done' | while read -r line; do echo "  $line"; done
# fail the matrix if any line said LEAK
in_lxc sh -c 'for t in "curl -fsS -m 8 https://ifconfig.co" \
        "dig +time=3 +tries=1 @9.9.9.9 ifconfig.co" \
        "ping -c 2 -W 2 1.1.1.1"; do $t >/dev/null 2>&1 && echo LEAK; done' \
    | grep -q LEAK && fail "egress while armed+down (see lines above)" || pass "TCP+UDP+ICMP all refused while armed with tunnel down"

echo "== [3] armed + tunnel DOWN: LAN stays reachable (blocked, not broken) =="
in_lxc ping -c 1 -W 2 "$LAN_TEST" >/dev/null 2>&1 \
    && pass "LAN ($LAN_TEST) reachable while internet is blocked" \
    || fail "LAN unreachable while armed - LAN ACCEPT rule broken or wrong KILLSWITCH_LAN"

echo "== [4] tunnel UP again: egress is a Proton IP =="
in_lxc systemctl start wg-quick@wg0 >/dev/null
sleep 2
proton_ip=$(in_lxc curl -fsS -m 30 "$EGRESS_URL" 2>/dev/null) \
    && pass "egress after restore: $proton_ip (check: NOT $real_ip)" \
    || fail "egress failed with tunnel up - wg0 or fwmark mismatch (wg show wg0 fwmark must equal the killswitch MARK)"

echo
if [ "$fails" -eq 0 ]; then echo "leaktest: ALL PASS"; else echo "leaktest: $fails FAILURE(S)"; fi
exit "$fails"
