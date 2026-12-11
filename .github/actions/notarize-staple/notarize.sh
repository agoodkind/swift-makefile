#!/usr/bin/env bash
set -euo pipefail

# Submits release artifacts to Apple notarization and staples tickets via
# `swift-mk notarize`.
#
# Purpose:
#   Executes the final notarization step for the standalone
#   `.github/actions/notarize-staple/action.yml` composite action. It parses
#   whitespace- or newline-separated artifact paths from ARTIFACT_PATH and
#   passes them as explicit positional arguments to `swift-mk notarize`.
#
# Caller:
#   .github/actions/notarize-staple/action.yml
#
# Required environment variables:
#   ARTIFACT_PATH            Whitespace- or newline-separated artifact paths.
#   APPLE_NOTARY_KEY_BASE64  Base64-encoded App Store Connect API .p8 key.
#   APPLE_NOTARY_KEY_ID      App Store Connect API key ID.
#   APPLE_NOTARY_ISSUER_ID   App Store Connect API issuer UUID.
#
# Optional environment variables:
#   RESOLVED_BIN   Path to a preinstalled `swift-mk` executable. Defaults to
#                  `.swift-mk-notarize-bin/swift-mk`.
#
# Exit codes:
#   0   All artifacts were accepted by Apple and stapled cleanly.
#   1   Engine binary is not executable, ARTIFACT_PATH is empty, or
#       `swift-mk notarize` failed.

readonly ARTIFACT_PATH="${ARTIFACT_PATH:?ARTIFACT_PATH is required}"
readonly DEFAULT_BIN="${PWD}/.swift-mk-notarize-bin/swift-mk"
readonly BIN_PATH="${RESOLVED_BIN:-${DEFAULT_BIN}}"

if [[ ! -x "${BIN_PATH}" ]]; then
    printf 'notarize-staple: swift-mk binary is not executable at %s\n' "${BIN_PATH}" >&2
    exit 1
fi

artifacts=()
while IFS= read -r line; do
    # Split space-separated tokens on a single line while preserving multiline input.
    # shellcheck disable=SC2206
    line_items=( ${line} )
    for item in "${line_items[@]}"; do
        if [[ -n "${item}" ]]; then
            artifacts+=("${item}")
        fi
    done
done <<< "${ARTIFACT_PATH}"

if (( ${#artifacts[@]} == 0 )); then
    printf 'notarize-staple: no artifacts to notarize\n' >&2
    exit 1
fi

"${BIN_PATH}" notarize "${artifacts[@]}"
