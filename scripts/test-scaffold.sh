#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=scripts/release-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-common.sh"

readonly ROOT="$PWD"
readonly FIXTURES="$ROOT/Tests/SwiftMkCoreTests/Fixtures/scaffold"
readonly PRODUCT_NAME=ScaffoldSample
ENGINE="${1:?Run scripts/test-scaffold.sh with the compiled swift-mk path.}"
if [[ "$ENGINE" != /* ]]; then
    ENGINE="$ROOT/$ENGINE"
fi

create_work_directory() {
    local directory
    for directory in /Volumes/ExternalStorage/tmp /Volumes/Storage/tmp /tmp; do
        if [[ -d "$directory" ]]; then
            capture mktemp -d "$directory/.swift-mk-scaffold.XXXXXXXX"
            return
        fi
    done
    die "Select a writable temporary directory."
}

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

prepare_environment() {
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
}

set_author() {
    AUTHOR=""
    if [[ "${GITHUB_ACTIONS:-}" == true && -n "${GITHUB_RUN_ID:-}" ]]; then
        return
    fi
    AUTHOR=$(capture git config user.name)
    EMAIL=$(capture git config user.email)
    TODAY=$(capture date +%Y-%m-%d)
}

write_swift() {
    local file="$1" target="$2" line
    while IFS= read -r line; do
        if [[ "$line" == '//  Created by '* && -n "$AUTHOR" ]]; then
            line="//  Created by $AUTHOR <$EMAIL> on $TODAY."
        fi
        printf '%s\n' "$line"
    done < "$FIXTURES/$file.fixture" > "$target"
}

copy_xcode_project() {
    local xcode="$1/$PRODUCT_NAME.xcodeproj"
    local generated="$WORK/xcodegen sample/$PRODUCT_NAME.xcodeproj"
    local schemes=xcshareddata/xcschemes
    mkdir -p "$xcode/$schemes"
    cp "$generated/project.pbxproj" "$xcode/"
    cp "$generated/$schemes/$PRODUCT_NAME.xcscheme" "$xcode/$schemes/"
}

prepare_project() {
    local kind="$1" project="$2"
    git init "$project"
    mkdir -p "$project/Sources"
    write_swift Sample.swift "$project/Sources/Sample.swift"
    case "$kind" in
        swiftpm) write_swift Package.swift "$project/Package.swift" ;;
        tuist) write_swift Project.swift "$project/Project.swift" ;;
        xcodegen) cp "$FIXTURES/project.yml.fixture" "$project/project.yml" ;;
        xcode) copy_xcode_project "$project" ;;
        *) die "Unknown sample project type: $kind" ;;
    esac
    git -C "$project" add .
}

launch_sample() {
    local kind="$1" project="$2" product
    if [[ "$kind" != swiftpm ]]; then
        product="$project/.derived-data/Build/Products/Debug/$PRODUCT_NAME.app/Contents/MacOS/$PRODUCT_NAME"
    elif [[ -x "$project/.build/debug/$PRODUCT_NAME" ]]; then
        product="$project/.build/debug/$PRODUCT_NAME"
    else
        product="$project/.build/out/Products/Debug/$PRODUCT_NAME"
    fi
    "$product"
}

check_staged_lint() (
    local project="$1" output status
    cd "$project"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0
    export SWIFT_MK_HOOKS_DIR="$project/.make/hooks"
    export _SWIFT_MK_PROVISIONED=1
    if [[ -n "$AUTHOR" ]]; then
        git config user.name "$AUTHOR"
        git config user.email "$EMAIL"
    fi
    make install-hooks
    bash -n .git/hooks/pre-commit
    git hook run pre-commit
    cat "$FIXTURES/invalid.swift.fixture" >> Sources/Sample.swift
    git add Sources/Sample.swift
    if output=$(git hook run pre-commit 2>&1); then
        printf '%s\n' "$output"
        die "The installed hook accepted a staged force unwrap."
    else
        status=$?
        printf 'test-scaffold: staged violation exited %d.\n%s\n' "$status" "$output" >&2
    fi
    if [[ "$output" != *"remove force unwraps"* ]]; then
        die "The installed hook failed without reporting the staged force unwrap."
    fi
)

sample() {
    local kind="$1" project="$WORK/$1 sample"
    printf 'test-scaffold: building the %s sample\n' "$kind"
    prepare_project "$kind" "$project"
    "$ENGINE" scaffold --directory "$project"
    make -C "$project" build
    launch_sample "$kind" "$project"
    if [[ "$kind" == swiftpm ]]; then
        check_staged_lint "$project"
    fi
}

WORK=$(create_work_directory)
trap cleanup EXIT
prepare_environment
set_author
sample swiftpm
sample tuist
sample xcodegen
sample xcode
