#!/usr/bin/env bash
set -euo pipefail

readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

if [[ -n "${SWIFT_MK_BIN:-}" && -x "${SWIFT_MK_BIN}" ]]; then
    printf 'bin=%s\n' "${SWIFT_MK_BIN}" >> "${OUTPUT_FILE}"
else
    printf 'bin=\n' >> "${OUTPUT_FILE}"
fi
