#!/usr/bin/env bash
# Persistent torrent killswitch for the core:torrent LXC.
#
# Installs default-deny OUTPUT rules that are ALWAYS armed, independent of
# wg-quick's lifecycle: internet egress is rejected unless it leaves via
# wg0 or carries the WireGuard fwmark. The tunnel coming up only restores
# egress; it no longer defines it. This removes the leak windows that the
# old PostUp/PreDown rules had during restarts and failed starts.
#
# Rules live in dedicated chains reached via a single jump rule, so
# re-arming is an atomic flush + rebuild:
#   TORRENT_KS  <- OUTPUT   (host-netns traffic, incl. all host-network pods)
#   TORRENT_KS6 <- OUTPUT   (IPv6 mirror)
#
# SCOPE: OUTPUT only. The whole torrent stack runs with network_mode: host,
# so every packet is locally generated and covered here. Bridged/podman-NAT
# traffic flows through FORWARD and would be UNCOVERED - a container on a
# bridge reaches the internet via eth0 (real IP) the moment wg0 drops.
# That was measured, and a FORWARD twin was tried and reverted: container
# DNS (aardvark) and tunnel path-MTU (MSS clamping) each needed their own
# fixes and it was not worth the complexity. Keep internet-facing apps on
# host network; bridge is LAN-only.
#
# Usage: killswitch.sh {start|stop|status}
set -euo pipefail

LAN="${KILLSWITCH_LAN:-192.168.10.0/24}"
LAN6="${KILLSWITCH_LAN6:-fd00:10::/64}"   # v6 LAN counterpart; unused while v6 is off
LAN_IF="${KILLSWITCH_IF:-eth0}"
WG_IF="${KILLSWITCH_WG_IF:-wg0}"
MARK="${KILLSWITCH_MARK:-0xca6c}"
V4_CHAIN=TORRENT_KS
V6_CHAIN=TORRENT_KS6

install_v4() {
    # Mirror of wg-quick's OUTPUT rule, but with the interface and fwmark
    # resolved from our own config instead of %i (systemd's unit-instance
    # specifier, which wg-quick expands but a plain bash script cannot).
    local mark
    mark=$(wg show "$WG_IF" fwmark 2>/dev/null) || mark="$MARK"
    iptables -N "$V4_CHAIN" 2>/dev/null || { iptables -F "$V4_CHAIN"; iptables -D OUTPUT -j "$V4_CHAIN"; }
    # LAN stays open (management, NAS, reverse proxies on-LAN): egress out
    # the LAN interface and anything destined for the LAN subnet is allowed.
    iptables -A "$V4_CHAIN" -o "$LAN_IF" -d "$LAN" -j ACCEPT
    iptables -A "$V4_CHAIN" -d "$LAN" -j ACCEPT
    iptables -A "$V4_CHAIN" ! -o "$WG_IF" -m mark ! --mark "$mark" -m addrtype ! --dst-type LOCAL -j REJECT
    iptables -I OUTPUT 1 -j "$V4_CHAIN"
}

install_v6() {
    # IPv6 is disabled in this LXC (sysctl disable_ipv6); build the mirror
    # chain only when the family is actually available, so 'start' is not
    # held hostage by an ip6tables failure on a v6-less box.
    local mark
    mark=$(wg show "$WG_IF" fwmark 2>/dev/null) || mark="$MARK"
    ip6tables -N "$V6_CHAIN" 2>/dev/null || { ip6tables -F "$V6_CHAIN" 2>/dev/null || return 0; ip6tables -D OUTPUT -j "$V6_CHAIN" 2>/dev/null || true; }
    ip6tables -A "$V6_CHAIN" ! -o "$WG_IF" -m mark ! --mark "$mark" -m addrtype ! --dst-type LOCAL -j REJECT
    ip6tables -I OUTPUT 1 -j "$V6_CHAIN"
}

remove_chain() { # $1=cmd $2=base-chain $3=chain
    "$1" -D "$2" -j "$3" 2>/dev/null || true
    "$1" -F "$3" 2>/dev/null || true
    "$1" -X "$3" 2>/dev/null || true
}

case "${1:-}" in
    start)
        install_v4
        install_v6
        echo "[killswitch] armed (lan=$LAN if=$LAN_IF wg=$WG_IF mark=$MARK)"
        ;;
    stop)
        # Emergency release: removes the jumps so egress flows freely again.
        # Run 'make block' (or systemctl restart killswitch) to re-arm.
        remove_chain iptables OUTPUT "$V4_CHAIN"
        remove_chain ip6tables OUTPUT "$V6_CHAIN"
        echo "[killswitch] DISARMED - traffic now leaves unshielded"
        ;;
    status)
        echo "iptables OUTPUT:"; iptables -S OUTPUT
        echo "iptables $V4_CHAIN:"; iptables -S "$V4_CHAIN" 2>/dev/null || echo "  (absent)"
        echo "ip6tables OUTPUT:"; ip6tables -S OUTPUT
        echo "ip6tables $V6_CHAIN:"; ip6tables -S "$V6_CHAIN" 2>/dev/null || echo "  (absent)"
        ;;
    *)
        echo "usage: $0 {start|stop|status}" >&2
        exit 2
        ;;
esac
