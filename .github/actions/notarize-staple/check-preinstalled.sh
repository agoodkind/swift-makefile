#!/usr/bin/env bash
set -euo pipefail

# Checks whether an executable `swift-mk` binary is already provisioned in the
# current job environment.
#
# Purpose:
#   Allows `.github/actions/notarize-staple/action.yml` to reuse the verified
#   `SWIFT_MK_BIN` prepared by `setup-build-env` and skip checking out,
#   downloading, or compiling `swift-mk` a second time.
#
# Caller:
#   .github/actions/notarize-staple/action.yml
#
# Required environment variables:
#   GITHUB_OUTPUT   Path to the GitHub Actions step output file.
#
# Optional environment variables:
#   SWIFT_MK_BIN    Path to an existing `swift-mk` executable.
#
# Outputs written to GITHUB_OUTPUT:
#   bin=<path>      Set to SWIFT_MK_BIN when present and executable.
#   bin=            Empty when SWIFT_MK_BIN is unset or not executable.

readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

resolved_bin=""
if [[ -n "${SWIFT_MK_BIN:-}" ]]; then
    if [[ -x "${SWIFT_MK_BIN}" ]]; then
        resolved_bin="${SWIFT_MK_BIN}"
    fi
fi

printf 'bin=%s\n' "${resolved_bin}" >> "${OUTPUT_FILE}"
