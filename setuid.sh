#!/bin/bash
# Wrapper script that delegates to minnowvpn-service/setuid.sh
cd "$(dirname "$0")/minnowvpn-service" && ./setuid.sh
