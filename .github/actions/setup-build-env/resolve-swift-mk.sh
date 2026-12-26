#!/usr/bin/env bash
set -euo pipefail

# Resolves or builds swift-mk, shares pool binaries, and runs `swift-mk cache plan`.
# Caller: .github/actions/setup-build-env/action.yml ("Build swift-mk and compute cache plan").
# Required env: SWIFT_MK_SRC, SWIFT_MK_SRC_HASH, GITHUB_ENV, RUNNER_TEMP.
# Optional env: SWIFT_MK_POOL, SWIFT_MK_POOL_CACHE_ROOT, SWIFT_MK_BUILD_SCRATCH_PATH,
#   TOOLCHAIN_CACHE_HIT, GITHUB_REPOSITORY, GITHUB_ACTION_REPOSITORY, GITHUB_ACTION_REF.
# Exports SWIFT_MK_BIN and SWIFT_MK_BIN_VERIFIED=1 to GITHUB_ENV, plus TAR_OPTIONS on
#   hosted runners; exits nonzero on failure.

readonly SWIFT_MK_SRC="${SWIFT_MK_SRC:?SWIFT_MK_SRC is required}"
readonly SWIFT_MK_SRC_HASH="${SWIFT_MK_SRC_HASH:?SWIFT_MK_SRC_HASH is required}"
readonly ENV_FILE="${GITHUB_ENV:?GITHUB_ENV is required}"
readonly BUILD_SCRIPT="${SWIFT_MK_SRC}/scripts/swift-mk-build.sh"
readonly POOL_CACHE_ROOT="${SWIFT_MK_POOL_CACHE_ROOT:-}"
readonly POOL_TOOLCHAIN_ROOT="${POOL_CACHE_ROOT}/swift-mk-ci-toolchain"
readonly POOL_ENTRY_DIR="${POOL_TOOLCHAIN_ROOT}/${SWIFT_MK_SRC_HASH}"
readonly IS_POOL="${SWIFT_MK_POOL:-}"

export SWIFT_MK_BUILD_SCRATCH_PATH="${SWIFT_MK_BUILD_SCRATCH_PATH:-${RUNNER_TEMP:?}/swift-mk-build}"

if [[ "${IS_POOL}" == "1" ]]; then
    BIN_DIR="${HOME}/.swift-mk-ci-toolchain/${SWIFT_MK_SRC_HASH}"
else
    BIN_DIR="${HOME}/.swift-mk-ci-toolchain"
fi
readonly BIN_DIR
readonly BIN_PATH="${BIN_DIR}/swift-mk"

probe_bin() {
    "${BIN_PATH}" --help >/dev/null 2>&1
}

