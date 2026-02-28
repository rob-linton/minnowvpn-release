#!/bin/bash
# MinnowVPN Unified Development Startup Script
# Starts all 5 components for local server+client debugging:
#   1. Rust VPN daemon (server mode, port 51821)
#   2. Rust VPN daemon (client mode, port 51820)
#   3. Dart REST API server (port 8080)
#   4. Flutter web console (port 5001)
#   5. Flutter desktop client (foreground, with hot reload)
#
# Token strategy:
#   - Client daemon → /var/run/minnowvpn/auth-token (default, Flutter client reads this)
#   - Server daemon → /var/run/minnowvpn/auth-token-server (Dart server reads via env var)
#
# Usage: ./start-dev.sh
# Stop:  ./stop-dev.sh  (or Ctrl+C)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUST_BINARY="$SCRIPT_DIR/minnowvpn-service/target/release/minnowvpn"
SERVER_DIR="$SCRIPT_DIR/minnowvpn_server"
CONSOLE_DIR="$SCRIPT_DIR/minnowvpn_console"
CLIENT_DIR="$SCRIPT_DIR/minnowvpn_client"

# Token paths
CLIENT_TOKEN_PATH="/var/run/minnowvpn/auth-token"
SERVER_TOKEN_PATH="/var/run/minnowvpn/auth-token-server"

# Ports
CLIENT_DAEMON_PORT=51820
SERVER_DAEMON_PORT=51821
DART_SERVER_PORT=8080
CONSOLE_PORT=5001

# Log directory
LOG_DIR="/tmp/minnowvpn-dev"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ============================================================================
# Prerequisites
# ============================================================================

echo -e "${BOLD}${CYAN}MinnowVPN Dev Environment${NC}"
echo "========================="
echo ""

echo -e "${YELLOW}Checking prerequisites...${NC}"

# Check PostgreSQL
if ! nc -z localhost 5432 2>/dev/null; then
    echo -e "${RED}Error: PostgreSQL not running on port 5432${NC}"
    echo "  Start it with: brew services start postgresql"
    echo "  Or: pg_ctl -D /usr/local/var/postgres start"
    exit 1
fi
echo -e "  ${GREEN}PostgreSQL (5432) — OK${NC}"

# Check Redis
if ! nc -z localhost 6379 2>/dev/null; then
    echo -e "${RED}Error: Redis not running on port 6379${NC}"
    echo "  Start it with: brew services start redis"
    exit 1
fi
echo -e "  ${GREEN}Redis (6379) — OK${NC}"

# Check Dart server .env
if [ ! -f "$SERVER_DIR/.env" ]; then
    echo -e "${RED}Error: .env file not found in $SERVER_DIR${NC}"
    echo "  Copy .env.example to .env and configure database settings"
    exit 1
fi
echo -e "  ${GREEN}Dart server .env — OK${NC}"

echo ""

# ============================================================================
# Cleanup existing dev processes
# ============================================================================

echo -e "${YELLOW}Stopping any existing dev processes...${NC}"
if [ -f "$SCRIPT_DIR/stop-dev.sh" ]; then
    "$SCRIPT_DIR/stop-dev.sh" 2>/dev/null || true
else
    # Inline cleanup if stop-dev.sh doesn't exist
    sudo lsof -ti :$SERVER_DAEMON_PORT 2>/dev/null | xargs sudo kill 2>/dev/null || true
    sudo lsof -ti :$CLIENT_DAEMON_PORT 2>/dev/null | xargs sudo kill 2>/dev/null || true
    lsof -ti :$DART_SERVER_PORT 2>/dev/null | xargs kill 2>/dev/null || true
    lsof -ti :$CONSOLE_PORT 2>/dev/null | xargs kill 2>/dev/null || true
    pkill -f "flutter.*minnowvpn" 2>/dev/null || true
    pkill -f "dart.*minnowvpn_server" 2>/dev/null || true
    sleep 1
fi
echo ""

# ============================================================================
# Create log directory
# ============================================================================

mkdir -p "$LOG_DIR"

# ============================================================================
# Build Rust daemon if needed
# ============================================================================

if [ ! -f "$RUST_BINARY" ]; then
    echo -e "${YELLOW}Rust binary not found. Building (this may take a while)...${NC}"
    cd "$SCRIPT_DIR/minnowvpn-service"
    cargo build --release
    cd "$SCRIPT_DIR"
    echo -e "${GREEN}Build complete.${NC}"
    echo ""
fi

# ============================================================================
# Cache sudo credentials upfront
# ============================================================================

