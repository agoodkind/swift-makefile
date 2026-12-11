#!/usr/bin/env bash
set -euo pipefail

# Minimal fake `gha-mac-broker` executable used by StartCasProxyScriptTests.
#
# Purpose:
#   Accepts `cas-proxy` flags, records them to FAKE_BROKER_ARGS_LOG, reads
#   `-token-file` when provided, creates the requested `-socket` and
#   `-ready-file`, and stays alive briefly so start-cas-proxy.sh observes a
#   running background daemon.
#
# Caller:
#   Tests/SwiftMkCoreTests/StartCasProxyScriptTests.swift
#
# Optional environment variables:
#   FAKE_BROKER_ARGS_LOG   File receiving the observed upstream and token values.
#
# Exit codes:
#   0   Fake proxy completed normally.
#   2   Unexpected subcommand.

main() {
    local subcommand="${1:-}"
    local socket_path=""
    local upstream_url=""
    local ready_file=""
    local token_file=""
    local token_value=""

    if [[ "${subcommand}" != "cas-proxy" ]]; then
        printf 'fake-cas-broker: unexpected subcommand %s\n' "${subcommand}" >&2
        exit 2
    fi
    shift

    while (( $# > 0 )); do
        case "$1" in
            -socket)
                socket_path="$2"
                shift 2
                ;;
            -upstream)
                upstream_url="$2"
                shift 2
                ;;
            -ready-file)
                ready_file="$2"
                shift 2
                ;;
            -token-file)
                token_file="$2"
                shift 2
                ;;
            -fallback-dir)
                shift 2
                ;;
            *)
                shift
                ;;
        esac
    done

    if [[ -n "${token_file}" ]]; then
        if [[ -f "${token_file}" ]]; then
            token_value="$(cat "${token_file}")"
        fi
    fi

    if [[ -n "${FAKE_BROKER_ARGS_LOG:-}" ]]; then
        printf 'upstream=%s\n' "${upstream_url}" > "${FAKE_BROKER_ARGS_LOG}"
        printf 'token=%s\n' "${token_value}" >> "${FAKE_BROKER_ARGS_LOG}"
    fi

    if [[ -n "${socket_path}" ]]; then
        : > "${socket_path}"
    fi
    if [[ -n "${ready_file}" ]]; then
        printf '%s\n' "${socket_path}" > "${ready_file}"
    fi

    sleep 2
}

main "$@"
