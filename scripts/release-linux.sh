#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "release-linux: command at line %d exited %d\n" "$LINENO" "$?" >&2' ERR

: "${RELEASE_TAG:?Set RELEASE_TAG to the resolved release tag.}"
: "${RELEASE_SOURCE_SHA:?Set RELEASE_SOURCE_SHA to the resolved commit.}"
: "${RUNNER_TEMP:?Set RUNNER_TEMP to the runner temporary directory.}"
ASSET=swift-mk_linux_amd64.tar.gz
VERSION_FILE=Sources/SwiftMkMaintCore/ReleaseVersion.swift

die() {
    printf 'release-linux: %s\n' "$1" >&2
    exit 1
}

capture() {
    local output status
    if output=$("$@"); then
        printf '%s' "$output"
    else
        status=$?
        printf 'release-linux: %s exited %d\n%s\n' "$1" "$status" "$output" >&2
        return "$status"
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
    tar -czf "$RUNNER_TEMP/linux-dist/$ASSET" -C .make swift-mk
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

check_archive() {
    local archive="$1" directory version binary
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
    printf 'release-linux: %s verified for %s\n' "$archive" "$RELEASE_SOURCE_SHA"
    if [[ "$2" == publish ]]; then
        : "${GITHUB_ENV:?Set GITHUB_ENV to the Actions environment file.}"
        printf 'SWIFT_MK_BIN=%s\n' "$binary" >> "$GITHUB_ENV"
    else
        rm -rf "$directory"
    fi
}

PLATFORM=$(capture uname -sm)
if [[ "$PLATFORM" != "Linux x86_64" ]]; then
    die "Run this command on Linux x86_64."
fi
if [[ ! "$RELEASE_TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
    die "Invalid release tag."
fi
COMMIT=$(capture git rev-parse HEAD)
if [[ "$COMMIT" != "$RELEASE_SOURCE_SHA" ]]; then
    die "Checked out $COMMIT. Expected $RELEASE_SOURCE_SHA."
fi
case "${1:-}" in
    build)
        build_linux
        check_archive "$RUNNER_TEMP/linux-dist/$ASSET" build
        ;;
    publish)
        : "${DIST_DIR:?Set DIST_DIR to the verified distribution directory.}"
        grep -E "^[a-fA-F0-9]{64} [ *]swift-mk_linux_amd64[.]tar[.]gz$" "$DIST_DIR/checksums.txt"
        check_archive "$DIST_DIR/$ASSET" publish
        ;;
    *)
        die "Use release-linux.sh build or release-linux.sh publish."
        ;;
esac
