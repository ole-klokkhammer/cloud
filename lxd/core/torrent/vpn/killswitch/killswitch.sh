#!/usr/bin/env bash
# Persistent torrent killswitch for the core:torrent LXC.
#
# Installs default-deny OUTPUT rules that are ALWAYS armed, independent of
# wg-quick's lifecycle: internet egress is rejected unless it leaves via
# wg0 or carries the WireGuard fwmark. The tunnel coming up only restores
# egress; it no longer defines it. This removes the leak windows that the
# old PostUp/PreDown rules had during restarts and failed starts.
#
# Rules live in a dedicated chain reached via a single jump rule, so
# re-arming is an atomic flush + rebuild:
#   TORRENT_KS  <- OUTPUT       (host-netns traffic, incl. all host-network pods)
#   TORRENT_KSF <- FORWARD      (only when podman bridges exist; see below)
#
# IPv6: no v6 chain. IPv6 is disabled in this LXC by the profile
# (lxc.sysctl.net.ipv6.conf.all.disable_ipv6), and 'start' asserts that
# instead of mirroring the rules - every rule here is v4-only, so a v6 that
# crept back would reach the internet via eth0 with nothing to stop it.
# Asserting turns that into a failed unit rather than a silent leak.
#
# SCOPE: OUTPUT is the whole story for host-network traffic, which is what the
# stack uses today. Bridged containers are NOT covered by OUTPUT - their
# packets are forwarded (FORWARD + POSTROUTING), so a container on a podman
# bridge reaches the internet via eth0 (real IP) the moment wg0 drops. The
# TORRENT_KSF chain below closes that, and unlike the OUTPUT chain it is
# conditional: with no podman bridge present there is no forwarded traffic, so
# nothing is installed. A FORWARD policy of your own, or netavark's own jumps,
# can pre-empt it - 'status' checks the ordering and says so.
#
# The twin is a deny; making the tunnel REACHABLE from a forwarded source is
# the other half (MASQUERADE out wg0, ip_forward in the profile, MSS clamp).
# Without those the containers are offline rather than tunneled.
#
# Usage: killswitch.sh {start|stop|status}
set -euo pipefail

LAN="${KILLSWITCH_LAN:-192.168.10.0/24}"
WG_IF="${KILLSWITCH_WG_IF:-wg0}"
MARK="${KILLSWITCH_MARK:-0xca6c}"
CHAIN=TORRENT_KS
# Bridge/podman half. Only installed while a podman bridge interface exists,
# so a host-network-only box grows no FORWARD policy at all.
F_CHAIN=TORRENT_KSF
BRIDGE_NET="${KILLSWITCH_BRIDGE_NET:-10.89.0.0/16}"
PODMAN_IFGLOB='podman+'

assert_ipv6_off() {
    # The rules below are IPv4-only, so a live IPv6 is a real-IP leak that
    # nothing here would catch. The profile disables it; if that ever stops
    # being true, fail the unit instead of arming half a killswitch.
    [ "$(sysctl -qn net.ipv6.conf.all.disable_ipv6 2>/dev/null)" = "1" ] \
        || { echo "[killswitch] IPv6 is enabled - set lxc.sysctl.net.ipv6.conf.all.disable_ipv6=1 in the torrent profile" >&2; exit 1; }
}

arm_output() {
    # Mirror of wg-quick's OUTPUT rule, but with the interface and fwmark
    # resolved from our own config instead of %i (systemd's unit-instance
    # specifier, which wg-quick expands but a plain bash script cannot).
    local mark
    # 'wg show <if> fwmark' exits 0 with EMPTY output when the iface is absent
    # (boot: we arm before wg-quick) or when wg0.conf sets no FwMark. An empty
    # value here would build a malformed '--mark' rule, so fall back to the
    # configured value instead of trusting the exit code alone.
    mark=$(wg show "$WG_IF" fwmark 2>/dev/null || true)
    mark="${mark//[[:space:]]/}"
    mark="${mark:-$MARK}"
    # Chain missing -> create it. Chain present -> empty it and detach the
    # jump so it can be re-inserted at position 1. Keeps 'start' idempotent,
    # so re-arming never duplicates a rule or needs an exact-text -D.
    iptables -N "$CHAIN" 2>/dev/null || { iptables -F "$CHAIN"; iptables -D OUTPUT -j "$CHAIN"; }
    # LAN stays reachable (management, NAS, on-LAN reverse proxies). Match on
    # destination only: the LAN is never routed via wg0, so an extra -o eth0
    # rule would only be one more thing to keep in sync after a renumber.
    iptables -A "$CHAIN" -d "$LAN" -j ACCEPT
    iptables -A "$CHAIN" ! -o "$WG_IF" -m mark ! --mark "$mark" -m addrtype ! --dst-type LOCAL -j REJECT
    # Must be the first jump in OUTPUT: a rule accepted above it bypasses the reject.
    iptables -I OUTPUT 1 -j "$CHAIN"
}

disarm_output() {
    iptables -D OUTPUT -j "$CHAIN" 2>/dev/null || true
    iptables -F "$CHAIN" 2>/dev/null || true
    iptables -X "$CHAIN" 2>/dev/null || true
}

podman_bridges() { # succeeds when any podman bridge interface exists
    ip -o link show 2>/dev/null | grep -q ': podman'
}

