#!/usr/bin/env bash
set -euo pipefail

# Direct the release lookup and source archive requests to the test server.
main() {
    local argument
    local -a arguments=()
    for argument in "$@"; do
        case "${argument}" in
            https://github.com/* | https://codeload.github.com/*)
                argument="${TEST_SERVER}/${argument#https://*/}"
                ;;
        esac
        arguments+=("${argument}")
    done
    exec /usr/bin/curl "${arguments[@]}"
}

main "$@"
