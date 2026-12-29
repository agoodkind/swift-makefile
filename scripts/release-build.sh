#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=scripts/release-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-common.sh"

validate_build() {
    if [[ "$OSTYPE" != darwin* ]]; then
        die "Use macOS for signing and disk image creation."
    fi
    validate_tag "$TAG"
    if [[ ! "$ARTIFACT" =~ ^[A-Za-z0-9._-]+$ ]]; then
        die "Set ARTIFACT_VERSION to a valid artifact version."
    fi
}

main() {
    local root
    local -a package_args=(
        release-package
        --tag "$TAG"
        --dist-dir "$DIST"
        --signing-engine "$ENGINE"
    )
    root=$(capture dirname "${BASH_SOURCE[0]}")
    cd "$root/.."
    validate_build
    mkdir -p "$DIST"

    git archive --format tar.gz --output "$DIST/${ASSETS[0]}" HEAD
    bash scripts/test-scaffold.sh "$ENGINE"
    "$ENGINE" "${package_args[@]}"

    # The notarization step refreshes only the files in this list.
    bash scripts/release-checksums.sh write "$DIST" "${ASSETS[@]}"
    printf 'release-build: built %s and %s in %s for tag %s.\n' "${ASSETS[*]}" "$CHECKSUMS_FILE" "$DIST" "$TAG"
}

readonly ENGINE="${SWIFT_MK_BIN:?Run make release-build with the provisioned swift-mk binary.}"
readonly DIST="${SWIFT_MK_DIST_DIR:-dist}"
readonly TAG="${RELEASE_TAG:-dev}"
readonly ARTIFACT="${ARTIFACT_VERSION:-${TAG//+/-}}"
ASSETS=(
    "swift-makefile-$ARTIFACT.tar.gz"
    swift-mk-maint_darwin_arm64.dmg
    swift-mk-engine_darwin_arm64.dmg
)
main
