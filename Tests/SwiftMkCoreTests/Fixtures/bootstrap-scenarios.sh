#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/swift-mk-bootstrap.sh
source "$1"

# Simulate elapsed transfer time at the curl boundary. Real GET requests
# still exercise the HTTP response, archive extraction and snapshot swap.
curl() {
    local -a arguments=("$@")
    local duration=9
    local rate=2048
    local limit=0
    local interval=0
    local deadline=0
    local probe=0

    while (( $# > 0 )); do
        case "$1" in
            --head) probe=1 ;;
            --max-time) deadline="$2"; shift ;;
            --speed-limit) limit="$2"; shift ;;
            --speed-time) interval="$2"; shift ;;
        esac
        shift
    done
    if (( probe )); then
        duration=5
    fi
    if [[ "${SCENARIO}" == "stalled" ]]; then
        rate=0
    fi
    if (( (deadline > 0 && duration > deadline) || (rate < limit && duration >= interval) )); then
        printf 'curl: (28) Operation timed out\n' >&2
        return 28
    fi
    command curl "${arguments[@]}"
}

SCENARIO="$2"
case "${SCENARIO}" in
    lock) LOCK_WAIT_SECONDS=0 main ;;
    stalled|progressing) main ;;
    *) printf 'Unknown bootstrap scenario %s\n' "${SCENARIO}" >&2; exit 1 ;;
esac
