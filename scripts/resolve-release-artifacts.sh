#!/usr/bin/env bash
set -euo pipefail

# Expands NOTARIZE_PATTERN inside DIST_DIR and writes the newline-separated
# artifact paths to GITHUB_OUTPUT as `list`.

readonly DIST_DIR="${DIST_DIR:?DIST_DIR is required}"
readonly NOTARIZE_PATTERN="${NOTARIZE_PATTERN:?NOTARIZE_PATTERN is required}"
readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

cd "${DIST_DIR}"
{
    printf 'list<<ARTIFACTS_EOF\n'
    # shellcheck disable=SC2086
    for artifact in ${NOTARIZE_PATTERN}; do
        if [[ -e "${artifact}" ]]; then
            printf '%s/%s\n' "${DIST_DIR}" "${artifact}"
        fi
    done
    printf 'ARTIFACTS_EOF\n'
} >> "${OUTPUT_FILE}"
