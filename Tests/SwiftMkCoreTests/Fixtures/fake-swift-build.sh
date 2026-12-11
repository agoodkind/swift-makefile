#!/usr/bin/env bash
set -euo pipefail

# Minimal fake `swift` executable used by ToolchainBuildScriptTests.
#
# Purpose:
#   Records `--scratch-path` and emits a runnable fake `swift-mk` binary plus
#   a resource bundle so scripts/swift-mk-build.sh and
#   .github/actions/setup-build-env/resolve-swift-mk.sh can be unit-tested
#   without running a real SwiftPM build.
#
# Caller:
#   Tests/SwiftMkCoreTests/ToolchainBuildScriptTests.swift
#
# Required environment variables:
#   FAKE_SWIFT_BIN_DIR  Directory where fake build outputs are staged.
#   FAKE_SWIFT_MK_SRC   Path to fake-swift-mk-bin.sh copied as the built binary.
#
# Optional environment variables:
#   FAKE_SWIFT_SCRATCH_LOG  File that receives every observed `--scratch-path` value.
#   FAKE_SWIFT_BUILD_LOG    File that receives one line per non-query build call.
#
# Exit codes:
#   0   Build or `--show-bin-path` query succeeded.

readonly BIN_DIR="${FAKE_SWIFT_BIN_DIR:?FAKE_SWIFT_BIN_DIR is required}"
readonly FAKE_BIN_SRC="${FAKE_SWIFT_MK_SRC:?FAKE_SWIFT_MK_SRC is required}"

main() {
    local arg
    local next_is_scratch="false"
    local show_bin_path="false"
    local scratch_value=""

    if [[ "${1:-}" == "--version" ]]; then
        printf 'Apple Swift version 6.3\n'
        exit 0
    fi

    for arg in "$@"; do
        if [[ "${next_is_scratch}" == "true" ]]; then
            scratch_value="${arg}"
            next_is_scratch="false"
            continue
        fi
        if [[ "${arg}" == "--scratch-path" ]]; then
            next_is_scratch="true"
            continue
        fi
        if [[ "${arg}" == "--show-bin-path" ]]; then
            show_bin_path="true"
        fi
    done

    if [[ "${show_bin_path}" == "true" ]]; then
        printf '%s\n' "${BIN_DIR}"
        exit 0
    fi

    if [[ -n "${FAKE_SWIFT_SCRATCH_LOG:-}" ]]; then
        printf '%s\n' "${scratch_value}" >> "${FAKE_SWIFT_SCRATCH_LOG}"
    fi
    if [[ -n "${FAKE_SWIFT_BUILD_LOG:-}" ]]; then
        printf 'build\n' >> "${FAKE_SWIFT_BUILD_LOG}"
    fi

    mkdir -p "${BIN_DIR}/swift-makefile_SwiftMkCore.bundle"
    cp "${FAKE_BIN_SRC}" "${BIN_DIR}/swift-mk"
    chmod +x "${BIN_DIR}/swift-mk"
    printf 'resource\n' > "${BIN_DIR}/swift-makefile_SwiftMkCore.bundle/swiftlint.yml"
}

main "$@"
