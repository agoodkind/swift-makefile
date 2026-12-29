#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

if [[ "$1" == build-inputs ]]; then
    printf 'scan\n' >> scans
fi
if [[ "$1" != make || "${2:-}" != build ]]; then
    "${ENGINE}" "$@"
    exit 0
fi
if [[ "${FAIL_BUILD:-}" == 1 ]]; then
    printf 'The fixture compiler failed.\n' >&2
    exit 19
fi
printf 'build\n' >> builds
touch "App Product"
