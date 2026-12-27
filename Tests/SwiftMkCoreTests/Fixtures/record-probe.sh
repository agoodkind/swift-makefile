#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
    swiftc)
        printf 'probe\n' >> "$PROBE_LOG"
        printf '%s\n' '-cache-compile-job'
        ;;
    swift) printf '%s\n' '--manifest-cache' ;;
    clang) printf '%s\n' '-fcache-compile-job -fdepscan=' ;;
    xcodebuild) printf 'Xcode 27.0\n' ;;
esac
