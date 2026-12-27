#!/usr/bin/env bash
set -euo pipefail

# Directory timestamps detect additions, deletions and renames.
# Match the exclusions in SourceDigest.digestExcludedDirectories.
list_build_inputs() {
    local engine="$1"
    local config
    find "$PWD" \
        -type d \( \
            -name .git -o -name .build -o -name .make -o -name .derived-data \
            -o -name DerivedData -o -name Derived -o -name Products -o -name SourcePackages \
            -o -name node_modules -o -name .swiftpm -o -name build -o -name .tuist -o -name Pods \
        \) -prune -o \
        -type d -print -o \
        -type f \( \
            -name '*.swift' -o -name '*.h' -o -name '*.m' \
            -o -name '*.c' -o -name '*.metal' -o -name '*.mk' \
        \) -print

    for config in Package.resolved *.xcconfig Tuist/*; do
        if [[ -e "$config" ]]; then
            printf '%s\n' "$config"
        fi
    done
    printf '%s\n' "$engine"
}

# Make reads each line as a prerequisite and splits at unescaped spaces.
list_build_inputs "$1" | sed 's/ /\\ /g'
