#!/usr/bin/env bash
set -euo pipefail

# Notarizes and staples built release artifacts using the job's provisioned
# `swift-mk` binary.
#
# Purpose:
#   Runs inside the `release / Build` job right after `make release-build` and
#   `scripts/resolve-release-artifacts.sh`. Reusing SWIFT_MK_BIN on the same
#   macOS runner eliminates a second macOS runner slot, an artifact upload and
#   download round-trip, and a standalone `swift-mk` installation.
#
# Caller:
#   .github/workflows/_release.yml (step "Notarize and staple")
#
# Required environment variables:
#   SWIFT_MK_BIN             Path to the executable `swift-mk` provisioned by
#                            `setup-build-env`.
#   ARTIFACT_PATH            Newline-separated artifact paths from
#                            `scripts/resolve-release-artifacts.sh`.
#   APPLE_NOTARY_KEY_BASE64  Base64-encoded App Store Connect API .p8 key.
#   APPLE_NOTARY_KEY_ID      App Store Connect API key ID.
#   APPLE_NOTARY_ISSUER_ID   App Store Connect API issuer UUID.
#
# Exit codes:
#   0   All matched artifacts were accepted by Apple and stapled cleanly.
#   1   SWIFT_MK_BIN is missing or not executable, ARTIFACT_PATH is empty, or
#       `swift-mk notarize` failed.

readonly ARTIFACT_PATH="${ARTIFACT_PATH:?ARTIFACT_PATH is required}"

if [[ -z "${SWIFT_MK_BIN:-}" ]]; then
    printf 'notarize: SWIFT_MK_BIN is unset; setup-build-env did not run\n' >&2
    exit 1
fi

if [[ ! -x "${SWIFT_MK_BIN}" ]]; then
    printf 'notarize: SWIFT_MK_BIN is not executable at %s\n' "${SWIFT_MK_BIN}" >&2
    exit 1
fi

artifacts=()
while IFS= read -r artifact; do
    if [[ -n "${artifact}" ]]; then
        artifacts+=("${artifact}")
    fi
done <<< "${ARTIFACT_PATH}"

if (( ${#artifacts[@]} == 0 )); then
    printf 'notarize: no artifacts matched the notarize pattern\n' >&2
    exit 1
fi

"${SWIFT_MK_BIN}" notarize "${artifacts[@]}"
