#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

if [[ "${1:-}" != version ]]; then
    printf 'Expected the installer to check the engine version.\n' >&2
    exit 1
fi
if [[ "${FAIL_LAUNCH:-}" == 1 ]]; then
    printf 'The test executable could not start.\n' >&2
    exit 37
fi
printf 'version: fixture\n'
