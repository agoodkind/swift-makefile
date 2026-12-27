#!/usr/bin/env bash
set -euo pipefail

# Include the selected Xcode installation as well as the command line shims.
toolchain_key() {
    local tool path developer toolchain
    local -a files=()
    cat "$0"
    for tool in xcodebuild swift swiftc clang; do
        if path=$(command -v "$tool"); then
            files+=("$path")
        fi
    done
    printf '%s\n' "$OSTYPE" "$MACHTYPE" "${DEVELOPER_DIR:-}" "${TOOLCHAINS:-}" "${SDKROOT:-}"
    if (( ${#files[@]} == 0 )); then
        return
    fi
    if [[ "$OSTYPE" == darwin* ]]; then
        developer=$(xcode-select -p)
        toolchain="$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
        if [[ -n "${TOOLCHAINS:-}" ]]; then
            path=$(xcrun --find swiftc)
            toolchain="${path%/*}"
        fi
        for path in "$developer/../version.plist" "$developer/usr/bin/xcodebuild" \
            "$toolchain"/{swift-driver,swift-frontend,swift-package,clang}; do
            if [[ -f "$path" ]]; then
                files+=("$path")
            fi
        done
        stat -Lf '%N:%d:%i:%m:%c:%z' "${files[@]}"
    else
        stat -Lc '%n:%d:%i:%y:%z:%s' "${files[@]}"
    fi
}

probe_tools() {
    local major=0 swift_cache=NO clang_cache=NO output swift_path
    if command -v xcodebuild >/dev/null; then
        if output=$(xcodebuild -version) && [[ "$output" =~ Xcode[[:space:]]([0-9]+) ]]; then
            major="${BASH_REMATCH[1]}"
        fi
    fi
    if command -v swiftc >/dev/null; then
        output=$(swiftc -frontend -help-hidden)
        if [[ "$output" == *-cache-compile-job* ]]; then
            swift_cache=YES
        else
            output=$(swiftc -version)
            if [[ "$output" =~ Swift[[:space:]]version[[:space:]]([0-9]+)\.([0-9]+) ]]; then
                if (( BASH_REMATCH[1] > 6 || (BASH_REMATCH[1] == 6 && BASH_REMATCH[2] >= 3) )); then
                    swift_cache=YES
                fi
            fi
        fi
    fi
    if command -v clang >/dev/null; then
        output=$(clang -cc1 -help)
        if [[ "$output" == *-fcache-compile-job* ]]; then
            output=$(clang --help-hidden)
            if [[ "$output" == *-fdepscan=* ]]; then
                clang_cache=YES
            fi
        fi
    fi
    printf '%s %s %s' "$major" "$swift_cache" "$clang_cache"
    if swift_path=$(command -v swift); then
        output=$("$swift_path" build --help)
        if [[ "$output" == *--enable-dependency-cache* ]]; then
            printf ' --enable-dependency-cache'
        fi
        if [[ "$output" == *--enable-build-manifest-caching* ]]; then
            printf ' --enable-build-manifest-caching'
        fi
        if [[ "$output" == *--manifest-cache* ]]; then
            printf ' --manifest-cache shared'
        fi
    fi
    printf '\n'
}

cache_dir="${1:?Specify the cache directory}/capabilities"
key=$(toolchain_key | shasum -a 256)
entry="$cache_dir/${key%% *}"
if [[ -f "$entry" ]]; then
    cat "$entry"
    exit 0
fi

mkdir -p "$cache_dir"
stage=$(mktemp "$cache_dir/probe.XXXXXXXX")
trap 'rm -f "$stage"' EXIT
probe_tools > "$stage"
mv -f "$stage" "$entry"
cat "$entry"
