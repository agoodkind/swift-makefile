#!/usr/bin/env bash
set -euo pipefail

# Minimal fake `route` command used by StartCasProxyScriptTests.
#
# Purpose:
#   Emits a macOS `route -n get default` response containing FAKE_ROUTE_GATEWAY
#   so start-cas-proxy.sh gateway discovery can be tested hermetically.
#
# Caller:
#   Tests/SwiftMkCoreTests/StartCasProxyScriptTests.swift
#
# Required environment variables:
#   FAKE_ROUTE_GATEWAY  Gateway value printed in the `gateway:` line.
#
# Exit codes:
#   0   Always succeeds when FAKE_ROUTE_GATEWAY is set.

readonly GATEWAY_VALUE="${FAKE_ROUTE_GATEWAY:?FAKE_ROUTE_GATEWAY is required}"

printf '   route to: default\n'
printf 'destination: default\n'
printf '    gateway: %s\n' "${GATEWAY_VALUE}"
printf '  interface: en0\n'
