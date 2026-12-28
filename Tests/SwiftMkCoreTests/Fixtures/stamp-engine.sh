#!/usr/bin/env bash
set -eu
if [[ "$1" == build-inputs ]]; then
    printf 'scan\n' >> scans
fi
if [[ "$1" == make && "$2" == build ]]; then
    if [[ "${FAIL_BUILD:-}" == 1 ]]; then
        printf 'The fixture compiler failed.\n' >&2
        exit 19
    fi
    printf 'build\n' >> builds
    touch "App Product"
    exit 0
fi
exec "${ENGINE}" "$@"
