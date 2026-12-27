#!/usr/bin/env bash
# swift-mk-bootstrap.sh provisions the swift-makefile engine snapshot into .make.
#
# bootstrap.mk delegates fetching to this script so consumers receive fetch
# policy updates without editing their own bootstrap.mk copy. Each provision
# extracts a tarball into a temporary staging directory, verifies required
# assets, and swaps the verified tree into .make before removing the old one.

set -euo pipefail

# Configuration

SWIFT_MK_API_REPO="${SWIFT_MK_API_REPO:-agoodkind/swift-makefile}"
SWIFT_MK_API_REF="${SWIFT_MK_API_REF:-main}"
SWIFT_MK_CODELOAD_BASE="${SWIFT_MK_CODELOAD_BASE:-https://codeload.github.com}"
SWIFT_MK_RELEASE_BASE="${SWIFT_MK_RELEASE_BASE:-https://github.com}"
SWIFT_MK_DEV_DIR="${SWIFT_MK_DEV_DIR:-}"
SWIFT_MK_MODULES="${SWIFT_MK_MODULES:-}"
SWIFT_MK_BUILD_REPO="${SWIFT_MK_BUILD_REPO:-}"
SWIFT_MK_API_REF_PINNED="${SWIFT_MK_API_REF_PINNED:-}"
SWIFT_MK_SNAPSHOT_FRESH="${SWIFT_MK_SNAPSHOT_FRESH:-}"

MAKE_DIR=".make"
DEFAULT_API_REF="main"
MARKER_PATH="${MAKE_DIR}/.swift-mk-snapshot-ref"
RELEASE_RECORD_PATH="${MAKE_DIR}/.swift-mk-release"
INSTALLED_RELEASE_TAG_PATH="${MAKE_DIR}/swift-mk.release-tag"

RELEASE_TAG_PATTERN='^[A-Za-z0-9._+-]+$'
HTTP_FOUND_STATUS="302"

# Low speed limits abort stalled connections in 3 seconds, and max time bounds
# slow connections that continue transferring data.
FETCH_CONNECT_TIMEOUT=2
FETCH_SPEED_LIMIT=1024
FETCH_SPEED_TIME=3
FETCH_MAX_TIME=15
VALIDATION_CONNECT_TIMEOUT=2
VALIDATION_MAX_TIME=3
REUSE_WINDOW_SECONDS=3600

LOCK_WAIT_SECONDS=30
LOCK_DIR_CREATE_ATTEMPTS=3
LOCK_OWNER_FILE=""
PROC_STAT_START_FIELD_INDEX=19
UNKNOWN_START_TOKEN="unknown"

# Process and lock management

# swift_mk_lock_dir places the per consumer lock under TMPDIR instead of .make
# so HTTP 304 responses do not modify .make timestamps.
swift_mk_lock_dir() {
    local consumer_path
    local digest

    consumer_path=$(pwd -P)
    if command -v shasum >/dev/null 2>&1; then
        digest=$(printf '%s' "${consumer_path}" | shasum | cut -d' ' -f1)
    elif command -v sha1sum >/dev/null 2>&1; then
        digest=$(printf '%s' "${consumer_path}" | sha1sum | cut -d' ' -f1)
    else
        digest=$(printf '%s' "${consumer_path}" | tr -c 'A-Za-z0-9' '-')
    fi

    printf '%s/swift-mk-lock-%s' "${TMPDIR:-/tmp}" "${digest}"
}
LOCK_DIR=$(swift_mk_lock_dir)

# process_start_token reads a process start token from /proc on Linux or ps
# lstart on macOS so PID reuse does not mistake a new process for a live holder.
process_start_token() {
    local pid="$1"
    local stat_path="/proc/${pid}/stat"
    local stat_text=""
    local ps_output=""
    local ps_status=0
    local -a stat_fields=()

    if [[ -r "${stat_path}" ]]; then
        if ! stat_text=$(cat "${stat_path}"); then
            printf 'swift-mk: could not read %s for the start time of process %s\n' \
                "${stat_path}" "${pid}" >&2
            return 1
        fi
        # Field 2 can contain spaces and parentheses; stripping through the last
        # closing parenthesis places field 22 (start time) at index 19.
        stat_text="${stat_text##*)}"
        read -r -a stat_fields <<<"${stat_text}"
        printf '%s' "${stat_fields[PROC_STAT_START_FIELD_INDEX]:-}"
        return 0
    fi

    ps_output=$(LC_ALL=C ps -o lstart= -p "${pid}") || ps_status=$?
    if [[ ${ps_status} -ne 0 ]]; then
        printf 'swift-mk: could not read the start time of process %s (ps exit %d)\n' \
            "${pid}" "${ps_status}" >&2
        return 1
    fi
    printf '%s' "${ps_output}" | tr -cd 'A-Za-z0-9'
    return 0
}