echo -e "${YELLOW}Requesting sudo access for VPN daemons...${NC}"
sudo -v
# Keep sudo alive in background
(while true; do sudo -n true 2>/dev/null; sleep 50; done) &
SUDO_KEEPALIVE_PID=$!

# ============================================================================
# Start setuid.sh in background (applies chown/chmod + token perms in a loop)
# ============================================================================

echo -e "${YELLOW}Starting setuid helper...${NC}"
sudo "$SCRIPT_DIR/setuid.sh" &
SETUID_PID=$!
sleep 1
echo -e "  ${GREEN}Setuid helper running${NC}"

# ============================================================================
# Cleanup handler (set early so Ctrl+C during startup still cleans up)
# ============================================================================

cleanup() {
    echo ""
    echo -e "${YELLOW}Shutting down dev environment...${NC}"
    kill $SUDO_KEEPALIVE_PID 2>/dev/null || true
    sudo kill $SETUID_PID 2>/dev/null || true
    "$SCRIPT_DIR/stop-dev.sh" 2>/dev/null || true
    echo -e "${GREEN}Done.${NC}"
    exit 0
}

trap cleanup SIGINT SIGTERM

# ============================================================================
# Start server daemon (port 51821)
# ============================================================================

echo -e "${YELLOW}Starting server daemon (port $SERVER_DAEMON_PORT)...${NC}"
sudo "$RUST_BINARY" --daemon --http-port $SERVER_DAEMON_PORT \
    --token-path "$SERVER_TOKEN_PATH" \
    > "$LOG_DIR/daemon-server.log" 2>&1 &

# Wait for server daemon API
for i in {1..15}; do
    if curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:$SERVER_DAEMON_PORT/api/v1/status 2>/dev/null | grep -q "401\|200"; then
        echo -e "  ${GREEN}Server daemon ready (port $SERVER_DAEMON_PORT)${NC}"
        break
    fi
    if [ $i -eq 15 ]; then
        echo -e "${RED}Error: Server daemon failed to start after 15 seconds${NC}"
        echo "  Check logs: $LOG_DIR/daemon-server.log"
        tail -5 "$LOG_DIR/daemon-server.log" 2>/dev/null || true
        kill $SUDO_KEEPALIVE_PID 2>/dev/null || true
        exit 1
    fi
    sleep 1
done

# ============================================================================
# Start client daemon (port 51820, default token path)
# ============================================================================

echo -e "${YELLOW}Starting client daemon (port $CLIENT_DAEMON_PORT)...${NC}"
sudo "$RUST_BINARY" --daemon \
    > "$LOG_DIR/daemon-client.log" 2>&1 &

# Wait for client daemon API
for i in {1..15}; do
    if curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:$CLIENT_DAEMON_PORT/api/v1/status 2>/dev/null | grep -q "401\|200"; then
        echo -e "  ${GREEN}Client daemon ready (port $CLIENT_DAEMON_PORT)${NC}"
        break
    fi
    if [ $i -eq 15 ]; then
        echo -e "${RED}Error: Client daemon failed to start after 15 seconds${NC}"
        echo "  Check logs: $LOG_DIR/daemon-client.log"
        tail -5 "$LOG_DIR/daemon-client.log" 2>/dev/null || true
        kill $SUDO_KEEPALIVE_PID 2>/dev/null || true
        exit 1
    fi
    sleep 1
done

# ============================================================================
# Make token files readable for dev (setuid.sh handles this in a loop,
# but we do it once here for immediate availability)
# ============================================================================

sudo chmod 644 "$CLIENT_TOKEN_PATH" 2>/dev/null || true
sudo chmod 644 "$SERVER_TOKEN_PATH" 2>/dev/null || true

# ============================================================================
# Start Dart REST API server (port 8080)
# ============================================================================

echo -e "${YELLOW}Starting Dart API server (port $DART_SERVER_PORT)...${NC}"
cd "$SERVER_DIR"

# Get dependencies if needed
if [ ! -d ".dart_tool" ]; then
    echo "  Running dart pub get..."
    dart pub get
fi

# Start with VPN_DAEMON_TOKEN_PATH so it reads the server daemon's token
VPN_DAEMON_TOKEN_PATH="$SERVER_TOKEN_PATH" dart run bin/server.dart \
    > "$LOG_DIR/dart-server.log" 2>&1 &

cd "$SCRIPT_DIR"

