#!/usr/bin/env bash
set -euo pipefail

# Make runs this script in the consumer directory. Only development builds need SwiftPM.
DIR="$PWD/.make"
BINARY="$DIR/swift-mk"
TAG_FILE="$BINARY.release-tag"
CHECKED="$DIR/.swift-mk-release-checked"
RELEASES="${SWIFT_MK_RELEASE_BASE:-https://github.com}"
RELEASES="${RELEASES%/}/${SWIFT_MK_API_REPO:-agoodkind/swift-makefile}/releases"
REFRESH="${SWIFT_MK_FORCE_REFRESH:-0}"
TEAM_ID=H3BMXM4W7H
REUSE_SECONDS=3600
LOCK_DIR="$DIR/.swift-mk-lock"
OWNER=""
WORK=""
MOUNT=""
ATTACHED=0
SYSTEM=""
ASSET=""
TAG=""

die() {
    printf 'swift-mk: %s\n' "$1" >&2
    exit 1
}

# Forward both streams to stderr. Make reserves stdout for its parse result.
run() {
    local status
    if "$@" >&2; then
        return 0
    else
        status=$?
        printf 'swift-mk: %s exited %d\n' "$1" "$status" >&2
        return "$status"
    fi
}

# Keep diagnostics separate from data such as a path or a checksum.
capture() {
    local output status
    if output=$("$@"); then
        printf '%s' "$output"
    else
        status=$?
        printf 'swift-mk: %s exited %d\n%s\n' "$1" "$status" "$output" >&2
        return "$status"
    fi
}

cleanup() {
    local status=$?
    trap - EXIT
    if (( ATTACHED )); then
        if run hdiutil detach "$MOUNT" -force; then
            ATTACHED=0
        else
            printf 'swift-mk: detach the disk image at %s manually.\n' "$MOUNT" >&2
            status=1
        fi
    fi
    if [[ -n "$MOUNT" && "$ATTACHED" == 0 ]]; then
        run rmdir "$MOUNT" || status=1
    fi
    if [[ -n "$WORK" && "$ATTACHED" == 0 ]]; then
        run rm -rf "$WORK" || status=1
    fi
    if [[ -n "$OWNER" ]]; then
        run rm -f "$OWNER" || status=1
    fi
    exit "$status"
}

# Each contender publishes a unique record before looking for other owners.
# The process start time distinguishes a live owner from a reused process ID.
process_start() {
    local started stat_text
    local -a fields
    if [[ -r "/proc/$1/stat" ]]; then
        stat_text=$(capture cat "/proc/$1/stat") || return $?
        # Linux field 22 follows the process name, which can contain parentheses.
        read -r -a fields <<< "${stat_text##*)}"
        printf '%s' "${fields[19]}"
        return 0
    fi
    started=$(LC_ALL=C capture ps -o lstart= -p "$1") || return $?
    printf '%s' "${started//[[:space:]]/}"
}

acquire_lock() {
    local start="$SECONDS" token record owner_pid other_start current_start live
    run mkdir -p "$LOCK_DIR"
    token=$(process_start "$$")
    while true; do
        OWNER="$LOCK_DIR/owner.$$.$token.$RANDOM"
        : > "$OWNER"
        live=0
        for record in "$LOCK_DIR"/owner.*; do
            if [[ "$record" == "$OWNER" || ! -e "$record" ]]; then
                continue
            fi
            IFS=. read -r _ owner_pid other_start _ <<< "${record##*/}"
            if [[ ! "$owner_pid" =~ ^[0-9]+$ ]]; then
                die "Invalid lock record $record. Inspect the owner before removing it."
            fi
            if [[ ! -e "$record" ]]; then
                continue
            fi
            if kill -0 "$owner_pid"; then
                if ! current_start=$(process_start "$owner_pid"); then
                    live=1
                    break
                fi
                if [[ "$current_start" == "$other_start" ]]; then
                    live=1
                    break
                fi
            else
                printf 'swift-mk: owner probe for %s exited %d. Removing stale record.\n' \
                    "$owner_pid" "$?" >&2
            fi
            run rm -f "$record"
        done
        if (( ! live )); then
            return 0
        fi
        run rm -f "$OWNER"
        OWNER=""
        if (( SECONDS - start >= 600 )); then
            die "Timed out waiting for the swift-mk installation in $DIR."
        fi
        run sleep "0.$(( RANDOM % 9 + 1 ))"
    done
}

launch() {
    local path="$1" output status
    if [[ ! -f "$path" || ! -x "$path" ]]; then
        printf 'swift-mk: install an executable at %s.\n' "$path" >&2
        return 1
    fi
    if output=$("$path" version 2>&1); then
        return 0
    else
        status=$?
        printf 'swift-mk: %s version exited %d\n%s\n' "$path" "$status" "$output" >&2
        return "$status"
    fi
}

