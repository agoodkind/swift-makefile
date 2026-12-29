#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "pre-commit: command on line %d exited %d.\n" "$LINENO" "$?" >&2' ERR

# Only a human can change the signing allowlist.
check_signing_policy() {
    local file
    while IFS= read -r -d '' file; do
        if [[ "${file##*/}" == AdHocSigningAllowlist.swift ]]; then
            printf 'pre-commit: a human must review and commit changes to %s.\n' "$file" >&2
            exit 1
        fi
    done < "$STAGED"
}

uses_bootstrap() {
    local makefile="$1" line
    if [[ ! -f "$makefile" ]]; then
        return 1
    fi
    if [[ ! -r "$makefile" ]]; then
        printf 'pre-commit: cannot read %s.\n' "$makefile" >&2
        exit 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == 'include bootstrap.mk' || "$line" == '-include bootstrap.mk' ]]; then
            return 0
        fi
    done < "$makefile"
    return 1
}

lint_once() {
    local directory="$1" previous
    for previous in "${CHECKED[@]+"${CHECKED[@]}"}"; do
        if [[ "$previous" == "$directory" ]]; then
            return
        fi
    done
    CHECKED+=("$directory")
    make -C "$directory" lint-diff
}

lint_project() {
    local absolute="$ROOT/$1" directory
    directory="${absolute%/*}"
    while [[ "$directory" == "$ROOT" || "$directory" == "$ROOT/"* ]]; do
        if uses_bootstrap "$directory/Makefile"; then
            lint_once "$directory"
            return
        fi
        if [[ "$directory" == "$ROOT" ]]; then
            return
        fi
        directory="${directory%/*}"
    done
}

main() {
    local file
    git diff --cached --name-only -z --diff-filter=ACMR -- '*.swift' > "$STAGED"
    if [[ ! -s "$STAGED" ]]; then
        return
    fi
    check_signing_policy
    ROOT=$(git rev-parse --show-toplevel)
    while IFS= read -r -d '' file; do
        lint_project "$file"
    done < "$STAGED"
}

CHECKED=()
STAGED=$(mktemp "${TMPDIR:-/tmp}/swift-mk-staged.XXXXXXXX")
trap 'rm -f "$STAGED"' EXIT
main
