#!/bin/sh
# =============================================================================
# MinnowVPN VPN Daemon - Docker Entrypoint
# =============================================================================
# Sets up iptables NAT/masquerade rules for VPN traffic routing before
# starting the daemon. Required for clients to reach the internet via VPN.
# =============================================================================

set -e

VPN_SUBNET="${VPN_SUBNET:-10.0.0.0/24}"

# Detect default outbound interface
DEFAULT_IFACE=$(ip route show default | awk '{print $5}' | head -1)

if [ -z "$DEFAULT_IFACE" ]; then
    echo "[entrypoint] WARNING: Could not detect default network interface"
    echo "[entrypoint] NAT rules will not be configured - VPN clients won't have internet access"
else
    echo "[entrypoint] Configuring NAT for VPN subnet $VPN_SUBNET via $DEFAULT_IFACE"

    # Enable IP forwarding (should already be set by setup.sh, but ensure it)
    sysctl -w net.ipv4.ip_forward=1 > /dev/null 2>&1 || true

    # NAT masquerade: VPN client traffic appears to come from the server's IP
    iptables -t nat -C POSTROUTING -s "$VPN_SUBNET" -o "$DEFAULT_IFACE" -j MASQUERADE 2>/dev/null \
        || iptables -t nat -A POSTROUTING -s "$VPN_SUBNET" -o "$DEFAULT_IFACE" -j MASQUERADE

    # Allow forwarding for VPN traffic via DOCKER-USER chain.
    # Docker inserts its own chains (DOCKER-USER, DOCKER-FORWARD) at the top of FORWARD,
    # so rules added directly to FORWARD are never reached. DOCKER-USER is the official
    # chain for custom forwarding rules when Docker manages iptables.
    if iptables -L DOCKER-USER -n >/dev/null 2>&1; then
        iptables -C DOCKER-USER -i tun+ -j ACCEPT 2>/dev/null \
            || iptables -I DOCKER-USER -i tun+ -j ACCEPT
        iptables -C DOCKER-USER -o tun+ -j ACCEPT 2>/dev/null \
            || iptables -I DOCKER-USER -o tun+ -j ACCEPT
    else
        # Fallback for non-Docker environments
        iptables -C FORWARD -i tun+ -j ACCEPT 2>/dev/null \
            || iptables -I FORWARD -i tun+ -j ACCEPT
        iptables -C FORWARD -o tun+ -j ACCEPT 2>/dev/null \
            || iptables -I FORWARD -o tun+ -j ACCEPT
    fi

    echo "[entrypoint] NAT rules configured successfully"
fi

echo "[entrypoint] Starting MinnowVPN daemon..."
exec "$@"
