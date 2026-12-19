#!/usr/bin/env bash
set -euo pipefail

subcommand="${1:-}"
action="${2:-}"
record_file=".make/.build/last-success"
printf 'engine:%s %s\n' "${subcommand}" "${action}" >> "${ENGINE_LOG}"

case "${subcommand}" in
  signing-xcconfig)
    exit 0
    ;;
  build)
    eval "${SWIFT_BUILD_CMD}"
    ;;
  build-fresh)
    shift 2
    products=()
    while [ "$#" -gt 0 ]; do
      if [ "$1" = "--variant" ]; then
        record_file=".make/.build/$2/last-success"
      else
        products+=("$2")
      fi
      shift 2
    done
    if [ "${action}" = "record" ]; then
      mkdir -p "$(dirname "${record_file}")"
      printf '%s\n' "${SWIFT_MK_FRESH_CONFIG_KEY}" > "${record_file}"
      exit 0
    fi
    if [ ! -f "${record_file}" ]; then
      exit 1
    fi
    if [ "$(cat "${record_file}")" != "${SWIFT_MK_FRESH_CONFIG_KEY}" ]; then
      exit 1
    fi
    if [ "${#products[@]}" -gt 0 ]; then
      for product in "${products[@]}"; do
        if [ ! -e "${product}" ]; then
          exit 1
        fi
      done
    fi
    ;;
  *)
    printf 'unexpected engine subcommand: %s\n' "$*" >&2
    exit 2
    ;;
esac