copy_bin_entry() {
    local src_dir="$1"
    local dst_dir="$2"
    local bundle_path bundle_name

    if ! cp "${src_dir}/swift-mk" "${dst_dir}/swift-mk"; then
        return 1
    fi
    chmod +x "${dst_dir}/swift-mk"
    shopt -s nullglob
    for bundle_path in "${src_dir}"/*.bundle; do
        bundle_name="$(basename "${bundle_path}")"
        rm -rf "${dst_dir:?}/${bundle_name}"
        cp -R "${bundle_path}" "${dst_dir}/${bundle_name}"
    done
    shopt -u nullglob
    if [[ -f "${src_dir}/swift-mk.key" ]]; then
        cp "${src_dir}/swift-mk.key" "${dst_dir}/swift-mk.key"
    fi
}

try_verify_release() {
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
    SWIFT_MK_BIN="${BIN_PATH}" SWIFT_MK_BUILD_REPO="${SWIFT_MK_SRC}" bash "${BUILD_SCRIPT}" resolve
}

try_restore_from_pool_cache() {
    if [[ -z "${POOL_CACHE_ROOT}" || ! -f "${POOL_ENTRY_DIR}/swift-mk" ]]; then
        return 1
    fi
    mkdir -p "${BIN_DIR}"
    if ! copy_bin_entry "${POOL_ENTRY_DIR}" "${BIN_DIR}"; then
        return 1
    fi
    rm -f "${BIN_PATH}.release-tag"
    # Clearing xattrs and ad-hoc signing are best effort on copied arm64 binaries.
    xattr -c "${BIN_PATH}" 2>/dev/null || true
    codesign --force --sign - "${BIN_PATH}" >/dev/null 2>&1 || true
    if probe_bin; then
        printf 'swift-mk: restored shared pool binary for %s\n' "${SWIFT_MK_SRC_HASH}"
        return 0
    fi
    printf 'swift-mk: shared pool binary for %s failed launch probe; rebuilding\n' "${SWIFT_MK_SRC_HASH}"
    rm -f "${BIN_PATH}" "${BIN_PATH}.key" "${BIN_PATH}.release-tag"
    return 1
}

publish_to_pool_cache() {
    local stage_dir=""
    local lock_dir="${POOL_TOOLCHAIN_ROOT}/.${SWIFT_MK_SRC_HASH}.lock"

    if [[ -z "${POOL_CACHE_ROOT}" || -e "${POOL_ENTRY_DIR}" ]]; then
        return 0
    fi
    if ! mkdir -p "${POOL_TOOLCHAIN_ROOT}" 2>/dev/null; then
        return 0
    fi
    if ! stage_dir="$(mktemp -d "${POOL_TOOLCHAIN_ROOT}/.stage-${SWIFT_MK_SRC_HASH}.XXXXXXXX" 2>/dev/null)"; then
        return 0
    fi
    if copy_bin_entry "${BIN_DIR}" "${stage_dir}"; then
        if mkdir "${lock_dir}" 2>/dev/null; then
            if [[ ! -e "${POOL_ENTRY_DIR}" ]]; then
                # Publishing races with another VM; an existing entry wins.
                mv "${stage_dir}" "${POOL_ENTRY_DIR}" 2>/dev/null || true
            fi
            # Lock cleanup is best effort.
            rmdir "${lock_dir}" 2>/dev/null || true
        fi
    fi
    rm -rf "${stage_dir}"
}

resolve_hosted() {
    if [[ "${TOOLCHAIN_CACHE_HIT:-}" == "true" && -x "${BIN_PATH}" ]]; then
        rm -rf "${HOME}/.swift-mk-ci-toolchain/swift-mk-build"
        if try_verify_release; then
            return 0
        fi
        if [[ ! -f "${BIN_PATH}.release-tag" ]]; then
            build_from_source
            if probe_bin; then
                return 0
            fi
            printf 'cached swift-mk failed to launch; rebuilding\n'
        fi
    fi
    rm -rf "${HOME}/.swift-mk-ci-toolchain"
    if ! try_install_ci_release; then
        build_from_source
    fi
}

resolve_pool() {
    if try_restore_from_pool_cache || try_install_ci_release; then
        return 0
    fi
    build_from_source
    if ! probe_bin; then
        printf 'pooled swift-mk failed to launch; rebuilding\n'
        rm -f "${BIN_PATH}"
        build_from_source
        if ! probe_bin; then
            return 0
        fi
    fi
    publish_to_pool_cache
}

main() {
    if [[ "${IS_POOL}" == "1" ]]; then
        resolve_pool
    else
        resolve_hosted
        # CAS store files are sparse. actions/cache runs GNU tar, which writes their
        # empty regions as zeros unless TAR_OPTIONS adds --sparse.
        printf 'TAR_OPTIONS=--sparse\n' >> "${ENV_FILE}"
    fi
    "${BIN_PATH}" cache plan
    printf 'SWIFT_MK_BIN=%s\n' "${BIN_PATH}" >> "${ENV_FILE}"
    printf 'SWIFT_MK_BIN_VERIFIED=1\n' >> "${ENV_FILE}"
}

main "$@"
