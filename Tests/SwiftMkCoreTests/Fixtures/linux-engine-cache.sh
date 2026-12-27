#!/usr/bin/env bash
set -euo pipefail

REPOSITORY="$1"
export HOME="${2:?Provide an isolated home directory}"
export GITHUB_OUTPUT="${HOME}/output"
export GITHUB_ENV="${HOME}/env"
export SWIFT_MK_ASSET=swift-mk-linux-fixture
export SWIFT_MK_CACHE_HIT=false
export SWIFT_MK_SRC="${HOME}"
PROVIDER="${REPOSITORY}/.github/actions/setup-linux-swift-mk/provide-swift-mk.sh"
TOOLCHAIN="${HOME}/.swift-mk-ci-toolchain"

run_provider() (
    # shellcheck source=.github/actions/setup-linux-swift-mk/provide-swift-mk.sh
    source "${PROVIDER}" "$1"
)

curl() {
    printf '%s' "${RESPONSE}"
}

# Only a missing asset can request a source build.
RESPONSE=500
if run_provider fetch; then
    exit 1
fi
[[ ! -s "${GITHUB_OUTPUT}" && ! -s "${GITHUB_ENV}" ]]
RESPONSE=404
run_provider fetch
[[ "$(<"${GITHUB_OUTPUT}")" == "build=true" && ! -s "${GITHUB_ENV}" ]]

# The action restores SwiftPM intermediates between these two invocations.
mkdir -p "${TOOLCHAIN}/swift-mk-build" "${HOME}/scripts"
touch "${TOOLCHAIN}/swift-mk-build/restored"
cp "${REPOSITORY}/Tests/SwiftMkCoreTests/Fixtures/linux-engine-build.sh" "${HOME}/scripts/swift-mk-build.sh"
run_provider build
[[ "$(<"${GITHUB_ENV}")" == "SWIFT_MK_BIN=${TOOLCHAIN}/swift-mk" ]]

rm "${GITHUB_OUTPUT}" "${GITHUB_ENV}"
SWIFT_MK_CACHE_HIT=true
run_provider fetch
[[ ! -e "${GITHUB_OUTPUT}" ]]
[[ "$(<"${GITHUB_ENV}")" == "SWIFT_MK_BIN=${TOOLCHAIN}/swift-mk" ]]
