#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

if [[ "${1:-}" == provision-bundle ]]; then
    printf 'fresh\n' > .make/swift.mk
    exit 0
fi
if [[ -n "${SWIFT_MK_BIN:-}${SWIFT_MK_DEV_DIR:-}" || "${SWIFT_MK_FORCE_REFRESH}" != 1 ]]; then
    printf 'smoke-fetch attempted to reuse a local engine.\n' >&2
    exit 3
fi
pwd > "${PROBE_DIRECTORY}"
mkdir -p .make
cp "$0" .make/swift-mk
chmod +x .make/swift-mk
