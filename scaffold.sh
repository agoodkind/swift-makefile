#!/usr/bin/env bash
set -Eeuo pipefail

BASE="${SWIFT_MK_BASE_URL:-https://raw.githubusercontent.com/agoodkind/swift-makefile/main}"
WORK=""
trap 'printf "scaffold: command on line %d exited %d\n" "$LINENO" "$?" >&2' ERR

prepare_installer() {
    local -a download=(curl -fsSL --connect-timeout 5 --max-time 30)
    if [[ -n "${SWIFT_MK_DEV_DIR:-}" ]]; then
        SWIFT_MK_DEV_DIR=$(cd "$SWIFT_MK_DEV_DIR" && pwd -P)
        export SWIFT_MK_DEV_DIR
        cp "$SWIFT_MK_DEV_DIR/scripts/swift-mk-bootstrap.sh" "$WORK/bootstrap.sh"
        return
    fi
    "${download[@]}" "$BASE/scripts/swift-mk-bootstrap.sh" -o "$WORK/bootstrap.sh"
}

main() {
    if [[ -n "${SWIFT_MK_BIN:-}" ]]; then
        "$SWIFT_MK_BIN" scaffold "$@"
        return
    fi
    if [[ "${_SWIFT_MK_PROVISIONED:-}" == 1 ]]; then
        .make/swift-mk scaffold "$@"
        return
    fi
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/swift-mk-scaffold.XXXXXXXX")
    trap 'rm -rf "$WORK"' EXIT
    prepare_installer
    (
        cd "$WORK"
        bash bootstrap.sh
    )
    "$WORK/.make/swift-mk" scaffold "$@"
}

main "$@"
