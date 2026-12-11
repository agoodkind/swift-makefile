#!/usr/bin/env bash
set -euo pipefail

# Expands a release artifact glob pattern inside DIST_DIR and writes the
# matched relative paths to GITHUB_OUTPUT.
#
# Purpose:
#   Resolves NOTARIZE_PATTERN once after `make release-build` so downstream
#   notarization, stapling, and build-provenance attestation steps operate on
#   the exact same artifact list.
#
# Caller:
#   .github/workflows/_release.yml (step "Resolve release artifacts")
#
# Required environment variables:
#   DIST_DIR          Directory containing built release artifacts (e.g., dist).
#   NOTARIZE_PATTERN  Whitespace-separated glob patterns relative to DIST_DIR
#                     (e.g., "*.dmg").
#   GITHUB_OUTPUT     Path to the GitHub Actions step output file.
#
# Outputs written to GITHUB_OUTPUT:
#   list   Multiline output containing one `<DIST_DIR>/<filename>` entry per
#          existing matched file.

readonly DIST_DIR="${DIST_DIR:?DIST_DIR is required}"
readonly NOTARIZE_PATTERN="${NOTARIZE_PATTERN:?NOTARIZE_PATTERN is required}"
readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

cd "${DIST_DIR}"

printf 'list<<ARTIFACTS_EOF\n' >> "${OUTPUT_FILE}"

# Expand the caller-supplied whitespace-separated glob pattern in DIST_DIR.
# shellcheck disable=SC2086
for artifact in ${NOTARIZE_PATTERN}; do
    if [[ -e "${artifact}" ]]; then
        printf '%s/%s\n' "${DIST_DIR}" "${artifact}" >> "${OUTPUT_FILE}"
    fi
done

printf 'ARTIFACTS_EOF\n' >> "${OUTPUT_FILE}"
