#!/usr/bin/env bash
set -euo pipefail

# Resolves or builds the swift-mk engine binary and computes the CI cache plan.
#
# Purpose:
#   Provisions a runnable swift-mk binary for setup-build-env on both
#   self-hosted Tart pool VMs and GitHub-hosted macOS runners, keeps SwiftPM
#   build intermediates outside the cached ~/.swift-mk-ci-toolchain directory,
#   shares built pool binaries across VMs through the shared pool cache mount,
#   and runs `swift-mk cache plan`.
#
# Caller:
#   .github/actions/setup-build-env/action.yml (step "Build swift-mk and compute cache plan")
#
# Required environment variables:
#   SWIFT_MK_SRC       Path to the swift-makefile checkout containing Sources and scripts.
#   SWIFT_MK_SRC_HASH  Content and toolchain hash identifying the engine binary.
#   GITHUB_ENV         Path to the GitHub Actions environment file.
#
# Optional environment variables:
#   SWIFT_MK_POOL               Set to "1" on self-hosted pool VMs.
#   SWIFT_MK_POOL_CACHE_ROOT    Shared pool cache mount root (default: /Volumes/My Shared Files/cache).
#   SWIFT_MK_BUILD_SCRATCH_PATH Override for the SwiftPM scratch directory
#                               (default: "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/swift-mk-build").
#   TOOLCHAIN_CACHE_HIT         "true" when actions/cache restored ~/.swift-mk-ci-toolchain.
#   GITHUB_REPOSITORY           Repository slug in owner/name format.
#   GITHUB_ACTION_REPOSITORY    Action repository slug (default: agoodkind/swift-makefile).
#   GITHUB_ACTION_REF           Action ref (default: main).
#   RUNNER_TEMP                 GitHub Actions runner temporary directory.
#   TMPDIR                      Fallback temporary directory.
#
# Outputs written to GITHUB_ENV:
#   SWIFT_MK_BIN           Resolved path to the verified swift-mk executable.
#   SWIFT_MK_BIN_VERIFIED  Set to "1" after the binary is verified runnable.
#
# Exit codes:
#   0   The swift-mk binary is ready and `swift-mk cache plan` succeeded.
#   1   Required input is missing, the build failed, or `swift-mk cache plan` failed.

readonly SWIFT_MK_SRC="${SWIFT_MK_SRC:?SWIFT_MK_SRC is required}"
readonly SWIFT_MK_SRC_HASH="${SWIFT_MK_SRC_HASH:?SWIFT_MK_SRC_HASH is required}"
readonly ENV_FILE="${GITHUB_ENV:?GITHUB_ENV is required}"
readonly BUILD_SCRIPT="${SWIFT_MK_SRC}/scripts/swift-mk-build.sh"
readonly POOL_CACHE_ROOT="${SWIFT_MK_POOL_CACHE_ROOT:-/Volumes/My Shared Files/cache}"
readonly POOL_TOOLCHAIN_ROOT="${POOL_CACHE_ROOT}/swift-mk-ci-toolchain"
readonly POOL_ENTRY_DIR="${POOL_TOOLCHAIN_ROOT}/${SWIFT_MK_SRC_HASH}"
readonly IS_POOL="${SWIFT_MK_POOL:-}"

if [[ -z "${SWIFT_MK_BUILD_SCRATCH_PATH:-}" ]]; then
    SCRATCH_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
    SWIFT_MK_BUILD_SCRATCH_PATH="${SCRATCH_ROOT}/swift-mk-build"
fi
export SWIFT_MK_BUILD_SCRATCH_PATH

if [[ "${IS_POOL}" == "1" ]]; then
    BIN_DIR="${HOME}/.swift-mk-ci-toolchain/${SWIFT_MK_SRC_HASH}"
else
    BIN_DIR="${HOME}/.swift-mk-ci-toolchain"
fi
readonly BIN_DIR
readonly BIN_PATH="${BIN_DIR}/swift-mk"

resign_bin() {
    if command -v xattr >/dev/null 2>&1; then
        # Clearing extended attributes is best effort when the filesystem omits them.
        xattr -c "${BIN_PATH}" 2>/dev/null || true
    fi
    if command -v codesign >/dev/null 2>&1; then
        # Ad-hoc re-signing is best effort for copied arm64 binaries on macOS.
        codesign --force --sign - "${BIN_PATH}" >/dev/null 2>&1 || true
    fi
}

probe_bin() {
    "${BIN_PATH}" --help >/dev/null 2>&1
}

