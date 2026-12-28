#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "%s: command on line %d exited %d.\n" "${0##*/}" "$LINENO" "$?" >&2' ERR

if [[ -n "${LINTED_FILE:-}" ]]; then
    printf '%s' "${SCRIPT_INPUT_FILE_0}" > "${LINTED_FILE}"
elif [[ "$*" != *--only-rule* ]]; then
    printf 'App scan failed.\n' >&2
    exit 1
fi
printf '%s' "${LINT_FINDING}"
exit 2