link_index_store() {
    local destination="$1" developer="${DEVELOPER_DIR:-}" library
    if [[ "$SYSTEM" != Darwin ]]; then
        return 0
    fi
    if [[ -z "$developer" ]]; then
        developer=$(capture xcode-select -p)
    elif [[ "$developer" == *.app ]]; then
        developer="$developer/Contents/Developer"
    fi
    for library in \
        "$developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib" \
        "$developer/usr/lib/libIndexStore.dylib"; do
        if [[ -f "$library" ]]; then
            run ln -sfn "$library" "$destination/libIndexStore.dylib"
            return 0
        fi
    done
    die "Cannot find libIndexStore.dylib under $developer. Select Xcode with xcode-select -s."
}

build_dev_engine() {
    local root="${SWIFT_MK_DEV_DIR}" scratch config bin_dir xml_archive
    local -a arguments
    if [[ ! -f "$root/Package.swift" ]]; then
        die "Set SWIFT_MK_DEV_DIR to a checkout containing Package.swift."
    fi
    scratch="${SWIFT_MK_BUILD_SCRATCH_PATH:-$DIR/swift-mk-build}"
    config="${SWIFT_MK_BUILD_CONFIG:-release}"
    arguments=(--package-path "$root" --scratch-path "$scratch" -c "$config")
    if [[ "$SYSTEM" == Darwin ]]; then
        arguments+=(--disable-automatic-resolution --build-system native)
    elif [[ "$SYSTEM" == Linux ]]; then
        # Ubuntu 26.04 lacks the libxml2 ABI that the Swift build image uses.
        # Prefer the static XML archive and link its ICU dependencies statically.
        xml_archive=$(capture clang -print-file-name=libxml2.a)
        if [[ ! -f "$xml_archive" ]]; then
            die "Install libxml2-dev in the Linux build image."
        fi
        run ln -s "$xml_archive" "$WORK/libxml2.a"
        arguments+=(--static-swift-stdlib -Xlinker "-L$WORK")
        arguments+=(-Xlinker -l:libicuuc.a -Xlinker -l:libicudata.a)
        arguments+=(-Xlinker -l:liblzma.so.5 -Xlinker -lz)
    fi
    run swift build "${arguments[@]}" --product swift-mk
    bin_dir=$(capture swift build "${arguments[@]}" --show-bin-path)
    bin_dir="${bin_dir##*$'\n'}"
    if [[ ! -x "$bin_dir/swift-mk" ]]; then
        die "SwiftPM did not produce $bin_dir/swift-mk."
    fi
    run cp "$bin_dir/swift-mk" "$WORK/swift-mk"
    if [[ "$SYSTEM" == Darwin ]]; then
        run xattr -c "$WORK/swift-mk"
        run codesign --force --sign - "$WORK/swift-mk"
    fi
    link_index_store "$WORK"
    launch "$WORK/swift-mk"
    run rm -f "$TAG_FILE" "$CHECKED"
    run mv -f "$WORK/swift-mk" "$BINARY"
}

select_asset() {
    local machine
    machine=$(capture uname -m)
    case "$SYSTEM/$machine" in
        Darwin/arm64) ASSET=swift-mk-engine_darwin_arm64.dmg ;;
        Linux/x86_64|Linux/amd64) ASSET=swift-mk_linux_amd64.tar.gz ;;
        *) die "The release does not support $SYSTEM/$machine." ;;
    esac
}

