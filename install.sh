#!/usr/bin/env bash
# Install the maintenance tool on Apple silicon. Consumer builds use bootstrap.mk.
set -euo pipefail

REPO=agoodkind/swift-makefile
ASSET=swift-mk-maint_darwin_arm64.dmg
BINARY=swift-mk-maint
TEAM_ID=H3BMXM4W7H
BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
VERSION=""
INSTALL_DIR=""
MOUNTED=0

usage() {
    cat <<'USAGE'
Run ./install.sh [--version TAG] [--bin-dir DIR] to install swift-mk-maint.
The installer checks notarization and the Developer ID signature before installation.
Without a tag it selects the latest release. The default destination is
$XDG_BIN_HOME or $HOME/.local/bin.
USAGE
}

die() {
    printf 'install.sh: %s\n' "$1" >&2
    exit "${2:-1}"
}

run() {
    if "$@"; then
        return 0
    else
        die "$1 exited $?" 2
    fi
}

capture() {
    local output status
    if output=$("$@" 2>&1); then
        printf '%s' "$output"
    else
        status=$?
        die "$1 exited $status: $output" 2
    fi
}

parse_options() {
    while (( $# )); do
        case "$1" in
            --version)
                shift
                VERSION="${1:?--version requires a value}"
                ;;
            --bin-dir)
                shift
                BIN_DIR="${1:?--bin-dir requires a value}"
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *) die "Unknown flag $1. Run install.sh --help." ;;
        esac
        shift
    done
}

resolve_version() {
    local release
    if [[ -z "$VERSION" ]]; then
        release=$(capture curl -fsSL "https://api.github.com/repos/$REPO/releases/latest")
        VERSION=$(capture /usr/bin/plutil -extract tag_name raw -o - - <<< "$release")
    fi
    if [[ ! "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        die "Check the release tag or supply --version TAG."
    fi
}

cleanup_install() {
    local status=$?
    trap - EXIT
    if (( MOUNTED )) && ! run_detach; then
        die "Detach $INSTALL_DIR/mnt before removing the temporary directory." 2
    fi
    run rm -rf "$INSTALL_DIR"
    exit "$status"
}

run_detach() {
    if hdiutil detach "$INSTALL_DIR/mnt"; then
        return 0
    else
        printf 'install.sh: hdiutil detach exited %d\n' "$?" >&2
        return 1
    fi
}

mount_release() {
    local image="$INSTALL_DIR/$ASSET"
    local url="https://github.com/$REPO/releases/download/$VERSION/$ASSET"
    printf 'install.sh: downloading %s\n' "$url"
    run curl -fsSL "$url" -o "$image"
    run xcrun stapler validate "$image"
    run mkdir -p "$INSTALL_DIR/mnt"
    run hdiutil attach "$image" -nobrowse -readonly -mountpoint "$INSTALL_DIR/mnt"
    MOUNTED=1
}

install_verified() {
    local file="$INSTALL_DIR/mnt/$BINARY" details
    if [[ ! -x "$file" || -L "$file" ]]; then
        die "The disk image lacks an executable $BINARY." 2
    fi
    run codesign --verify --strict "$file"
    details=$(capture codesign -dvv "$file")
    if [[ $'\n'"$details"$'\n' != *$'\n'"TeamIdentifier=$TEAM_ID"$'\n'* ]]; then
        die "Unexpected signing team for $file: $details" 2
    fi
    run mkdir -p "$BIN_DIR"
    run install -m 0755 "$file" "$BIN_DIR/$BINARY"
    run "$BIN_DIR/$BINARY" version
    printf 'install.sh: installed %s (%s)\n' "$BIN_DIR/$BINARY" "$VERSION"
}

main() {
    local platform
    parse_options "$@"
    platform=$(capture uname -sm)
    if [[ "$platform" != "Darwin arm64" ]]; then
        die "Use an Apple silicon Mac to install $BINARY. Found $platform."
    fi
    resolve_version
    INSTALL_DIR=$(capture mktemp -d)
    trap cleanup_install EXIT
    mount_release
    install_verified
}

main "$@"
