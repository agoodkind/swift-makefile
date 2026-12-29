#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

report_platform() {
    case "$1" in
        -s) printf 'Linux\n' ;;
        -m) printf 'x86_64\n' ;;
        *) /usr/bin/uname "$@" ;;
    esac
}

check_signature() {
    if [[ "${2:-}" != --strict || ! -x "${3:-}" ]]; then
        printf 'Expected a strict signature check of an executable.\n' >&2
        exit 1
    fi
}

record_signing() {
    case "$1" in
        --verify) check_signature "$@" ;;
        -dvv) printf 'TeamIdentifier=%s\n' "${FIXTURE_TEAM}" >&2 ;;
        *)
            /usr/bin/codesign "$@"
            return
            ;;
    esac
    printf 'codesign %s\n' "$1" >> "${VERIFICATION_LOG}"
}

record_stapling() {
    if [[ "${1:-}" == stapler && "${2:-}" == validate && -s "${3:-}" ]]; then
        printf 'stapler validate\n' >> "${VERIFICATION_LOG}"
    else
        /usr/bin/xcrun "$@"
    fi
}

case "${0##*/}" in
    uname) report_platform "$@" ;;
    codesign) record_signing "$@" ;;
    xcrun) record_stapling "$@" ;;
    *)
        printf 'Unexpected tool: %s\n' "${0##*/}" >&2
        exit 1
        ;;
esac