# record_is_live checks whether an existing lock owner record belongs to a
# running holder.
record_is_live() {
    local record_name="$1"
    local record_pid="$2"
    local record_token=""
    local current_token=""

    if ! kill -0 "${record_pid}" 2>/dev/null; then
        return 1
    fi
    if [[ "${record_name}" == "pid" ]]; then
        return 0
    fi

    record_token="${record_name#owner.*.}"
    record_token="${record_token%%.*}"
    if [[ "${record_token}" == "${UNKNOWN_START_TOKEN}" ]]; then
        return 0
    fi

    if ! current_token=$(process_start_token "${record_pid}"); then
        return 0
    fi
    if [[ -z "${current_token}" ]]; then
        return 0
    fi
    if [[ "${current_token}" == "${record_token}" ]]; then
        return 0
    fi
    return 1
}

# acquire_lock serializes concurrent parses of one consumer directory using
# owner files in LOCK_DIR because macOS does not ship flock. Each contender
# writes an owner file named owner.<pid>.<start_token>.<random> and proceeds
# only when its file is the sole owner record. acquire_lock reclaims dead
# holders by checking kill -0 and process start tokens.
acquire_lock() {
    local wait_started_seconds="${SECONDS}"
    local mkdir_error=""
    local owner_file=""
    local record_path=""
    local record_name=""
    local record_content=""
    local record_pid=""
    local own_token=""
    local other_count=0
    local create_failures=0
    local removed_dead_record=0
    local non_numeric_record=""
    local -a other_records=()

    if ! own_token=$(process_start_token "$$"); then
        own_token="${UNKNOWN_START_TOKEN}"
    fi
    if [[ -z "${own_token}" ]]; then
        own_token="${UNKNOWN_START_TOKEN}"
    fi

    while true; do
        if ! mkdir_error=$(mkdir "${LOCK_DIR}" 2>&1); then
            if [[ ! -d "${LOCK_DIR}" ]]; then
                create_failures=$(( create_failures + 1 ))
                if (( create_failures < LOCK_DIR_CREATE_ATTEMPTS )); then
                    continue
                fi
                printf 'error: could not create the lock directory %s: %s. This is a local setup problem, not another build holding the lock.\n' \
                    "${LOCK_DIR}" "${mkdir_error}" >&2
                return 1
            fi
        fi
        create_failures=0

        owner_file="${LOCK_DIR}/owner.$$.${own_token}.${RANDOM}${RANDOM}"
        if ! printf '' 2>/dev/null >"${owner_file}"; then
            if [[ ! -d "${LOCK_DIR}" ]]; then
                continue
            fi
            printf 'error: could not record the lock holder in %s: a local setup problem, not a lock conflict\n' \
                "${LOCK_DIR}" >&2
            return 1
        fi
        LOCK_OWNER_FILE="${owner_file}"

        other_records=()
        other_count=0
        for record_path in "${LOCK_DIR}"/owner.* "${LOCK_DIR}/pid"; do
            if [[ ! -e "${record_path}" ]]; then
                continue
            fi
            if [[ "${record_path}" == "${LOCK_OWNER_FILE}" ]]; then
                continue
            fi
            other_records[other_count]="${record_path}"
            other_count=$(( other_count + 1 ))
        done

        if (( other_count == 0 )); then
            return 0
        fi

        rm -f "${LOCK_OWNER_FILE}"
        LOCK_OWNER_FILE=""
        removed_dead_record=0
        non_numeric_record=""

        for record_path in "${other_records[@]}"; do
            record_name="${record_path##*/}"
            if [[ "${record_name}" == "pid" ]]; then
                record_content=$(cat "${record_path}" 2>/dev/null || printf '')
                read -r record_pid _ <<<"${record_content}"
            else
                record_pid="${record_name#owner.}"
                record_pid="${record_pid%%.*}"
            fi
            if [[ ! "${record_pid}" =~ ^[0-9]+$ ]]; then
                non_numeric_record="${record_path}"
                continue
            fi
            if record_is_live "${record_name}" "${record_pid}"; then
                continue
            fi
            if rm -f "${record_path}"; then
                removed_dead_record=1
            fi
        done

        if (( removed_dead_record == 1 )); then
            continue
        fi

        if (( SECONDS - wait_started_seconds >= LOCK_WAIT_SECONDS )); then
            if [[ -n "${non_numeric_record}" ]]; then
                printf 'swift-mk: acquire_lock did not remove lock record %s because the record has no numeric process ID.\n' \
                    "${non_numeric_record}" >&2
            fi
            printf 'error: another swift-makefile parse has held %s for %ss. If no other build is running, remove that directory.\n' \
                "${LOCK_DIR}" "${LOCK_WAIT_SECONDS}" >&2
            return 1
        fi

        # Randomize retry intervals so concurrent waiters do not stay in lockstep.
        sleep "1.$(( RANDOM % 10 ))"
    done
}

