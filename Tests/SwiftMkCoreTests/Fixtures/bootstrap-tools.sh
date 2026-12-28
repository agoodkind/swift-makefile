#!/usr/bin/env bash
set -eu

tool="${0##*/}"
case "$tool" in
    uname)
        case "$1" in
            -s) printf 'Linux\n' ;;
            -m) printf 'x86_64\n' ;;
            *) exec /usr/bin/uname "$@" ;;
        esac
        ;;
    codesign)
        case "$1" in
            --verify)
                if [[ "$2" != --strict || ! -x "$3" ]]; then
                    printf 'Expected a strict signature check of an executable.\n' >&2
                    exit 1
                fi
                ;;
            -dvv) printf 'TeamIdentifier=%s\n' "${FIXTURE_TEAM}" >&2 ;;
            *) exec /usr/bin/codesign "$@" ;;
        esac
        printf '%s\n' "codesign $1" >> "${VERIFICATION_LOG}"
        ;;
    xcrun)
        if [[ "${1:-}" == stapler && "${2:-}" == validate && -s "$3" ]]; then
            printf 'stapler validate\n' >> "${VERIFICATION_LOG}"
        else
            exec /usr/bin/xcrun "$@"
        fi
        ;;
    *)
        printf 'Unexpected tool: %s\n' "$tool" >&2
        exit 1
        ;;
esac
