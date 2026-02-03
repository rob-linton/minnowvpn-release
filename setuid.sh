#!/bin/bash
# Wrapper script that delegates to minnowvpn-service submodule
cd "$(dirname "$0")/minnowvpn-service" && ./setuid.sh
