#!/usr/bin/env bash
set -euo pipefail

# Resolves the commit SHA of the checked-out `swift-makefile` engine source.
#
# Purpose:
#   Provides a deterministic revision string used by
#   `.github/actions/notarize-staple/action.yml` to key the binary cache and
#   request the matching prebuilt engine release archive.
#
# Caller:
#   .github/actions/notarize-staple/action.yml
#
# Required environment variables:
#   GITHUB_OUTPUT   Path to the GitHub Actions step output file.
#
# Expected filesystem state:
#   .swift-mk-notarize-src   Git checkout of `agoodkind/swift-makefile`.
#
# Outputs written to GITHUB_OUTPUT:
#   rev=<commit-sha>   Full 40-character HEAD commit SHA of the engine checkout.

readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
readonly SOURCE_DIR=".swift-mk-notarize-src"

revision="$(git -C "${SOURCE_DIR}" rev-parse HEAD)"
printf 'rev=%s\n' "${revision}" >> "${OUTPUT_FILE}"
