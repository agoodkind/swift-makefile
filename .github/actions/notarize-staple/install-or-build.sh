#!/usr/bin/env bash
set -euo pipefail

# Provisions the `swift-mk` engine binary for standalone notarization runs.
#
# Purpose:
#   Runs when `.github/actions/notarize-staple/action.yml` does not find a
#   preinstalled `SWIFT_MK_BIN`. It avoids unnecessary Swift compilation by
#   checking three sources in order:
#     1. A verified binary restored from `actions/cache`.
#     2. The prebuilt release DMG matching ENGINE_REV via
#        `scripts/swift-mk-build.sh install-ci-release`.
#     3. A source build from `.swift-mk-notarize-src` as a final fallback.
#
# Caller:
#   .github/actions/notarize-staple/action.yml
#
# Required environment variables:
#   ENGINE_REV   Full commit SHA of `.swift-mk-notarize-src`.
#
# Expected filesystem state:
#   .swift-mk-notarize-src/scripts/swift-mk-build.sh
#
# Outputs / side effects:
#   Installs an executable binary at `.swift-mk-notarize-bin/swift-mk`.

readonly ENGINE_REV="${ENGINE_REV:?ENGINE_REV is required}"
readonly BIN_DIR="${PWD}/.swift-mk-notarize-bin"
readonly BIN_PATH="${BIN_DIR}/swift-mk"
readonly SOURCE_DIR="${PWD}/.swift-mk-notarize-src"
readonly BUILD_SCRIPT="${SOURCE_DIR}/scripts/swift-mk-build.sh"

verify_cached_binary() {
    local release_tag_file
    local probe_rc

    if [[ ! -x "${BIN_PATH}" ]]; then
        return 1
    fi

    release_tag_file="${BIN_PATH}.release-tag"
    if [[ -f "${release_tag_file}" ]]; then
        if SWIFT_MK_BIN="${BIN_PATH}" bash "${BUILD_SCRIPT}" verify-release-bin; then
            return 0
        fi
        return 1
    fi

    # Optional quarantine cleanup and ad-hoc re-sign for restored source builds.
    xattr -c "${BIN_PATH}" 2>/dev/null || true
    codesign --force --sign - "${BIN_PATH}" >/dev/null 2>&1 || true

    probe_rc=0
    if ! "${BIN_PATH}" --help >/dev/null 2>&1; then
        probe_rc=$?
    fi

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
        rm -rf "${BIN_DIR}"
    fi

    if SWIFT_MK_BIN="${BIN_PATH}" bash "${BUILD_SCRIPT}" install-ci-release "${ENGINE_REV}"; then
        exit 0
    fi

    printf 'notarize-staple: prebuilt engine unavailable for %s; building from source\n' \
        "${ENGINE_REV}" >&2
    SWIFT_MK_BUILD_REPO="${SOURCE_DIR}" \
        SWIFT_MK_BIN="${BIN_PATH}" \
        bash "${BUILD_SCRIPT}" resolve
}

main "$@"
