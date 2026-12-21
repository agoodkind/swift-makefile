#!/usr/bin/env bash
set -euo pipefail

LINK_DIR="$PWD/.make/dev"

link_package() {
    local source="$1"
    local name="$2"
    local link="$LINK_DIR/$name"

    mkdir -p "$LINK_DIR"
    ln -sfn "$source" "$link"
    printf '%s\n' "$link"
}

case "$1" in
    engine)
        cd -P -- "$2"
        engine_dir="$PWD"
        if [[ "${engine_dir##*/}" == swift-makefile ]]; then
            printf '%s\n' "$engine_dir"
        else
            link_package "$engine_dir" swift-makefile
        fi
        ;;
    checkout)
        # A linked worktree uses the repository name from the shared Git directory.
        common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
        repository="${common_dir%/*}"
        link_package "$PWD" "${repository##*/}"
        ;;
    *)
        printf 'usage: %s engine DIRECTORY | checkout\n' "$0" >&2
        exit 64
        ;;
esac
