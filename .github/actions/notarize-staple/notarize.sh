#!/usr/bin/env bash
set -euo pipefail

readonly ARTIFACT_PATH="${ARTIFACT_PATH:?ARTIFACT_PATH is required}"
readonly BIN_PATH="${RESOLVED_BIN:-${PWD}/.swift-mk-notarize-bin/swift-mk}"

if [[ ! -x "${BIN_PATH}" ]]; then
    printf 'notarize-staple: swift-mk binary is not executable at %s\n' "${BIN_PATH}" >&2
    exit 1
fi

artifacts=()
while IFS= read -r line; do
    for item in ${line}; do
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
