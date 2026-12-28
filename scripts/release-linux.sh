#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=scripts/release-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-common.sh"

readonly VERSION_FILE=Sources/SwiftMkMaintCore/ReleaseVersion.swift
: "${RELEASE_TAG:?Set RELEASE_TAG to the resolved release tag.}"
: "${RELEASE_SOURCE_SHA:?Set RELEASE_SOURCE_SHA to the resolved commit.}"
: "${RUNNER_TEMP:?Set RUNNER_TEMP to the runner temporary directory.}"

validate_source() {
    local platform commit
    platform=$(capture uname -sm)
    if [[ "$platform" != "Linux x86_64" ]]; then
        die "Run this command on Linux x86_64."
    fi
    validate_tag "$RELEASE_TAG"
    commit=$(capture git rev-parse HEAD)
    if [[ "$commit" != "$RELEASE_SOURCE_SHA" ]]; then
        die "Git checked out $commit. Expected $RELEASE_SOURCE_SHA."
    fi
}

build_linux() {
    local template stamped
    template=$(capture git show "HEAD:$VERSION_FILE")
    stamped=${template/\"dev\"/\"$RELEASE_TAG\"}
    if [[ "$template" == "$stamped" ]]; then
        die "The version declaration in $VERSION_FILE lacks the development marker."
    fi
    printf '%s\n' "$stamped" > "$VERSION_FILE"
    unset SWIFT_MK_BIN SWIFT_MK_FORCE_REFRESH _SWIFT_MK_PROVISIONED
    SWIFT_MK_DEV_DIR="$PWD" SWIFT_MK_BUILD_CONFIG=release bash scripts/swift-mk-bootstrap.sh
    mkdir -p "$RUNNER_TEMP/linux-dist"
    tar -czf "$RUNNER_TEMP/linux-dist/$LINUX_ASSET" -C .make swift-mk
}

verify_runtime() {
    local binary="$1" libraries
    libraries=$(capture ldd "$binary")
    if [[ "$libraries" == *libswift*.so* || "$libraries" == *"not found"* ]]; then
        printf '%s\n' "$libraries" >&2
        die "The Linux engine needs a shared Swift runtime or a missing library."
    fi
    if [[ "$libraries" == *libIndexStore.so* ]]; then
        die "Remove the Linux engine's dependency on libIndexStore.so."
    fi
    if [[ "$libraries" == *libxml2.so.2\ * ]]; then
        die "Link libxml2 statically for Ubuntu runners."
    fi
    "$binary" ci --help
}

verify_make() (
    local binary="$1" project="$2/project with spaces" output status
    mkdir -p "$project"
    cp Tests/SwiftMkCoreTests/Fixtures/stamp.mk "$project/Makefile"
    cd "$project"
    export SWIFT_MK_BIN="$binary"
    export MAKE_TEST_BYTES=$'\xff'
    "$binary" provision-bundle
    make help "SWIFT_MK_BIN=$binary"
    if output=$(make help "SWIFT_MK_BIN=$binary" REPLACEMENT=build 2>&1); then
        printf '%s\n' "$output"
        die "Make accepted a competing build recipe."
    else
        status=$?
        printf 'release-linux: conflicting recipe exited %d.\n%s\n' "$status" "$output" >&2
    fi
    if [[ "$output" != *"shared recipe for build"* ]]; then
        die "Make failed without identifying the conflicting recipe."
    fi
)

verify_archive() {
    local archive="$1" mode="$2" directory binary version
    directory=$(capture mktemp -d "$RUNNER_TEMP/release-linux.XXXXXXXX")
    binary="$directory/swift-mk"
    tar -xzf "$archive" -C "$directory" swift-mk
    if [[ ! -f "$binary" || -L "$binary" || ! -x "$binary" ]]; then
        die "$archive must contain an executable swift-mk."
    fi
    verify_runtime "$binary"
    version=$(capture "$binary" version)
    if [[ "$version" != "version: $RELEASE_TAG" ]]; then
        die "$archive reports $version. Expected version: $RELEASE_TAG."
    fi
    printf 'release-linux: verified %s for %s.\n' "$archive" "$RELEASE_SOURCE_SHA"
    verify_make "$binary" "$directory"
    if [[ "$mode" == publish ]]; then
        printf 'SWIFT_MK_BIN=%s\n' "$binary" >> "${GITHUB_ENV:?Set GITHUB_ENV to the Actions environment file.}"
    else
        rm -rf "$directory"
    fi
}

validate_source
case "${1:-}" in
    build)
        build_linux
        verify_archive "$RUNNER_TEMP/linux-dist/$LINUX_ASSET" build
        ;;
    publish)
        : "${DIST_DIR:?Set DIST_DIR to the verified distribution directory.}"
        require_linux_asset
        verify_archive "$DIST_DIR/$LINUX_ASSET" publish
        ;;
    *)
        die "Use release-linux.sh build or release-linux.sh publish."
        ;;
esac
