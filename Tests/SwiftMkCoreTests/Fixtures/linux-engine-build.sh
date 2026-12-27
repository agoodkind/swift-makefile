#!/usr/bin/env bash
set -euo pipefail

[[ "$1" == "resolve" ]]
[[ -f "${SWIFT_MK_BIN%/*}/swift-mk-build/restored" ]]
cp /usr/bin/true "${SWIFT_MK_BIN}"
