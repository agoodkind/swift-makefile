#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=scripts/release-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-common.sh"

usage() {
    printf 'Usage: %s write <dist-dir> <asset>... | append <dist-dir> <asset>... | refresh <dist-dir> | verify <dist-dir>\n' "$RELEASE_SCRIPT" >&2
    exit 2
}

check_mode() {
    local mode="$1" count="$2"
    case "$mode" in
        write|append)
            if (( count == 0 )); then
                usage
            fi
            ;;
        refresh|verify)
            if (( count != 0 )); then
                usage
            fi
            ;;
        *) usage ;;
    esac
}

cleanup() {
    if [[ -n "${TEMP_FILE:-}" ]]; then
        rm -f "$TEMP_FILE"
    fi
}

main() {
    if (( $# < 2 )); then
        usage
    fi
    local mode="$1" directory="$2" digests
    shift 2
    check_mode "$mode" "$#"
    cd "$directory"
    if [[ "$mode" == write ]]; then
        ASSETS=("$@")
    elif [[ "$mode" == append ]]; then
        read_assets "$CHECKSUMS_FILE"
        ASSETS+=("$@")
    elif [[ ! -f "$CHECKSUMS_FILE" ]]; then
        printf 'release-checksums: skipping %s because %s lacks %s.\n' "$mode" "$directory" "$CHECKSUMS_FILE"
        return
    else
        read_assets "$CHECKSUMS_FILE"
    fi

    # Stapling changes the signed files. Preserve the original manifest order.
    digests=$(capture shasum -a 256 -- "${ASSETS[@]}")
    if [[ "$mode" == verify ]]; then
        diff -u "$CHECKSUMS_FILE" - <<< "$digests" >&2
        printf 'release-checksums: %s matches %s.\n' "$CHECKSUMS_FILE" "${ASSETS[*]}"
        return
    fi

    TEMP_FILE=$(capture mktemp "$CHECKSUMS_FILE.XXXXXXXX")
    trap cleanup EXIT
    printf '%s\n' "$digests" > "$TEMP_FILE"
    mv "$TEMP_FILE" "$CHECKSUMS_FILE"
    printf 'release-checksums: wrote %s for %s.\n' "$CHECKSUMS_FILE" "${ASSETS[*]}"
}

main "$@"
