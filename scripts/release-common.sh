#!/usr/bin/env bash
# Release scripts source this file before running commands.
set -Eeuo pipefail

readonly RELEASE_SCRIPT="${0##*/}"
readonly LINUX_ASSET=swift-mk_linux_amd64.tar.gz
readonly CHECKSUMS_FILE=checksums.txt
readonly DIGEST_PATTERN='^[0-9a-fA-F]{64} [ *](.+)$'

release_failure() {
    local status="$1" file="$2" line="$3"
    printf '%s: command at %s:%d exited %d.\n' "$RELEASE_SCRIPT" "${file##*/}" "$line" "$status" >&2
}

trap 'release_failure "$?" "${BASH_SOURCE[0]}" "$LINENO"' ERR

die() {
    printf '%s: %s\n' "$RELEASE_SCRIPT" "$1" >&2
    exit 1
}

# Keep stderr live and include stdout when a command fails.
capture() {
    local output status
    if output=$("$@"); then
        printf '%s' "$output"
    else
        status=$?
        printf '%s: %s exited %d.\n%s\n' "$RELEASE_SCRIPT" "$1" "$status" "$output" >&2
        return "$status"
    fi
}

validate_tag() {
    if [[ ! "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        die "Set RELEASE_TAG to a valid release tag."
    fi
}

read_assets() {
    local manifest="$1" line
    ASSETS=()
    if [[ ! -r "$manifest" ]]; then
        die "Cannot read $manifest."
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ -z "$line" ]]; then
            continue
        fi
        if [[ ! "$line" =~ $DIGEST_PATTERN ]]; then
            die "$manifest contains a malformed checksum: $line"
        fi
        ASSETS+=("${BASH_REMATCH[1]}")
    done < "$manifest"
    if (( ${#ASSETS[@]} == 0 )); then
        die "$manifest does not list any assets."
    fi
}

require_linux_asset() {
    local asset
    read_assets "$DIST_DIR/$CHECKSUMS_FILE"
    for asset in "${ASSETS[@]}"; do
        if [[ "$asset" == "$LINUX_ASSET" ]]; then
            return
        fi
    done
    die "$CHECKSUMS_FILE does not list $LINUX_ASSET."
}
