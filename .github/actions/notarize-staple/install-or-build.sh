#!/usr/bin/env bash
set -euo pipefail

readonly ENGINE_REV="${ENGINE_REV:?ENGINE_REV is required}"
readonly BIN_PATH="${PWD}/.swift-mk-notarize-bin/swift-mk"
readonly BUILD_SCRIPT="${PWD}/.swift-mk-notarize-src/scripts/swift-mk-build.sh"

verify_cached_binary() {
    local probe_rc

    if [[ ! -x "${BIN_PATH}" ]]; then
        return 1
    fi

    if [[ -f "${BIN_PATH}.release-tag" ]]; then
        if SWIFT_MK_BIN="${BIN_PATH}" bash "${BUILD_SCRIPT}" verify-release-bin; then
            return 0
        fi
        return 1
    fi

    # Optional quarantine/signature cleanup for locally restored cache entries.
    xattr -c "${BIN_PATH}" 2>/dev/null || true
    codesign --force --sign - "${BIN_PATH}" >/dev/null 2>&1 || true

    probe_rc=0
    "${BIN_PATH}" --help >/dev/null 2>&1 || probe_rc=$?
    if [[ "${probe_rc}" -eq 0 ]]; then
        return 0
    fi

    return 1
}

main() {
    if verify_cached_binary; then
        exit 0
    fi

    if [[ -e "${BIN_PATH}" ]]; then
        printf 'notarize-staple: cached swift-mk failed to launch; reinstalling\n' >&2
        rm -rf .swift-mk-notarize-bin
    fi

    if SWIFT_MK_BIN="${BIN_PATH}" bash "${BUILD_SCRIPT}" install-ci-release "${ENGINE_REV}"; then
        exit 0
    fi

    printf 'notarize-staple: prebuilt engine unavailable for %s; building from source\n' "${ENGINE_REV}" >&2
    SWIFT_MK_BUILD_REPO="${PWD}/.swift-mk-notarize-src" \
        SWIFT_MK_BIN="${BIN_PATH}" \
        bash "${BUILD_SCRIPT}" resolve
}

main "$@"
