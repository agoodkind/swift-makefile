#!/usr/bin/env bash
set -euo pipefail

readonly OUTPUT_FILE="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
readonly SOURCE_DIR=".swift-mk-notarize-src"

revision="$(git -C "${SOURCE_DIR}" rev-parse HEAD)"
printf 'rev=%s\n' "${revision}" >> "${OUTPUT_FILE}"