release_lock() {
    if [[ -n "${LOCK_OWNER_FILE}" ]]; then
        rm -f "${LOCK_OWNER_FILE}"
    fi
    # Best effort cleanup because another waiter can recreate or occupy LOCK_DIR.
    rmdir "${LOCK_DIR}" 2>/dev/null || true
}

# Reexecution and utilities

# reexec_from_temp_copy executes a temporary copy so replacing
# .make/scripts/swift-mk-bootstrap.sh does not rewrite the file bash is reading.
reexec_from_temp_copy() {
    local temp_copy

    if [[ -n "${SWIFT_MK_BOOTSTRAP_REEXEC:-}" ]]; then
        return 0
    fi

    if ! temp_copy=$(mktemp "${TMPDIR:-/tmp}/swift-mk-bootstrap.XXXXXXXX"); then
        return 1
    fi

    cp "$0" "${temp_copy}"
    chmod +x "${temp_copy}"
    SWIFT_MK_BOOTSTRAP_REEXEC=1 exec bash "${temp_copy}" "$@"
}

stderr_sample() {
    tr '\n' ' ' < "$1" | cut -c1-200
}

current_epoch_seconds() {
    if [[ -n "${EPOCHSECONDS:-}" ]]; then
        printf '%s' "${EPOCHSECONDS}"
        return 0
    fi
    date +%s
}

format_age() {
    local seconds="$1"

    if (( seconds < 60 )); then
        printf '%ds' "${seconds}"
        return 0
    fi

    printf '%dm' "$(( seconds / 60 ))"
}

# running_in_ci matches Build.runsInlineGates because GITHUB_ACTIONS alone does
# not identify a CI run.
running_in_ci() {
    if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
        return 1
    fi
    if [[ -z "${GITHUB_RUN_ID:-}" ]]; then
        return 1
    fi
    return 0
}

# Key value markers and release records

# read_kv_field extracts a key=value field from a plain text file without
# evaluating shell code.
read_kv_field() {
    local file_path="$1"
    local field_name="$2"
    local line

    if [[ ! -s "${file_path}" ]]; then
        return 1
    fi

    while IFS= read -r line; do
        if [[ "${line}" == "${field_name}="* ]]; then
            printf '%s' "${line#"${field_name}="}"
            return 0
        fi
    done < "${file_path}"

    return 1
}

read_marker_field() {
    read_kv_field "${MARKER_PATH}" "$1"
}

read_release_record_field() {
    read_kv_field "${RELEASE_RECORD_PATH}" "$1"
}

# Only the official repository publishes immutable releases. Mirrors and
# alternate repositories still need conditional archive requests.
official_release_source() {
    [[ "${SWIFT_MK_API_REPO}" == "agoodkind/swift-makefile" &&
        "${SWIFT_MK_RELEASE_BASE}" == "https://github.com" &&
        "${SWIFT_MK_CODELOAD_BASE}" == "https://codeload.github.com" ]]
}

write_marker() {
    local etag_value="$1"

    {
        printf 'ref=%s\n' "${SWIFT_MK_API_REF}"
        printf 'etag=%s\n' "${etag_value}"
        printf 'timestamp=%s\n' "$(current_epoch_seconds)"
        if official_release_source; then
            printf 'official_source=1\n'
        fi
        if running_in_ci; then
            printf 'run_id=%s\n' "${GITHUB_RUN_ID}"
        fi
    } > "${MARKER_PATH}"
}

