#!/usr/bin/env bash
set -euo pipefail

# Runs `swift-mk notarize` on the newline-separated artifacts in ARTIFACT_PATH
# using the already-provisioned SWIFT_MK_BIN.

readonly ARTIFACT_PATH="${ARTIFACT_PATH:?ARTIFACT_PATH is required}"

if [[ -z "${SWIFT_MK_BIN:-}" || ! -x "${SWIFT_MK_BIN}" ]]; then
    printf 'notarize: SWIFT_MK_BIN is not an executable engine; setup-build-env did not run\n' >&2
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