# Wait for Dart server health check
for i in {1..30}; do
    if curl -s http://localhost:$DART_SERVER_PORT/api/v1/health > /dev/null 2>&1; then
        echo -e "  ${GREEN}Dart API server ready (port $DART_SERVER_PORT)${NC}"
        break
    fi
    if [ $i -eq 30 ]; then
        echo -e "${RED}Error: Dart server failed to start after 30 seconds${NC}"
        echo "  Check logs: $LOG_DIR/dart-server.log"
        tail -10 "$LOG_DIR/dart-server.log" 2>/dev/null || true
        "$SCRIPT_DIR/stop-dev.sh" 2>/dev/null || true
        kill $SUDO_KEEPALIVE_PID 2>/dev/null || true
        exit 1
    fi
    sleep 1
done

# ============================================================================
# Start Flutter web console (port 5001, background)
# ============================================================================

echo -e "${YELLOW}Starting Flutter web console (port $CONSOLE_PORT)...${NC}"
cd "$CONSOLE_DIR"

if [ ! -d ".dart_tool" ]; then
    echo "  Running flutter pub get..."
    flutter pub get
fi

flutter run -d chrome --web-port=$CONSOLE_PORT \
    --dart-define=API_URL=http://localhost:$DART_SERVER_PORT/api/v1 \
    > "$LOG_DIR/flutter-console.log" 2>&1 &

cd "$SCRIPT_DIR"
echo -e "  ${GREEN}Flutter console launching (port $CONSOLE_PORT)${NC}"

# ============================================================================
# Print summary
# ============================================================================

echo ""
echo -e "${BOLD}${GREEN}=== Dev Environment Ready ===${NC}"
echo ""
echo -e "  ${CYAN}Server daemon${NC}    http://127.0.0.1:$SERVER_DAEMON_PORT  (token: $SERVER_TOKEN_PATH)"
echo -e "  ${CYAN}Client daemon${NC}    http://127.0.0.1:$CLIENT_DAEMON_PORT  (token: $CLIENT_TOKEN_PATH)"
echo -e "  ${CYAN}Dart API server${NC}  http://localhost:$DART_SERVER_PORT"
echo -e "  ${CYAN}Web console${NC}      http://localhost:$CONSOLE_PORT"
echo -e "  ${CYAN}Logs${NC}             $LOG_DIR/"
echo ""
echo -e "${BOLD}To start VPN tunnels for debugging:${NC}"
echo ""
echo -e "  ${YELLOW}# Start server tunnel:${NC}"
echo '  CONFIG=$(cat minnowvpn-service/docs/clients/wg0.conf) && \'
echo '  curl -X POST http://127.0.0.1:'"$SERVER_DAEMON_PORT"'/api/v1/server/start \'
echo '    -H "Authorization: Bearer $(cat '"$SERVER_TOKEN_PATH"')" \'
echo '    -H "Content-Type: application/json" \'
echo '    -d "$(jq -n --arg c "$CONFIG" '"'"'{"config":$c}'"'"')"'
echo ""
echo -e "  ${YELLOW}# Start client tunnel:${NC}"
echo '  CONFIG=$(cat minnowvpn-service/docs/clients/local-client.conf) && \'
echo '  curl -X POST http://127.0.0.1:'"$CLIENT_DAEMON_PORT"'/api/v1/connect \'
echo '    -H "Authorization: Bearer $(cat '"$CLIENT_TOKEN_PATH"')" \'
echo '    -H "Content-Type: application/json" \'
echo '    -d "$(jq -n --arg c "$CONFIG" '"'"'{"config":$c}'"'"')"'
echo ""
echo -e "${BOLD}Stop:${NC} Ctrl+C or ./stop-dev.sh"
echo ""

# ============================================================================
# Start Flutter desktop client (foreground — hot reload available)
# ============================================================================

echo -e "${YELLOW}Starting Flutter desktop client (foreground, hot reload available)...${NC}"
echo ""

cd "$CLIENT_DIR"

if [ ! -d ".dart_tool" ]; then
    echo "  Running flutter pub get..."
    flutter pub get
fi

# Detect platform
case "$(uname -s)" in
    Darwin)  PLATFORM="macos" ;;
    Linux)   PLATFORM="linux" ;;
    MINGW*|MSYS*|CYGWIN*) PLATFORM="windows" ;;
    *)
        echo -e "${RED}Unsupported platform: $(uname -s)${NC}"
        cleanup
        ;;
esac

# Run in foreground so user gets hot reload
# Use "|| true" to prevent non-zero exit from aborting before cleanup
flutter run -d "$PLATFORM" || true

# When Flutter client exits, clean up everything
cd "$SCRIPT_DIR"
cleanup
