#!/usr/bin/env bash
set -euo pipefail

# Rewrite the key file when the config key changed or a declared product is missing.
update_fresh_key() {
  local key_file="$1"
  shift

  local current_key="${SWIFT_MK_FRESH_CONFIG_KEY:?swift-build.mk must export SWIFT_MK_FRESH_CONFIG_KEY}"
  local rewrite_needed="no"

  mkdir -p "$(dirname "${key_file}")"

  if [ -f "${key_file}" ]; then
    local stored_key
    stored_key="$(cat "${key_file}")"
    if [ "${stored_key}" != "${current_key}" ]; then
      rewrite_needed="yes"
    fi
  else
    rewrite_needed="yes"
  fi

  local product_path
  for product_path in "$@"; do
    if [ ! -e "${product_path}" ]; then
      rewrite_needed="yes"
    fi
  done

  if [ "${rewrite_needed}" = "yes" ]; then
    printf '%s\n' "${current_key}" > "${key_file}"
  fi
}

if [ "$#" -lt 1 ]; then
  printf 'usage: %s KEY_FILE [PRODUCT_PATH ...]\n' "$0" >&2
  exit 64
fi

update_fresh_key "$@"