copy_resource_bundles() {
    local source_dir="$1"
    local dest_dir="$2"
    local bundle_path
    local bundle_name

    shopt -s nullglob
    for bundle_path in "${source_dir}"/*.bundle; do
        bundle_name="$(basename "${bundle_path}")"
        if [[ -z "${bundle_name}" ]]; then
            continue
        fi
        rm -rf "${dest_dir:?}/${bundle_name}"
        cp -R "${bundle_path}" "${dest_dir}/${bundle_name}"
    done
    shopt -u nullglob
}

try_verify_release() {
    if [[ ! -x "${BIN_PATH}" ]]; then
        return 1
    fi
    if [[ ! -f "${BIN_PATH}.release-tag" ]]; then
        return 1
    fi
    SWIFT_MK_BIN="${BIN_PATH}" bash "${BUILD_SCRIPT}" verify-release-bin
}

try_install_ci_release() {
    if [[ "${GITHUB_REPOSITORY:-}" == "agoodkind/swift-makefile" ]]; then
        return 1
    fi
    SWIFT_MK_BIN="${BIN_PATH}" \
        SWIFT_MK_API_REPO="${GITHUB_ACTION_REPOSITORY:-agoodkind/swift-makefile}" \
        SWIFT_MK_ACTION_REF="${GITHUB_ACTION_REF:-main}" \
        bash "${BUILD_SCRIPT}" install-ci-release
}

build_from_source() {
    mkdir -p "${BIN_DIR}"
    SWIFT_MK_BIN="${BIN_PATH}" \
        SWIFT_MK_BUILD_REPO="${SWIFT_MK_SRC}" \
        bash "${BUILD_SCRIPT}" resolve
    resign_bin
}

try_restore_from_pool_cache() {
    local shared_bin="${POOL_ENTRY_DIR}/swift-mk"

    if [[ ! -f "${shared_bin}" ]]; then
        return 1
    fi

    mkdir -p "${BIN_DIR}"
    if ! cp "${shared_bin}" "${BIN_PATH}"; then
        return 1
    fi
    chmod +x "${BIN_PATH}"
    copy_resource_bundles "${POOL_ENTRY_DIR}" "${BIN_DIR}"
    if [[ -f "${shared_bin}.key" ]]; then
        cp "${shared_bin}.key" "${BIN_PATH}.key"
    fi
    resign_bin

    if probe_bin; then
        printf 'swift-mk: restored shared pool binary for %s\n' "${SWIFT_MK_SRC_HASH}"
        return 0
    fi

    printf 'swift-mk: shared pool binary for %s failed launch probe; rebuilding\n' "${SWIFT_MK_SRC_HASH}"
    rm -f "${BIN_PATH}" "${BIN_PATH}.key"
    return 1
}

publish_to_pool_cache() {
    local stage_dir=""
    local lock_dir="${POOL_TOOLCHAIN_ROOT}/.${SWIFT_MK_SRC_HASH}.lock"

    if [[ ! -d "${POOL_CACHE_ROOT}" ]]; then
        return 0
    fi
    if [[ -e "${POOL_ENTRY_DIR}" ]]; then
        return 0
    fi
    if ! mkdir -p "${POOL_TOOLCHAIN_ROOT}" 2>/dev/null; then
        return 0
    fi
    if ! stage_dir="$(mktemp -d "${POOL_TOOLCHAIN_ROOT}/.stage-${SWIFT_MK_SRC_HASH}.XXXXXXXX" 2>/dev/null)"; then
        return 0
    fi

    if ! cp "${BIN_PATH}" "${stage_dir}/swift-mk"; then
        rm -rf "${stage_dir}"
        return 0
    fi
    chmod +x "${stage_dir}/swift-mk"
    copy_resource_bundles "${BIN_DIR}" "${stage_dir}"
    if [[ -f "${BIN_PATH}.key" ]]; then
        cp "${BIN_PATH}.key" "${stage_dir}/swift-mk.key"
    fi

    if mkdir "${lock_dir}" 2>/dev/null; then
        if [[ ! -e "${POOL_ENTRY_DIR}" ]]; then
            # Ignore a race if another VM published this entry concurrently.
            mv "${stage_dir}" "${POOL_ENTRY_DIR}" 2>/dev/null || true
        fi
        # Lock cleanup is best effort.
        rmdir "${lock_dir}" 2>/dev/null || true
    fi

    if [[ -d "${stage_dir}" ]]; then
        rm -rf "${stage_dir}"
    fi
}

resolve_hosted() {
    if [[ "${TOOLCHAIN_CACHE_HIT:-}" == "true" ]]; then
        if [[ -x "${BIN_PATH}" ]]; then
            rm -rf "${HOME}/.swift-mk-ci-toolchain/swift-mk-build"
            if [[ -f "${BIN_PATH}.release-tag" ]]; then
                if try_verify_release; then
                    return 0
                fi
            else
                build_from_source
                if probe_bin; then
                    return 0
                fi
                printf 'cached swift-mk failed to launch; rebuilding\n'
            fi
        fi
    fi

    rm -rf "${HOME}/.swift-mk-ci-toolchain"
    if try_install_ci_release; then
        return 0
    fi
    build_from_source
}

resolve_pool() {
    if try_verify_release; then
        return 0
    fi
    if try_install_ci_release; then
        return 0
    fi
    if try_restore_from_pool_cache; then
        return 0
    fi

    build_from_source
    if ! probe_bin; then
        printf 'pooled swift-mk failed to launch; rebuilding\n'
        rm -f "${BIN_PATH}"
        build_from_source
    fi
    if probe_bin; then
        publish_to_pool_cache
    fi
}

main() {
    if [[ "${IS_POOL}" == "1" ]]; then
        resolve_pool
    else
        resolve_hosted
    fi

    "${BIN_PATH}" cache plan

    printf 'SWIFT_MK_BIN=%s\n' "${BIN_PATH}" >> "${ENV_FILE}"
    printf 'SWIFT_MK_BIN_VERIFIED=1\n' >> "${ENV_FILE}"
}

main "$@"
