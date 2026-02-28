#!/bin/bash
# MinnowVPN Unified Development Stop Script
# Stops all components started by start-dev.sh

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}MinnowVPN Dev Environment — Shutting Down${NC}"
echo "============================================"

# Function to kill processes on a specific port
kill_port() {
    local port=$1
    local label=$2
    local use_sudo=$3
    local pids
    pids=$(lsof -ti :$port 2>/dev/null || true)
    if [ -n "$pids" ]; then
        echo -e "  ${YELLOW}Stopping $label (port $port)...${NC}"
        if [ "$use_sudo" = "sudo" ]; then
            echo "$pids" | xargs sudo kill 2>/dev/null || true
        else
            echo "$pids" | xargs kill 2>/dev/null || true
        fi
        sleep 1
        # Force kill if still running
        pids=$(lsof -ti :$port 2>/dev/null || true)
        if [ -n "$pids" ]; then
            if [ "$use_sudo" = "sudo" ]; then
                echo "$pids" | xargs sudo kill -9 2>/dev/null || true
            else
                echo "$pids" | xargs kill -9 2>/dev/null || true
            fi
        fi
    else
        echo -e "  ${GREEN}$label (port $port) — not running${NC}"
    fi
}

# Stop in reverse order: Flutter apps → Dart server → daemons
# This prevents connection errors in the UIs during shutdown

# 1. Flutter processes (pattern-based since they don't bind fixed ports reliably)
flutter_pids=$(pgrep -f "flutter.*minnowvpn_console" 2>/dev/null || true)
if [ -n "$flutter_pids" ]; then
    echo -e "  ${YELLOW}Stopping Flutter console...${NC}"
    echo "$flutter_pids" | xargs kill 2>/dev/null || true
fi

flutter_client_pids=$(pgrep -f "flutter.*minnowvpn_client" 2>/dev/null || true)
if [ -n "$flutter_client_pids" ]; then
    echo -e "  ${YELLOW}Stopping Flutter client...${NC}"
    echo "$flutter_client_pids" | xargs kill 2>/dev/null || true
fi

# Also kill Chrome DevTools / Flutter web server on port 5001
kill_port 5001 "Flutter web console" ""

# 2. Dart REST API server
kill_port 8080 "Dart API server" ""
# Pattern-based fallback
pkill -f "dart.*minnowvpn_server" 2>/dev/null || true

# 3. VPN daemons (try without sudo first, fall back to sudo)
kill_port 51821 "Server daemon" ""
kill_port 51820 "Client daemon" ""
# Pattern-based fallback for daemons
pkill -f "minnowvpn.*--daemon" 2>/dev/null || true
# Sudo fallback in case daemons were started with sudo directly
sudo kill $(lsof -ti :51821) 2>/dev/null || true
sudo kill $(lsof -ti :51820) 2>/dev/null || true

sleep 1
echo ""
echo -e "${GREEN}All dev services stopped.${NC}"
