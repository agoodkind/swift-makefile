#!/usr/bin/env bash
# A missing release asset requests a source build after the action restores
# SwiftPM intermediates. Other download failures stop the job.
set -euo pipefail

readonly RELEASE_BASE="https://github.com/agoodkind/swift-makefile/releases/download/linux-swift-mk"
readonly TOOLCHAIN_DIR="${HOME}/.swift-mk-ci-toolchain"
readonly BINARY_PATH="${TOOLCHAIN_DIR}/swift-mk"
readonly CONNECT_TIMEOUT_SECONDS=15
readonly BINARY_MAX_SECONDS=300
readonly CHECKSUM_MAX_SECONDS=60

announce_binary() {
    if [[ ! -x "${BINARY_PATH}" ]]; then
        printf 'setup-linux-swift-mk: missing executable at %s\n' "${BINARY_PATH}" >&2
        exit 1
    fi
    printf 'SWIFT_MK_BIN=%s\n' "${BINARY_PATH}" >> "${GITHUB_ENV}"
}

if [[ "${1:?Specify fetch or build}" == "build" ]]; then
    echo "setup-linux-swift-mk: building swift-mk from source"
    SWIFT_MK_BIN="${BINARY_PATH}" SWIFT_MK_BUILD_REPO="${SWIFT_MK_SRC:?SWIFT_MK_SRC is required}" \
        bash "${SWIFT_MK_SRC}/scripts/swift-mk-build.sh" resolve
    announce_binary
    exit 0
fi
if [[ "$1" != "fetch" ]]; then
    echo "setup-linux-swift-mk: specify fetch or build" >&2
    exit 1
fi

asset="${SWIFT_MK_ASSET:?SWIFT_MK_ASSET is required}"
if [[ "${SWIFT_MK_CACHE_HIT:-false}" == "true" ]]; then
    if [[ -x "${BINARY_PATH}" ]]; then
        echo "setup-linux-swift-mk: cache hit; using ${BINARY_PATH}"
        announce_binary
        exit 0
    fi
    echo "setup-linux-swift-mk: cache reported a hit but ${BINARY_PATH} is missing; re-fetching" >&2
fi
echo "setup-linux-swift-mk: cache miss"
mkdir -p "${TOOLCHAIN_DIR}"
rm -f "${BINARY_PATH}" "${BINARY_PATH}.key"

# The Swift container needs curl to fetch the published binary.
if ! command -v curl >/dev/null 2>&1; then
    echo "setup-linux-swift-mk: installing curl"
    apt-get update
    apt-get install -y --no-install-recommends curl
fi

# `-w '%{http_code}'` captures the status without `-f`, so an HTTP error still returns 0 and the
# code is inspected below; a transport failure makes curl itself exit non-zero and `set -e` fails
# the step.
echo "setup-linux-swift-mk: downloading ${asset}"
binary_status=$(curl -sS -L \
    --connect-timeout "${CONNECT_TIMEOUT_SECONDS}" --max-time "${BINARY_MAX_SECONDS}" \
    -o "${TOOLCHAIN_DIR}/${asset}" -w '%{http_code}' "${RELEASE_BASE}/${asset}")
echo "setup-linux-swift-mk: HTTP ${binary_status} for ${asset}"

if [[ "${binary_status}" == "404" ]]; then
    echo "setup-linux-swift-mk: no published binary for this engine source yet"
    printf 'build=true\n' >> "${GITHUB_OUTPUT}"
    exit 0
fi
if [[ "${binary_status}" != "200" ]]; then
    echo "setup-linux-swift-mk: unexpected HTTP ${binary_status} downloading ${asset}" >&2
    exit 1
fi

echo "setup-linux-swift-mk: downloading checksum"
checksum_status=$(curl -sS -L \
    --connect-timeout "${CONNECT_TIMEOUT_SECONDS}" --max-time "${CHECKSUM_MAX_SECONDS}" \
    -o "${TOOLCHAIN_DIR}/${asset}.sha256" -w '%{http_code}' "${RELEASE_BASE}/${asset}.sha256")
if [[ "${checksum_status}" != "200" ]]; then
    echo "setup-linux-swift-mk: checksum missing (HTTP ${checksum_status}) for a present binary" >&2
    exit 1
fi

echo "setup-linux-swift-mk: verifying checksum"
( cd "${TOOLCHAIN_DIR}" && shasum -a 256 -c "${asset}.sha256" )
mv "${TOOLCHAIN_DIR}/${asset}" "${BINARY_PATH}"
chmod +x "${BINARY_PATH}"
rm -f "${TOOLCHAIN_DIR}/${asset}.sha256"
echo "setup-linux-swift-mk: using downloaded ${BINARY_PATH}"
announce_binary
