#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "install-swift-mk: command on line %d exited %d.\n" "$LINENO" "$?" >&2' ERR

select_project() {
    local root
    cd -P "$GITHUB_WORKSPACE"
    root=$PWD
    if [[ -z "${SWIFT_MK_CI_PROJECT:-}" ]]; then
        return 0
    fi
    cd -P "$SWIFT_MK_CI_PROJECT"
    if [[ "$PWD" != "$root" && "$PWD" != "$root/"* ]]; then
        printf 'setup-swift-mk: choose a project inside the checkout.\n' >&2
        return 1
    fi
}

select_source() {
    unset SWIFT_MK_BIN SWIFT_MK_DEV_DIR SWIFT_MK_FORCE_REFRESH _SWIFT_MK_PROVISIONED
    if [[ "$GITHUB_REPOSITORY" == agoodkind/swift-makefile && "${SWIFT_MK_LINUX_ENGINE:-}" != release ]]; then
        # Release jobs check out the source commit separately from the workflow.
        export SWIFT_MK_DEV_DIR="${SWIFT_MK_CI_SOURCE:-$1}"
        # Keep SwiftPM checkouts outside the cache action's manifest scan.
        if [[ -z "${SWIFT_MK_BUILD_SCRATCH_PATH:-}" ]]; then
            SWIFT_MK_BUILD_SCRATCH_PATH=$(mktemp -d "${RUNNER_TEMP:?}/swift-mk-build.XXXXXXXX")
        fi
        export SWIFT_MK_BUILD_SCRATCH_PATH
    fi
}

record_install() {
    {
        if [[ -n "${SWIFT_MK_DEV_DIR:-}" ]]; then
            printf 'SWIFT_MK_BUILD_SCRATCH_PATH=%s\n' "$SWIFT_MK_BUILD_SCRATCH_PATH"
        fi
        printf '_SWIFT_MK_PROVISIONED=1\n'
        printf 'SWIFT_MK_BIN=%s\n' "$1"
        if [[ "$RUNNER_OS" == macOS && "${SWIFT_MK_POOL:-}" != 1 ]]; then
            printf 'TAR_OPTIONS=--sparse\n'
        fi
    } >> "$GITHUB_ENV"
}

main() {
    local action_root bootstrap binary
    : "${GITHUB_REPOSITORY:?Set the calling repository.}"
    : "${GITHUB_WORKSPACE:?Set the checkout directory.}"
    : "${GITHUB_ENV:?Set the job environment file.}"
    : "${GITHUB_ACTION_PATH:?Set the action directory.}"
    : "${RUNNER_OS:?Set the runner operating system.}"

    cd -P "$GITHUB_ACTION_PATH/../../.."
    action_root=$PWD
    bootstrap="$action_root/scripts/swift-mk-bootstrap.sh"
    select_project
    select_source "$action_root"
    bash "$bootstrap"
    binary="$PWD/.make/swift-mk"
    "$binary" provision-bundle
    install -m 0755 "$bootstrap" .make/swift-mk-bootstrap.sh
    record_install "$binary"
}

main
