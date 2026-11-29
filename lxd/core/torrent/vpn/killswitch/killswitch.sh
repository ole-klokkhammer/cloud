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
#
# IPv6: no v6 chain. IPv6 is disabled in this LXC by the profile
# (lxc.sysctl.net.ipv6.conf.all.disable_ipv6), and 'start' asserts that
# instead of mirroring the rules - every rule here is v4-only, so a v6 that
# crept back would reach the internet via eth0 with nothing to stop it.
# Asserting turns that into a failed unit rather than a silent leak.
#
# SCOPE: OUTPUT is the whole story, because every container in this LXC uses
# host networking and so lives in this netns. That assumption is load bearing:
# a container on a podman bridge never traverses OUTPUT - its packets are
# forwarded (FORWARD + POSTROUTING), which nothing here governs - and would
# reach the internet via eth0, with your real IP, the moment wg0 drops. 'status'
# therefore names any non-host container it finds. If that ever prints, this
# file is the wrong tool for that workload: it needs a FORWARD policy of its
# own, which is a different thing to design and to leak-test.
#
# Usage: killswitch.sh {start|stop|status}
set -euo pipefail

LAN="${KILLSWITCH_LAN:-192.168.10.0/24}"
WG_IF="${KILLSWITCH_WG_IF:-wg0}"
MARK="${KILLSWITCH_MARK:-0xca6c}"
CHAIN=TORRENT_KS
F_CHAIN=TORRENT_KSF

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
    # global: 'start' reports the value actually used, which may be the one the
    # tunnel reports rather than the one configured.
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

# Nothing on this box is supposed to forward, so forwarded traffic is not
# misrouted workloads - it is the killswitch being bypassed. A container on a
# podman bridge never traverses OUTPUT, so this is the only rule that speaks
# for it. The profile keeps net.ipv4.ip_forward=0, which makes netavark refuse
# to create a bridge at all; that is the primary defence and this is the belt,
# because a sysctl is one 'sysctl -w' away and an iptables rule is not.
#
# Deliberately a blanket reject with no accepts above it. If a workload ever
# genuinely needs forwarded traffic, it needs a masquerade out of the tunnel,
# an MSS clamp, LAN and reply accepts, and a jump above netavark's own - all
# designed on purpose and leak-tested, not this one rule widened.
arm_forward() {
    iptables -N "$F_CHAIN" 2>/dev/null || { iptables -F "$F_CHAIN"; iptables -D FORWARD -j "$F_CHAIN"; }
    iptables -A "$F_CHAIN" -j REJECT --reject-with icmp-port-unreachable
    # First, so netavark's per-network '-i podmanN ! -o podmanN -j ACCEPT'
    # cannot pre-empt it; 'make status' prints FORWARD so drift is visible.
    iptables -I FORWARD 1 -j "$F_CHAIN"
}

disarm_forward() {
    iptables -D FORWARD -j "$F_CHAIN" 2>/dev/null || true
    iptables -F "$F_CHAIN" 2>/dev/null || true
    iptables -X "$F_CHAIN" 2>/dev/null || true
}

check_container_networks() {
    # Canary for the SCOPE assumption above. OUTPUT cannot see a container on a
    # bridge, and there is no FORWARD policy here to catch it, so one such
    # container is a complete bypass of this killswitch - not a narrower one.
    # Name it rather than let it look like any other pod.
    local bridged
    # 'podman inspect', not 'podman ps --format {{.NetworkMode}}' - that field
    # does not exist on ps and yields an empty string, which then looks like a
    # bridge to any filter. NF>=2 also keeps an unparseable line from being
    # reported as a leak.
    bridged=$(podman ps -q 2>/dev/null | xargs -r podman inspect \
        --format '{{.Name}} {{.HostConfig.NetworkMode}}' 2>/dev/null \
        | awk 'NF >= 2 && $2 != "host" && $2 !~ /^container:/' || true)
    if [ -n "$bridged" ]; then
        echo "[killswitch] WARN: no OUTPUT coverage for these (forwarded traffic, not this file):" >&2
        while IFS= read -r line; do [ -n "$line" ] && echo "  $line" >&2; done <<< "$bridged"
    fi
}

case "${1:-}" in
    start)
        assert_ipv6_off
        arm_output
        arm_forward
        echo "[killswitch] armed (lan=$LAN wg=$WG_IF mark=$mark; no forwarding)"
        ;;
    stop)
        # Emergency release: deleting the jump makes every rule unreachable, so
        # egress flows freely again. Run 'make block' (or systemctl restart
        # killswitch) to re-arm.
        disarm_output
        disarm_forward
        echo "[killswitch] DISARMED - traffic now leaves unshielded"
        ;;
    status)
        echo "iptables OUTPUT:"; iptables -S OUTPUT
        echo "iptables $CHAIN:"; iptables -S "$CHAIN" 2>/dev/null || echo "  (absent)"
        echo "iptables FORWARD (must show '-j $F_CHAIN' first):"; iptables -S FORWARD
        echo "iptables $F_CHAIN:"; iptables -S "$F_CHAIN" 2>/dev/null || echo "  (absent)"
        # 0 is the resting state the profile sets. podman raises it on its own
        # when a bridge network is created or used, so a 1 here means a bridge
        # exists - which is exactly when TORRENT_KSF becomes the defence.
        echo "sysctl net.ipv4.ip_forward: $(sysctl -qn net.ipv4.ip_forward 2>/dev/null) (0 at rest; podman raises it for bridges)"
        check_container_networks
        ;;
    *)
        echo "usage: $0 {start|stop|status}" >&2
        exit 2
        ;;
esac
