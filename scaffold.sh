#!/usr/bin/env bash
set -euo pipefail

run() {
    local status
    if "$@"; then
        return 0
    else
        status=$?
        printf 'scaffold: %s exited %d\n' "$1" "$status" >&2
        return "$status"
    fi
}

if [[ -n "${SWIFT_MK_BIN:-}" ]]; then
    run "$SWIFT_MK_BIN" scaffold "$@"
    exit 0
fi
if [[ "${_SWIFT_MK_PROVISIONED:-}" == 1 ]]; then
    run .make/swift-mk scaffold "$@"
    exit 0
fi

BASE="${SWIFT_MK_BASE_URL:-https://raw.githubusercontent.com/agoodkind/swift-makefile/main}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/swift-mk-scaffold.XXXXXXXX")
trap 'run rm -rf "$WORK"' EXIT
if [[ -n "${SWIFT_MK_DEV_DIR:-}" ]]; then
    export SWIFT_MK_DEV_DIR
    SWIFT_MK_DEV_DIR=$(cd "$SWIFT_MK_DEV_DIR" && pwd -P)
    SCRIPT="$SWIFT_MK_DEV_DIR/scripts/swift-mk-bootstrap.sh"
else
    SCRIPT="$WORK/bootstrap.sh"
    run curl -fsSL --connect-timeout 5 --max-time 30 "$BASE/scripts/swift-mk-bootstrap.sh" -o "$SCRIPT"
fi
(
    cd "$WORK"
    run bash "$SCRIPT"
)
run "$WORK/.make/swift-mk" scaffold "$@"