arm_forward() {
    # Nothing is forwarded on a host-network-only box, so grow no FORWARD
    # policy at all rather than a deny that can only misfire later.
    if ! podman_bridges; then disarm_forward; return 0; fi
    # Inserted ABOVE netavark's own jumps on purpose: its per-network chain
    # carries a blanket '-i podmanN ! -o podmanN -j ACCEPT' that would swallow
    # every new container connection before an appended chain ever saw it.
    # Being first also means netavark's accepts do not run for us, so the
    # replies and LAN flows it used to accept have to be accepted here.
    iptables -N "$F_CHAIN" 2>/dev/null || { iptables -F "$F_CHAIN"; iptables -D FORWARD -j "$F_CHAIN"; }
    iptables -A "$F_CHAIN" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    iptables -A "$F_CHAIN" -o "$PODMAN_IFGLOB" -j ACCEPT          # still inside the bridge
    iptables -A "$F_CHAIN" -d "$LAN" -j ACCEPT                    # NAS and LAN peers
    iptables -A "$F_CHAIN" ! -o "$WG_IF" -j REJECT --reject-with icmp-port-unreachable
    # '-o wg0' falls off the end back into FORWARD, where podman and the
    # policy rules route it to the tunnel.
    iptables -I FORWARD 1 -j "$F_CHAIN"
    # podman's MASQUERADE only covers the bridges; Proton will not route 10.89.x.
    iptables -t nat -C POSTROUTING -s "$BRIDGE_NET" -o "$WG_IF" -j MASQUERADE 2>/dev/null \
        || iptables -t nat -A POSTROUTING -s "$BRIDGE_NET" -o "$WG_IF" -j MASQUERADE
    # Tunnel MTU is 1420; without this large bodies blackhole instead of failing.
    iptables -C FORWARD -p tcp --tcp-flags SYN,RST SYN -o "$WG_IF" -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null \
        || iptables -A FORWARD -p tcp --tcp-flags SYN,RST SYN -o "$WG_IF" -j TCPMSS --clamp-mss-to-pmtu
}

disarm_forward() {
    iptables -D FORWARD -j "$F_CHAIN" 2>/dev/null || true
    iptables -F "$F_CHAIN" 2>/dev/null || true
    iptables -X "$F_CHAIN" 2>/dev/null || true
    iptables -t nat -D POSTROUTING -s "$BRIDGE_NET" -o "$WG_IF" -j MASQUERADE 2>/dev/null || true
    iptables -D FORWARD -p tcp --tcp-flags SYN,RST SYN -o "$WG_IF" -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true
}


check_forward_ordering() {
    # netavark inserts its jumps at the top of FORWARD too, and a podman
    # restart or 'podman network create' can land one above ours. That makes
    # the block inert without changing anything else 'status' would show.
    # Nothing to pre-empt when the twin was never installed (no bridge), so
    # stay quiet rather than training anyone to ignore this warning.
    iptables -S "$F_CHAIN" >/dev/null 2>&1 || return 0
    local first
    # Our own TCPMSS rule is not a policy chain, so ignore it when looking for
    # something that could pre-empt the reject.
    first=$(iptables -S FORWARD | grep -v -- 'TCPMSS' | grep -m1 -- '-j ' || true)
    if [ -n "$first" ] && ! printf '%s' "$first" | grep -q -- "-j $F_CHAIN"; then
        echo "[killswitch] WARN: '$first' precedes '-j $F_CHAIN' - the block is inert, run 'make block'" >&2
    fi
}

check_container_networks() {
    # OUTPUT cannot cover a container on a bridge - only TORRENT_KSF can, and
    # that exists only while the bridge exists. Name the workloads whose
    # coverage depends on which chain is installed, rather than leaving it as
    # an exercise for whoever wonders why the counters never moved.
    local bridged
    # 'podman inspect', not 'podman ps --format {{.NetworkMode}}' - that field
    # does not exist on ps and yields an empty string, which then looks like a
    # bridge to any filter. NF>=2 also keeps an unparseable line from being
    # reported as a leak.
    bridged=$(podman ps -q 2>/dev/null | xargs -r podman inspect \
        --format '{{.Name}} {{.HostConfig.NetworkMode}}' 2>/dev/null \
        | awk 'NF >= 2 && $2 != "host" && $2 !~ /^container:/' || true)
    if [ -n "$bridged" ]; then
        echo "[killswitch] not covered by $CHAIN (relies on $F_CHAIN):"
        while IFS= read -r line; do [ -n "$line" ] && echo "  $line"; done <<< "$bridged"
    fi
}

case "${1:-}" in
    start)
        assert_ipv6_off
        arm_output
        arm_forward
        if podman_bridges; then
            echo "[killswitch] armed incl. FORWARD twin (bridge-net=$BRIDGE_NET)"
        else
            echo "[killswitch] armed (lan=$LAN wg=$WG_IF mark=$MARK; no podman bridge -> no FORWARD rules)"
        fi
        check_forward_ordering
        ;;
    stop)
        # Emergency release: deleting the jumps makes every rule unreachable,
        # so egress flows freely again. Run 'make block' (or systemctl restart
        # killswitch) to re-arm.
        disarm_output
        disarm_forward
        echo "[killswitch] DISARMED - traffic now leaves unshielded"
        ;;
    status)
        echo "iptables OUTPUT:"; iptables -S OUTPUT
        echo "iptables $CHAIN:"; iptables -S "$CHAIN" 2>/dev/null || echo "  (absent)"
        echo "iptables FORWARD:"; iptables -S FORWARD
        echo "iptables $F_CHAIN:"; iptables -S "$F_CHAIN" 2>/dev/null || echo "  (absent - no podman bridge, nothing forwarded)"
        echo "iptables nat POSTROUTING (tunnel masquerade):"
        iptables -t nat -S POSTROUTING | grep -e MASQUERADE -e "$WG_IF" || echo "  (none)"
        check_forward_ordering
        check_container_networks
        ;;
    *)
        echo "usage: $0 {start|stop|status}" >&2
        exit 2
        ;;
esac
