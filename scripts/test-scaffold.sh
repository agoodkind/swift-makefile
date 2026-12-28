#!/usr/bin/env bash
set -Eeuo pipefail

ENGINE="${1:?Run scripts/test-scaffold.sh with the compiled swift-mk path.}"
if [[ "$ENGINE" != /* ]]; then
    ENGINE="$PWD/$ENGINE"
fi
ROOT="$PWD"
FIXTURES="$ROOT/Tests/SwiftMkCoreTests/Fixtures/scaffold"
trap 'printf "test-scaffold: command on line %s exited %d\n" "$LINENO" "$?" >&2' ERR

for TEMP_ROOT in /Volumes/ExternalStorage/tmp /Volumes/Storage/tmp /tmp; do
    if [[ -d "$TEMP_ROOT" ]]; then
        break
    fi
done
WORK=$(mktemp -d "$TEMP_ROOT/.swift-mk-scaffold.XXXXXXXX")
cleanup() {
    local status
    if rm -rf "$WORK"; then
        return 0
    else
        status=$?
        printf 'test-scaffold: rm exited %d while removing %s\n' "$status" "$WORK" >&2
    fi
    # Finder can recreate .DS_Store in any sample directory during removal.
    find "$WORK" -depth -delete
}
trap cleanup EXIT
export SWIFT_MK_DEV_DIR="$ROOT"
export SWIFT_MK_BUILD_SCRATCH_PATH="${SWIFT_MK_BUILD_SCRATCH_PATH:-$ROOT/.make/swift-mk-build}"
unset SWIFT_MK_BIN _SWIFT_MK_PROVISIONED SWIFT_MK_ROOT MAKEFLAGS MFLAGS MAKEOVERRIDES
unset SWIFT_BUILD_CMD SWIFT_GENERATE_CMD SWIFT_TEST_CMD SWIFT_MK_REQUIRED_SETTINGS
unset SWIFT_MK_GENERATED SWIFT_MK_BUILD_PRODUCTS SWIFT_MK_BUILD_INPUTS
# Each sample must select its own compiler and build directories.
unset CC CXX SWIFT_MK_BUILD_CACHE SWIFT_MK_DERIVED_DATA SWIFT_MK_XCODE_BUILD
unset SWIFT_MK_BUILD_VARIANT SWIFT_MK_BUILD_SETTINGS SWIFT_MK_GENERATE_OUTPUTS
unset SWIFT_MK_RELEASE_BUILD_CMD SWIFT_VERIFY_BUILD_CMD SWIFT_VERIFY_TEST_CMD
unset SWIFTLINT_EXCLUDE_PATHS SWIFTCHECK_EXTRA_EXCLUDE_PATHS PERIPHERY_ARGS
unset SWIFT_MK_BIN_VERIFIED SWIFT_MK_ENTRY_MAKEFILE SWIFT_MK_BUILD_LOCK_HELD
unset DEVELOPMENT_TEAM TUIST_DEVELOPMENT_TEAM SWIFT_MK_SIGN_TEAM CODE_SIGN_IDENTITY
unset SWIFT_MK_SIGN_IDENTITY XCODE_XCCONFIG_FILE

write_swift() {
    local file="$1" target="$2" line
    while IFS= read -r line; do
        if [[ "$line" == '//  Created by '* && -n "$AUTHOR" ]]; then
            line="//  Created by $AUTHOR <$EMAIL> on $TODAY."
        fi
        printf '%s\n' "$line"
    done < "$FIXTURES/$file.fixture" > "$target"
}

AUTHOR=""
if [[ "${GITHUB_ACTIONS:-}" != true || -z "${GITHUB_RUN_ID:-}" ]]; then
    AUTHOR=$(git config user.name)
    EMAIL=$(git config user.email)
    TODAY=$(date +%Y-%m-%d)
fi

sample() {
    local kind="$1" project="$WORK/$1 sample"
    local name=ScaffoldSample
    local xcode="$project/$name.xcodeproj"
    local schemes=xcshareddata/xcschemes
    local generated="$WORK/xcodegen sample/$name.xcodeproj"
    local product="$project/.derived-data/Build/Products/Debug/$name.app/Contents/MacOS/$name"

    printf 'test-scaffold: building the %s sample\n' "$kind"
    git init "$project"
    mkdir -p "$project/Sources"
    write_swift Sample.swift "$project/Sources/Sample.swift"
    case "$kind" in
        swiftpm)
            write_swift Package.swift "$project/Package.swift"
            product="$project/.build/debug/$name"
            ;;
        tuist)
            write_swift Project.swift "$project/Project.swift"
            ;;
        xcodegen)
            cp "$FIXTURES/project.yml.fixture" "$project/project.yml"
            ;;
        xcode)
            # Use the generated project in a fresh repository without the XcodeGen spec.
            mkdir -p "$xcode/$schemes"
            cp "$generated/project.pbxproj" "$xcode/"
            cp "$generated/$schemes/$name.xcscheme" "$xcode/$schemes/"
            ;;
    esac
    git -C "$project" add .
    "$ENGINE" scaffold --directory "$project"
    make -C "$project" build

    if [[ "$kind" == swiftpm && ! -x "$product" ]]; then
        product="$project/.build/out/Products/Debug/$name"
    fi
    "$product"
}

sample swiftpm
sample tuist
sample xcodegen
sample xcode