latest_tag() {
    local redirect
    redirect=$(capture curl -sS --head --connect-timeout 2 --max-time 5 \
        -o "$WORK/headers" -w '%{http_code} %{redirect_url}' "$RELEASES/latest") || return $?
    if [[ "$redirect" != "302 "*/releases/tag/* ]]; then
        printf 'swift-mk: release lookup at %s/latest returned HTTP %s\n' \
            "$RELEASES" "${redirect%% *}" >&2
        return 1
    fi
    redirect="${redirect%%[?#]*}"
    TAG="${redirect##*/releases/tag/}"
    TAG="${TAG%%/*}"
}

fetch_asset() {
    local url="$RELEASES/download/$TAG/$1"
    local status
    if run curl -fsSL --connect-timeout 10 --max-time 300 -o "$WORK/$1" "$url"; then
        return 0
    else
        status=$?
        printf 'swift-mk: download failed at %s\n' "$url" >&2
        return "$status"
    fi
}

verify_checksum() {
    local expected="" digest name actual
    while read -r digest name || [[ -n "$digest" ]]; do
        if [[ "${name%$'\r'}" == "$ASSET" ]]; then
            if [[ -n "$expected" || ! "$digest" =~ ^[a-fA-F0-9]{64}$ ]]; then
                die "Invalid checksum entry for $ASSET in release $TAG."
            fi
            expected="$digest"
        fi
    done < "$WORK/checksums.txt"
    if [[ -z "$expected" ]]; then
        die "checksums.txt does not list $ASSET for release $TAG."
    fi
    if [[ "$SYSTEM" == Darwin ]]; then
        actual=$(capture shasum -a 256 "$WORK/$ASSET")
    elif command -v sha256sum >/dev/null; then
        actual=$(capture sha256sum "$WORK/$ASSET")
    else
        printf 'swift-mk: sha256sum lookup exited %d. Using shasum instead.\n' "$?" >&2
        actual=$(capture shasum -a 256 "$WORK/$ASSET")
    fi
    if [[ "${actual%% *}" != "$expected" ]]; then
        die "Checksum mismatch for $RELEASES/download/$TAG/$ASSET. Check checksums.txt."
    fi
}

extract_disk_image() {
    local system_temp details status
    run xcrun stapler validate "$WORK/$ASSET"
    # macOS can deny mounts on an external volume containing the checkout.
    system_temp=$(capture getconf DARWIN_USER_TEMP_DIR)
    MOUNT=$(capture mktemp -d "${system_temp%/}/swift-mk-mount.XXXXXXXX")
    run hdiutil attach "$WORK/$ASSET" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT"
    ATTACHED=1
    if [[ ! -f "$MOUNT/swift-mk" || -L "$MOUNT/swift-mk" || ! -x "$MOUNT/swift-mk" ]]; then
        die "$ASSET does not contain an executable swift-mk."
    fi
    run codesign --verify --strict "$MOUNT/swift-mk"
    if details=$(codesign -dvv "$MOUNT/swift-mk" 2>&1); then
        if [[ $'\n'"$details"$'\n' != *$'\n'"TeamIdentifier=$TEAM_ID"$'\n'* ]]; then
            die "Unexpected signing team for $ASSET. Verify the release source."
        fi
    else
        status=$?
        printf 'swift-mk: codesign -dvv exited %d\n%s\n' "$status" "$details" >&2
        exit "$status"
    fi
    run cp "$MOUNT/swift-mk" "$WORK/swift-mk"
    run hdiutil detach "$MOUNT"
    ATTACHED=0
}

record_release() {
    local checked
    checked=$(capture date +%s)
    printf '%s\n' "$TAG" > "$WORK/tag"
    run mv -f "$WORK/tag" "$TAG_FILE"
    printf '%s\n%s\n' "$checked" "$TAG" > "$WORK/checked"
    run mv -f "$WORK/checked" "$CHECKED"
}

reuse_on_failure() {
    local cause="$1"
    if [[ "$REFRESH" == 1 ]]; then
        die "$cause. Cannot use a different installation for this request."
    fi
    if launch "$BINARY"; then
        printf 'swift-mk: warning: %s. Reusing %s.\n' "$cause" "$BINARY" >&2
        return 0
    fi
    die "$cause. Restore network access and retry."
}

install_release() {
    local now checked cached_tag
    select_asset
    INSTALLED_TAG=""
    if [[ -f "$TAG_FILE" ]]; then
        INSTALLED_TAG=$(capture cat "$TAG_FILE")
    fi
    if [[ "$REFRESH" != 1 && -n "$INSTALLED_TAG" && -f "$CHECKED" ]]; then
        now=$(capture date +%s)
        {
            read -r checked
            read -r cached_tag
        } < "$CHECKED"
        if [[ "$checked" =~ ^[0-9]+$ && "$cached_tag" == "$INSTALLED_TAG" ]] \
            && (( now >= checked && now - checked < REUSE_SECONDS )); then
            if launch "$BINARY"; then
                return 0
            fi
        fi
    fi
    if ! latest_tag; then
        reuse_on_failure "Cannot resolve the latest release"
        return
    fi
    if [[ ! "$TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        die "GitHub returned an invalid release tag. Check the latest release URL."
    fi
    if [[ "$REFRESH" != 1 && "$TAG" == "$INSTALLED_TAG" ]] && launch "$BINARY"; then
        record_release
        return 0
    fi
    if ! fetch_asset checksums.txt || ! fetch_asset "$ASSET"; then
        reuse_on_failure "Cannot download release $TAG"
        return
    fi
    verify_checksum
    if [[ "$SYSTEM" == Darwin ]]; then
        extract_disk_image
    else
        run tar -xzf "$WORK/$ASSET" -C "$WORK" swift-mk
        if [[ ! -f "$WORK/swift-mk" || -L "$WORK/swift-mk" ]]; then
            die "$ASSET does not contain a regular swift-mk file."
        fi
    fi
    link_index_store "$WORK"
    launch "$WORK/swift-mk"
    run rm -f "$TAG_FILE" "$CHECKED"
    run mv -f "$WORK/swift-mk" "$BINARY"
    record_release
}

main() {
    local configured="${SWIFT_MK_BIN:-}"
    if [[ "${1:-resolve}" != resolve ]]; then
        die "Run swift-mk-bootstrap.sh resolve to install the engine."
    fi
    if [[ "${_SWIFT_MK_PROVISIONED:-}" == 1 ]]; then
        launch "${configured:-$BINARY}"
        return
    fi
    if [[ -n "$configured" && "$configured" != .make/swift-mk \
        && "$configured" != ./.make/swift-mk && "$configured" != "$BINARY" ]]; then
        launch "$configured"
        return
    fi

    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    acquire_lock
    SYSTEM=$(capture uname -s)
    WORK=$(capture mktemp -d "$DIR/.swift-mk-stage.XXXXXXXX")
    link_index_store "$DIR"
    if [[ -n "${SWIFT_MK_DEV_DIR:-}" && "$REFRESH" != 1 ]]; then
        build_dev_engine
    else
        install_release
    fi
}

main "$@"
