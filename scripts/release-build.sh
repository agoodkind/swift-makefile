#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "release-build: command at line %d exited %d\n" "$LINENO" "$?" >&2' ERR

cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ "$OSTYPE" != darwin* ]]; then
    printf 'release-build: use macOS for signing and disk image creation.\n' >&2
    exit 1
fi

dist="${SWIFT_MK_DIST_DIR:-dist}"
tag="${RELEASE_TAG:-dev}"
artifact_version="${ARTIFACT_VERSION:-${tag//+/-}}"
if [[ ! "$tag" =~ ^[A-Za-z0-9._+-]+$ ]]; then
    echo "release-build: RELEASE_TAG has unsafe characters (want [A-Za-z0-9._+-]): $tag" >&2
    exit 1
fi
if [[ ! "$artifact_version" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "release-build: ARTIFACT_VERSION has unsafe characters (want [A-Za-z0-9._-]): $artifact_version" >&2
    exit 1
fi
engine="${SWIFT_MK_BIN:?Run make release-build with the provisioned swift-mk binary.}"
assets=("swift-makefile-$artifact_version.tar.gz" "swift-mk-maint_darwin_arm64.dmg" "swift-mk-engine_darwin_arm64.dmg")
mkdir -p "$dist"

# Dry runs exercise the macOS packaging commands without publishing a release.
if [[ -n "${RELEASE_TRACK:-}" ]]; then
    linux_asset=swift-mk_linux_amd64.tar.gz
    cp "${RUNNER_TEMP:?Set RUNNER_TEMP to the runner temporary directory.}/linux-dist/$linux_asset" "$dist/$linux_asset"
    assets+=("$linux_asset")
fi

git archive --format tar.gz --output "$dist/${assets[0]}" HEAD
bash scripts/test-scaffold.sh "$engine"
"$engine" release-package --tag "$tag" --dist-dir "$dist" --signing-engine "$engine"

# The notarization step refreshes only the files in this list.
bash scripts/release-checksums.sh write "$dist" "${assets[@]}"
printf 'release-build: built %s and checksums.txt in %s for tag %s\n' "${assets[*]}" "$dist" "$tag"
