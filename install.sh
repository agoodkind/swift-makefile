#!/usr/bin/env bash
#
# install.sh downloads the signed, notarized swift-mk-maint_darwin_arm64.dmg from
# the latest GitHub release of agoodkind/swift-makefile or the tag passed with
# --version. It checks the notarization staple and the Developer ID team, then
# installs swift-mk-maint into $XDG_BIN_HOME, $HOME/.local/bin, or the folder passed
# with --bin-dir. swift-mk-maint provides the version, update, and cache prune
# commands. The full swift-mk engine runs the lint, build, and dead-code gates.
# install.sh does not install the engine.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/agoodkind/swift-makefile/main/install.sh | bash
#
# Local checkout:
#   ./install.sh [flags]
#
# Flags:
#   --version TAG   pin to a specific release tag (default: latest)
#   --bin-dir DIR   override install dir (default: $XDG_BIN_HOME or $HOME/.local/bin)
#   -h, --help      show this help
#
# Exit codes:
#   0 success
#   1 usage / unsupported platform
#   2 download / mount / verify / install failure

set -euo pipefail

REPO="agoodkind/swift-makefile"
ASSET="swift-mk-maint_darwin_arm64.dmg"
BINARY="swift-mk-maint"
# Pin the expected Developer ID team so a validly-signed binary from a different
# team cannot pass verification (the update engine pins the same team).
TEAM_ID="H3BMXM4W7H"
BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
VERSION=""

usage() {
    # Embed the help text rather than reading $0, which is `bash` (not this
    # script) under the documented `curl | bash` pattern.
    cat <<'USAGE'
install.sh downloads the signed, notarized swift-mk-maint_darwin_arm64.dmg from
the latest GitHub release of agoodkind/swift-makefile or the tag passed with
--version. It checks the notarization staple and the Developer ID team, then
installs swift-mk-maint into $XDG_BIN_HOME, $HOME/.local/bin, or the folder passed
with --bin-dir. swift-mk-maint provides the version, update, and cache prune
commands. The full swift-mk engine runs the lint, build, and dead-code gates.
install.sh does not install the engine.

Usage:
  curl -fsSL https://raw.githubusercontent.com/agoodkind/swift-makefile/main/install.sh | bash

Local checkout:
  ./install.sh [flags]

Flags:
  --version TAG   pin to a specific release tag (default: latest)
  --bin-dir DIR   override install dir (default: $XDG_BIN_HOME or $HOME/.local/bin)
  -h, --help      show this help
USAGE
}

# die prints a message and exits. The second argument is the exit code and
# defaults to 1 (usage / unsupported platform); operational failures pass 2.
die() {
    printf 'install.sh: %s\n' "$1" >&2
    exit "${2:-1}"
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"
}

require_darwin_arm64() {
    if [[ "$(uname -s)" != "Darwin" ]]; then
        die "swift-mk is macOS only (got $(uname -s))"
    fi
    if [[ "$(uname -m)" != "arm64" ]]; then
        die "swift-mk ships only for Apple silicon (got $(uname -m))"
    fi
}

resolve_version() {
    if [[ -n "$VERSION" ]]; then
        printf '%s' "$VERSION"
        return
    fi
    local release
    release=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest") \
        || die "curl exited $? while querying $REPO: $release" 2
    /usr/bin/plutil -extract tag_name raw -o - - <<< "$release" \
        || die "plutil exited $? while reading the release tag" 2
}

INSTALL_DIR=""
MOUNTED=0

cleanup_install() {
    local status=$?
    if [[ "$MOUNTED" == 1 ]]; then
        if hdiutil detach "$INSTALL_DIR/mnt"; then
            MOUNTED=0
        else
            die "hdiutil detach exited $?. Detach $INSTALL_DIR/mnt before cleanup." 2
        fi
    fi
    rm -rf "$INSTALL_DIR" || die "temporary directory cleanup exited $?" 2
    exit "$status"
}

install_bin() {
    local tag url dmg mnt
    tag="$(resolve_version)"
    [[ -n "$tag" ]] || die "could not resolve release tag (use --version)"

    url="https://github.com/$REPO/releases/download/$tag/$ASSET"
    INSTALL_DIR="$(mktemp -d)"
    mnt="$INSTALL_DIR/mnt"
    trap cleanup_install EXIT

    dmg="$INSTALL_DIR/$ASSET"
    printf 'install.sh: downloading %s\n' "$url"
    curl -fsSL "$url" -o "$dmg" || die "curl exited $?: $url" 2

    # The staple is the offline proof of notarization; validate before trusting.
    xcrun stapler validate "$dmg" || die "xcrun stapler exited $?: $dmg" 2

    mkdir -p "$mnt"
    hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$mnt" \
        || die "hdiutil attach exited $?: $dmg" 2
    MOUNTED=1

    local extracted="$mnt/$BINARY"
    [[ -x "$extracted" ]] || die "$BINARY not found in $dmg at $extracted" 2

    # Verify the mounted binary BEFORE writing it into the bin dir, so a binary
    # that fails verification is never left on disk. Pin the Developer ID team.
    codesign --verify --strict "$extracted" || die "codesign verify exited $?: $extracted" 2
    local details
    details="$(codesign -dvv "$extracted" 2>&1)" || die "codesign -dvv exited $?: $details" 2
    case "$details" in
        *"TeamIdentifier=$TEAM_ID"*) : ;;
        *) die "unexpected code-signing team (want $TEAM_ID): $extracted" 2 ;;
    esac

    mkdir -p "$BIN_DIR"
    install -m 0755 "$extracted" "$BIN_DIR/$BINARY" || die "install exited $?: $BIN_DIR/$BINARY" 2
    printf 'install.sh: installed %s (%s)\n' "$BIN_DIR/$BINARY" "$tag"
    "$BIN_DIR/$BINARY" version || die "$BINARY version exited $?" 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) shift; VERSION="${1:?--version requires a value}" ;;
        --bin-dir) shift; BIN_DIR="${1:?--bin-dir requires a value}" ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown flag: $1 (try --help)" ;;
    esac
    shift
done

require_darwin_arm64
need curl
need hdiutil
need xcrun
need codesign
need install

install_bin

printf 'install.sh: done\n'