# marker_is_recent rejects future timestamps so a backward clock jump cannot
# extend reuse.
marker_is_recent() {
    local recorded
    local now

    if ! recorded=$(read_marker_field "timestamp"); then
        return 1
    fi

    if [[ ! "${recorded}" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    now=$(current_epoch_seconds)
    if (( recorded > now )); then
        return 1
    fi

    (( now - recorded <= REUSE_WINDOW_SECONDS ))
}

# ci_snapshot_reusable checks whether .make already contains a validated
# snapshot from the current GITHUB_RUN_ID so later Make stages do not download
# .make again or reset its timestamps.
ci_snapshot_reusable() {
    local recorded_run_id=""
    local stored_ref=""
    local recorded_tag=""

    if ! running_in_ci; then
        return 1
    fi
    if ! assets_complete "${MAKE_DIR}"; then
        return 1
    fi

    recorded_run_id=$(read_marker_field "run_id" || printf '')
    if [[ -z "${recorded_run_id}" ]]; then
        return 1
    fi
    if [[ "${recorded_run_id}" != "${GITHUB_RUN_ID}" ]]; then
        return 1
    fi

    stored_ref=$(read_marker_field "ref" || printf '')
    if release_mode_selected; then
        recorded_tag=$(read_release_record_field "tag" || printf '')
        if [[ -n "${recorded_tag}" && "${stored_ref}" == "${recorded_tag}" ]]; then
            return 0
        fi
        return 1
    fi

    if [[ "${stored_ref}" == "${SWIFT_MK_API_REF}" ]]; then
        return 0
    fi
    return 1
}

# record_release skips writing an unchanged record so HTTP 304 responses do not
# modify .make.
record_release() {
    local tag="$1"
    local record

    record=$(printf 'repo=%s\ntag=%s' "${SWIFT_MK_API_REPO}" "${tag}")
    if [[ -f "${RELEASE_RECORD_PATH}" ]]; then
        if [[ "$(cat "${RELEASE_RECORD_PATH}")" == "${record}" ]]; then
            return 0
        fi
    fi

    if ! printf '%s\n' "${record}" > "${RELEASE_RECORD_PATH}"; then
        printf 'error: could not write %s\n' "${RELEASE_RECORD_PATH}" >&2
        return 1
    fi
}

clear_release_record() {
    if [[ ! -e "${RELEASE_RECORD_PATH}" ]]; then
        return 0
    fi

    if ! rm -f "${RELEASE_RECORD_PATH}"; then
        printf 'error: could not remove %s\n' "${RELEASE_RECORD_PATH}" >&2
        return 1
    fi
}

# Asset verification and staging

required_assets() {
    local module_name

    printf '%s\n' "swift.mk"
    printf '%s\n' "Package.swift"
    printf '%s\n' "scripts/swift-mk-build.sh"
    printf '%s\n' "scripts/swift-mk-bootstrap.sh"

    for module_name in ${SWIFT_MK_MODULES}; do
        printf '%s\n' "${module_name}"
    done
}

assets_complete() {
    local base_dir="$1"
    local asset_name
    local asset_path

    while IFS= read -r asset_name; do
        asset_path="${base_dir}/${asset_name}"
        if [[ ! -f "${asset_path}" ]]; then
            return 1
        fi
        if [[ ! -s "${asset_path}" ]]; then
            return 1
        fi
    done < <(required_assets)

    return 0
}

stage_fetch_and_verify() {
    local stage_root="$1"
    local stage_dir="$2"
    local url="${SWIFT_MK_CODELOAD_BASE}/${SWIFT_MK_API_REPO}/tar.gz/${SWIFT_MK_API_REF}"
    local curl_log="${stage_root}/curl.log"
    local tar_log="${stage_root}/tar.log"
    local status_code
    local curl_status=0
    local tar_status=0

    status_code=$(curl -sS --connect-timeout "${FETCH_CONNECT_TIMEOUT}" \
        --speed-limit "${FETCH_SPEED_LIMIT}" --speed-time "${FETCH_SPEED_TIME}" \
        --max-time "${FETCH_MAX_TIME}" \
        -D "${stage_root}/headers" \
        -o "${stage_root}/snapshot.tar.gz" -w '%{http_code}' \
        "${url}" 2>"${curl_log}") || curl_status=$?
    if [[ ${curl_status} -ne 0 ]]; then
        printf 'error: fetch failed (curl exit %d) for %s: %s\n' \
            "${curl_status}" "${url}" "$(stderr_sample "${curl_log}")" >&2
        return 1
    fi
    if [[ "${status_code}" != "200" ]]; then
        printf 'error: fetch returned HTTP %s for %s\n' "${status_code}" "${url}" >&2
        return 1
    fi

    if ! mkdir -p "${stage_dir}"; then
        printf 'error: could not create %s\n' "${stage_dir}" >&2
        return 1
    fi

    tar -xzf "${stage_root}/snapshot.tar.gz" -C "${stage_dir}" --strip-components 1 \
        2>"${tar_log}" || tar_status=$?
    if [[ ${tar_status} -ne 0 ]]; then
        printf 'error: tar extraction failed (exit %d): %s\n' \
            "${tar_status}" "$(stderr_sample "${tar_log}")" >&2
        return 1
    fi

    if ! assets_complete "${stage_dir}"; then
        printf 'error: fetched snapshot is missing a required asset\n' >&2
        return 1
    fi
    return 0
}

# install_renamed_configs copies bundled config dotfiles to the renamed paths
# swift.mk expects. Copy failures emit warnings instead of rolling back because
# swift.mk downloads missing config targets over the network.
install_renamed_configs() {
    local pair
    local source_name
    local target_path

    for pair in \
        ".swiftlint.yml:${MAKE_DIR}/swiftlint.yml" \
        ".swift-format:${MAKE_DIR}/swift-format.json" \
        ".periphery.yml:${MAKE_DIR}/periphery.yml" \
        "mise.toml:.config/mise/conf.d/swift-mk.toml"; do
        source_name="${pair%%:*}"
        target_path="${pair#*:}"

        if [[ ! -s "${MAKE_DIR}/${source_name}" ]]; then
            continue
        fi

        if ! mkdir -p "$(dirname "${target_path}")"; then
            printf 'warning: could not create %s for the renamed config copy; swift.mk will fetch %s over the network instead\n' \
                "$(dirname "${target_path}")" "${target_path}" >&2
            continue
        fi

        if ! cp "${MAKE_DIR}/${source_name}" "${target_path}"; then
            printf 'warning: could not copy %s to %s; swift.mk will fetch it over the network instead\n' \
                "${MAKE_DIR}/${source_name}" "${target_path}" >&2
        fi
    done
}

# install_from_stage stages the verified snapshot beside .make, copies live
# runtime state (matching snapshot_clear_engine in scripts/swift-mk-sync.sh),
# and swaps the staged tree into .make with mv. Every fallible step checks its
# exit status explicitly because bash suppresses set -e inside if conditions.
install_from_stage() {
    local stage_dir="$1"
    local next_dir="${MAKE_DIR}.next"
    local previous_dir="${MAKE_DIR}.previous"
    local stage_parent
    local cp_log
    local clear_log
    local preserve_list
    local preserve_log
    local cp_status=0
    local clear_status=0
    local preserved_path

    stage_parent="$(dirname "${stage_dir}")"
    cp_log="${stage_parent}/install-cp.log"
    clear_log="${stage_parent}/clear-stage.log"
    preserve_list="${stage_parent}/preserve.list"
    preserve_log="${stage_parent}/preserve.log"

    rm -rf "${next_dir}" "${previous_dir}" 2>"${clear_log}" || clear_status=$?
    if [[ ${clear_status} -ne 0 ]]; then
        printf 'error: could not clear stale staging directories %s and %s (rm exit %d): %s\n' \
            "${next_dir}" "${previous_dir}" "${clear_status}" "$(stderr_sample "${clear_log}")" >&2
        return 1
    fi

    if ! mkdir -p "${next_dir}"; then
        printf 'error: could not create staging directory %s\n' "${next_dir}" >&2
        return 1
    fi

    if [[ -d "${MAKE_DIR}" ]]; then
        # Capture find output and check its exit status before reading so a find
        # failure cannot silently drop build.lock during the swap.
        if ! find "${MAKE_DIR}" -mindepth 1 -maxdepth 1 \
            \( -name logs -o -name build.lock -o -name swift-mk -o -name swift-mk.key \
               -o -name swift-mk.release-tag -o -name libIndexStore.dylib \
               -o -name '*.bundle' \
               -o -name swift-mk-build -o -name dev -o -name .swift-mk-snapshot-ref \
               -o -name signing.xcconfig \
               -o -name swift.mk -o -name '*.log' \) -print0 \
            > "${preserve_list}" 2>"${preserve_log}"; then
            printf 'error: could not enumerate the runtime files to preserve (find failed): %s\n' \
                "$(stderr_sample "${preserve_log}")" >&2
            rm -rf "${next_dir}"
            return 1
        fi
        while IFS= read -r -d '' preserved_path; do
            if ! cp -R "${preserved_path}" "${next_dir}/"; then
                printf 'error: could not preserve %s while staging the engine tree\n' \
                    "${preserved_path}" >&2
                rm -rf "${next_dir}"
                return 1
            fi
        done < "${preserve_list}"
    fi

    cp -R "${stage_dir}/." "${next_dir}/" 2>"${cp_log}" || cp_status=$?
    if [[ ${cp_status} -ne 0 ]]; then
        printf 'error: staging the engine tree failed (cp exit %d): %s\n' \
            "${cp_status}" "$(stderr_sample "${cp_log}")" >&2
        rm -rf "${next_dir}"
        return 1
    fi

    # Best effort chmod because invoking a nonexecutable script fails loudly.
    find "${next_dir}/scripts" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true

    if ! assets_complete "${next_dir}"; then
        printf 'error: staged engine tree is missing a required asset after copy\n' >&2
        rm -rf "${next_dir}"
        return 1
    fi

    if [[ -d "${MAKE_DIR}" ]]; then
        if ! mv "${MAKE_DIR}" "${previous_dir}"; then
            printf 'error: could not move the current .make aside for the swap\n' >&2
            rm -rf "${next_dir}"
            return 1
        fi
    fi

    if ! mv "${next_dir}" "${MAKE_DIR}"; then
        printf 'error: could not swap the staged engine tree into .make\n' >&2
        if [[ -d "${previous_dir}" ]]; then
            mv "${previous_dir}" "${MAKE_DIR}"
        fi
        rm -rf "${next_dir}"
        return 1
    fi

    if ! assets_complete "${MAKE_DIR}"; then
        printf 'error: .make is missing a required asset after the swap\n' >&2
        if [[ -d "${previous_dir}" ]]; then
            rm -rf "${MAKE_DIR}"
            mv "${previous_dir}" "${MAKE_DIR}"
        fi
        return 1
    fi

    install_renamed_configs
    rm -rf "${previous_dir}"
    return 0
}

# Upstream validation and release discovery

# validate_upstream probes upstream with HEAD and If-None-Match so HTTP 304
# skips downloading the archive body. The array expansion remains safe under
# set -u in Bash 3.2.
validate_upstream() {
    local known_etag="$1"
    local log_path="$2"
    local status_code
    local curl_status=0
    local -a header_args=()

    if [[ -n "${known_etag}" ]]; then
        header_args=(-H "If-None-Match: ${known_etag}")
    fi

    status_code=$(curl -sS --head \
        --connect-timeout "${VALIDATION_CONNECT_TIMEOUT}" \
        --max-time "${VALIDATION_MAX_TIME}" \
        "${header_args[@]+"${header_args[@]}"}" \
        -o /dev/null -w '%{http_code}' \
        "${SWIFT_MK_CODELOAD_BASE}/${SWIFT_MK_API_REPO}/tar.gz/${SWIFT_MK_API_REF}" \
        2>"${log_path}") || curl_status=$?
    if [[ ${curl_status} -ne 0 ]]; then
        return "${curl_status}"
    fi
    printf '%s' "${status_code}"
}

serve_from_disk_with_warning() {
    local validate_status="$1"
    local log_path="$2"
    local recorded
    local etag_value
    local now

    recorded=$(read_marker_field "timestamp")
    etag_value=$(read_marker_field "etag" || printf 'unknown')
    now=$(current_epoch_seconds)

    printf '%s\n' "swift-mk: upstream unreachable; serving the .make snapshot validated $(format_age $(( now - recorded ))) ago (etag ${etag_value}); validation curl exit ${validate_status}: $(stderr_sample "${log_path}"). Check network access to ${SWIFT_MK_CODELOAD_BASE}" >&2
}

# release_mode_selected enables prebuilt Darwin arm64 engine binaries on the
# unpinned default ref.
release_mode_selected() {
    if [[ "$(uname -s)" != "Darwin" ]]; then
        return 1
    fi
    if [[ "$(uname -m)" != "arm64" ]]; then
        return 1
    fi
    if [[ -n "${SWIFT_MK_DEV_DIR}" ]]; then
        return 1
    fi
    if [[ -n "${SWIFT_MK_BUILD_REPO}" ]]; then
        return 1
    fi
    if [[ "${SWIFT_MK_API_REF}" != "${DEFAULT_API_REF}" ]]; then
        return 1
    fi
    if [[ "${SWIFT_MK_API_REF_PINNED}" == "1" ]]; then
        return 1
    fi
    return 0
}

# resolve_latest_release_tag follows GitHub's /releases/latest redirect to avoid
# REST API rate limits and writes failure details to reason_path.
resolve_latest_release_tag() {
    local log_path="$1"
    local reason_path="$2"
    local url="${SWIFT_MK_RELEASE_BASE}/${SWIFT_MK_API_REPO}/releases/latest"
    local response
    local curl_status=0
    local status_code
    local location
    local tag

    response=$(curl -sS --head --connect-timeout "${FETCH_CONNECT_TIMEOUT}" \
        --max-time "${FETCH_MAX_TIME}" \
        -o /dev/null -w '%{http_code} %{redirect_url}' \
        "${url}" 2>"${log_path}") || curl_status=$?
    if [[ ${curl_status} -ne 0 ]]; then
        printf 'latest release lookup failed (curl exit %d) for %s: %s' \
            "${curl_status}" "${url}" "$(stderr_sample "${log_path}")" > "${reason_path}"
        return 1
    fi

    status_code="${response%% *}"
    location="${response#* }"
    if [[ "${status_code}" != "${HTTP_FOUND_STATUS}" ]]; then
        printf 'latest release lookup returned HTTP %s for %s' \
            "${status_code}" "${url}" > "${reason_path}"
        return 1
    fi

    tag="${location##*/releases/tag/}"
    if [[ "${tag}" == "${location}" ]]; then
        printf 'latest release lookup for %s redirected to %s, which does not name a release tag' \
            "${url}" "${location}" > "${reason_path}"
        return 1
    fi
    if [[ ! "${tag}" =~ ${RELEASE_TAG_PATTERN} ]]; then
        printf 'latest release lookup for %s redirected to %s, which does not name a release tag' \
            "${url}" "${location}" > "${reason_path}"
        return 1
    fi
    printf '%s' "${tag}"
}

recorded_release_reusable() {
    local latest_tag="${1:-}"
    local recorded_repo
    local recorded_tag
    local installed_tag
    local marker_ref

    if running_in_ci; then
        return 1
    fi
    if [[ ! -f "${INSTALLED_RELEASE_TAG_PATH}" ]]; then
        return 1
    fi

    if ! recorded_repo=$(read_release_record_field "repo"); then
        return 1
    fi
    if ! recorded_tag=$(read_release_record_field "tag"); then
        return 1
    fi
    if [[ "${recorded_repo}" != "${SWIFT_MK_API_REPO}" ]]; then
        return 1
    fi
    if [[ -z "${recorded_tag}" ]]; then
        return 1
    fi

    installed_tag=$(cat "${INSTALLED_RELEASE_TAG_PATH}")
    if [[ "${installed_tag}" != "${recorded_tag}" ]]; then
        return 1
    fi
    marker_ref=$(read_marker_field "ref" || printf '')
    if [[ "${marker_ref}" != "${recorded_tag}" ]]; then
        return 1
    fi

    if ! assets_complete "${MAKE_DIR}"; then
        return 1
    fi
    if [[ -z "${latest_tag}" ]]; then
        # Offline reuse still requires a recent snapshot.
        marker_is_recent
        return
    fi
    [[ "${recorded_tag}" == "${latest_tag}" &&
        "$(read_marker_field official_source)" == "1" ]] && official_release_source
}

serve_recorded_release_with_warning() {
    local reason="$1"
    local recorded
    local recorded_tag
    local now

    recorded=$(read_marker_field "timestamp")
    recorded_tag=$(read_release_record_field "tag")
    now=$(current_epoch_seconds)

    printf 'swift-mk: %s; serving release %s from .make, provisioned %s ago\n' \
        "${reason}" "${recorded_tag}" "$(format_age $(( now - recorded )))" >&2
}

# Provisioning and entry point

# provision runs staging inside a subshell so its EXIT trap removes stage_root
# once when the subshell exits.
provision() {
    local stage_root
    local stage_dir
    local etag_value
    (
        stage_root=$(mktemp -d "${TMPDIR:-/tmp}/swift-mk-stage.XXXXXXXX") || exit 1
        trap 'rm -rf "${stage_root}"' EXIT

        stage_dir="${stage_root}/tree"
        if ! stage_fetch_and_verify "${stage_root}" "${stage_dir}"; then
            exit 1
        fi

        etag_value=$(awk 'tolower($1) == "etag:" { print $2 }' "${stage_root}/headers" | tr -d '\r' | tail -n 1)

        if ! install_from_stage "${stage_dir}"; then
            exit 1
        fi

        if [[ -z "${etag_value}" ]]; then
            printf 'swift-mk: warning: upstream response for %s carried no ETag header; validation is disabled until it does, downloading unconditionally each run\n' \
                "${SWIFT_MK_API_REF}" >&2
        else
            write_marker "${etag_value}"
        fi
    )
}

ensure_snapshot() {
    local known_etag=""
    local status_code=""
    local stored_ref=""
    local validate_status=0
    local validation_log=""

    if ! running_in_ci; then
        if assets_complete "${MAKE_DIR}"; then
            stored_ref=$(read_marker_field "ref" || printf '')
            if [[ "${stored_ref}" == "${SWIFT_MK_API_REF}" ]]; then
                known_etag=$(read_marker_field "etag" || printf '')
            fi
        fi
    fi

    if [[ -n "${known_etag}" ]]; then
        if ! validation_log=$(mktemp "${TMPDIR:-/tmp}/swift-mk-validate.XXXXXXXX"); then
            printf 'error: could not create a temporary file for validation (mktemp failed); check TMPDIR access\n' >&2
            return 1
        fi
        status_code=$(validate_upstream "${known_etag}" "${validation_log}") || validate_status=$?
        if [[ "${status_code}" == "304" ]]; then
            rm -f "${validation_log}"
            return 0
        fi
    fi

    if ! running_in_ci; then
        if [[ -n "${known_etag}" && -z "${status_code}" ]]; then
            if marker_is_recent; then
                serve_from_disk_with_warning "${validate_status}" "${validation_log}"
                rm -f "${validation_log}"
                return 0
            fi
        fi
    fi

    if [[ -n "${validation_log}" ]]; then
        if [[ -z "${status_code}" ]]; then
            printf 'swift-mk: validation curl exit %d: %s; falling through to a full provision\n' \
                "${validate_status}" "$(stderr_sample "${validation_log}")" >&2
        fi
        rm -f "${validation_log}"
    fi

    if provision; then
        return 0
    fi

    printf '%s\n' "error: could not provision the swift-makefile engine snapshot. Set SWIFT_MK_DEV_DIR, or check network access to ${SWIFT_MK_CODELOAD_BASE}" >&2
    return 1
}

main() {
    local release_tag=""
    local lookup_log=""
    local lookup_reason=""
    local reason_text=""

    mkdir -p "${MAKE_DIR}"

    if ! acquire_lock; then
        return 1
    fi
    trap release_lock EXIT

    if [[ -n "${SWIFT_MK_DEV_DIR}" ]]; then
        return 0
    fi

    if [[ "${_SWIFT_MK_PROVISIONED:-}" == "1" ]]; then
        if assets_complete "${MAKE_DIR}"; then
            return 0
        fi
        printf '%s\n' "error: engine snapshot is missing a required asset" >&2
        return 1
    fi

    if ci_snapshot_reusable; then
        return 0
    fi

    if release_mode_selected; then
        if ! lookup_log=$(mktemp "${TMPDIR:-/tmp}/swift-mk-release-lookup.XXXXXXXX"); then
            printf 'error: could not create a temporary file for the release lookup (mktemp failed); check TMPDIR access\n' >&2
            return 1
        fi
        lookup_reason="${lookup_log}.reason"
        if ! release_tag=$(resolve_latest_release_tag "${lookup_log}" "${lookup_reason}"); then
            reason_text=$(cat "${lookup_reason}")
            rm -f "${lookup_log}" "${lookup_reason}"
            if recorded_release_reusable; then
                serve_recorded_release_with_warning "${reason_text}"
                return 0
            fi
            printf 'error: %s\n' "${reason_text}" >&2
            return 1
        fi
        rm -f "${lookup_log}" "${lookup_reason}"
        if recorded_release_reusable "${release_tag}"; then
            return 0
        fi
        SWIFT_MK_API_REF="${release_tag}"
    else
        if ! clear_release_record; then
            return 1
        fi
        if [[ "${SWIFT_MK_SNAPSHOT_FRESH}" == "1" ]]; then
            return 0
        fi
    fi

    if ! ensure_snapshot; then
        return 1
    fi
    if [[ -n "${release_tag}" ]]; then
        record_release "${release_tag}"
        return
    fi
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    reexec_from_temp_copy "$@"
    main "$@"
fi
