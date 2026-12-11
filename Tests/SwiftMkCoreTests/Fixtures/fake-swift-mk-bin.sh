#!/usr/bin/env bash
set -euo pipefail

# Minimal fake swift-mk executable used by toolchain build script tests.
#
# Purpose:
#   Satisfies `--help` probes and `cache plan` invocations without compiling the
#   real swift-mk package during shell script unit tests.
#
# Caller:
#   Tests/SwiftMkCoreTests/Fixtures/fake-swift-build.sh
#
# Optional environment variables:
#   FAKE_SWIFT_MK_LOG  If set, appends each invocation's arguments to this file.
#
# Exit codes:
#   0   Always succeeds for `--help` and `cache plan`.
#   2   Unknown subcommand.

if [[ -n "${FAKE_SWIFT_MK_LOG:-}" ]]; then
    printf '%s\n' "$*" >> "${FAKE_SWIFT_MK_LOG}"
fi

case "${1:-}" in
    --help)
        printf 'fake swift-mk help\n'
        exit 0
        ;;
    cache)
        printf 'fake swift-mk cache plan\n'
        exit 0
        ;;
    *)
        printf 'fake-swift-mk-bin: unexpected args: %s\n' "$*" >&2
        exit 2
        ;;
esac
