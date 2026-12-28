#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

record_arguments() {
    printf 'BEGIN\n'
    printf '%s\n' "$@"
    printf 'END\n'
}

main() {
    local previous="" scheme="" argument
    for argument in "$@"; do
        if [[ "$previous" == -scheme ]]; then
            scheme="$argument"
        fi
        previous="$argument"
    done
    record_arguments "$@" >> "${FAKE_XCODEBUILD_ARGS_LOG:?}"
    printf 'fake xcodebuild scheme=%s\n' "$scheme"
    if [[ -n "${FAKE_XCODEBUILD_FAIL_SCHEME:-}" && "$scheme" == "$FAKE_XCODEBUILD_FAIL_SCHEME" ]]; then
        exit "${FAKE_XCODEBUILD_FAIL_STATUS:?}"
    fi
}

main "$@"
