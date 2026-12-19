#!/usr/bin/env bash
set -euo pipefail

# Starts `gha-mac-broker cas-proxy` for the swift-mk source build. This script is
# shell because it runs before the swift-mk binary exists.
# Caller: .github/actions/setup-build-env/action.yml ("Start remote CAS proxy before
#   the swift-mk build").
# Required env: GITHUB_ENV, RUNNER_TEMP.
# Optional env: CACHE_PROFILE, IS_FORK_PR, SWIFT_MK_POOL, SWIFT_MK_POOL_CACHE_ROOT,
#   SWIFT_MK_CAS_PORT, LOCAL_POOL_CAPACITY_URL, CAPACITY_TOKEN,
#   SWIFT_MK_CAS_BROKER_CACHE_DIR, SWIFT_MK_BROKER_RELEASE_BASE,
#   SWIFT_MK_CAS_SOCKET_PATH, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT.
# Exports SWIFT_MK_CAS_REMOTE_SERVICE_PATH to GITHUB_ENV when the proxy is ready.
# Exits 0 without a proxy when a precondition is absent.

readonly ENV_FILE="${GITHUB_ENV:?GITHUB_ENV is required}"
readonly TEMP_ROOT="${RUNNER_TEMP:?RUNNER_TEMP is required}"
readonly WORK_DIR="${TEMP_ROOT}/swift-mk-cas-proxy-$$"
readonly KV_GET_VALUE_PATH="/compilation_cache_service.keyvalue.v1.KeyValueDB/GetValue"
readonly DEFAULT_RELEASE_BASE="https://github.com/agoodkind/gha-mac-broker/releases/latest/download"
readonly DEFAULT_POOL_PORT="8081"
readonly PROBE_TIMEOUT_SECONDS=5
readonly DOWNLOAD_CONNECT_TIMEOUT_SECONDS=10
readonly DOWNLOAD_MAX_TIMEOUT_SECONDS=60
readonly READY_POLL_LIMIT=50
readonly READY_POLL_INTERVAL_SECONDS="0.1"

BROKER_BIN=""
UPSTREAM_URL=""

skip() {
    printf 'cas-proxy: %s; skipping\n' "$1"
    exit 0
}

resolve_pool_broker() {
    local pool_cache_root="${SWIFT_MK_POOL_CACHE_ROOT:-}"
    local route_output
    local gateway_ip

    BROKER_BIN="${pool_cache_root}/bin/gha-mac-broker"
    if [[ -z "${pool_cache_root}" || ! -x "${BROKER_BIN}" ]]; then
        skip "pool broker binary absent at ${BROKER_BIN}"
    fi
    if ! route_output="$(route -n get default)"; then
        skip "could not read the pool default route"
    fi
    gateway_ip="$(awk '$1 == "gateway:" { print $2; exit }' <<< "${route_output}")"
    if [[ -z "${gateway_ip}" ]]; then
        skip "could not discover pool default gateway"
    fi
    UPSTREAM_URL="http://${gateway_ip}:${SWIFT_MK_CAS_PORT:-${DEFAULT_POOL_PORT}}"
}

probe_hosted_upstream() {
    local probe_status

    if ! probe_status="$(
        printf 'header = "Authorization: Bearer %s"\n' "${CAPACITY_TOKEN}" \
            | curl --silent --show-error --config - \
                --output /dev/null --write-out '%{http_code}' \
                --max-time "${PROBE_TIMEOUT_SECONDS}" \
                --request POST --header 'Content-Type: application/json' --data '{}' \
                "${UPSTREAM_URL}${KV_GET_VALUE_PATH}"
    )"; then
        skip "remote CAS POST probe failed for ${UPSTREAM_URL}"
    fi
    if [[ "${probe_status}" != "200" ]]; then
        skip "remote CAS POST probe returned HTTP ${probe_status} for ${UPSTREAM_URL}"
    fi
}

download_release_asset() {
    local release_base="$1"
    local file_name="$2"

    if ! curl --silent --show-error --fail --location \
        --connect-timeout "${DOWNLOAD_CONNECT_TIMEOUT_SECONDS}" \
        --max-time "${DOWNLOAD_MAX_TIMEOUT_SECONDS}" \
        --output "${WORK_DIR}/${file_name}" \
        "${release_base%/}/${file_name}"; then
        skip "could not download ${file_name}"
    fi
}

install_hosted_broker() {
    local cache_dir="${SWIFT_MK_CAS_BROKER_CACHE_DIR:-${HOME}/.cache/swift-mk/gha-mac-broker}"
    local release_base="${SWIFT_MK_BROKER_RELEASE_BASE:-${DEFAULT_RELEASE_BASE}}"
    local extract_dir="${WORK_DIR}/extract"
    local machine
    local arch_name
    local asset_name
    local expected_digest
    local actual_digest

    BROKER_BIN="${cache_dir}/gha-mac-broker"
    if [[ -x "${BROKER_BIN}" ]]; then
        return
    fi
    machine="$(uname -m)"
    case "${machine}" in
        arm64 | aarch64) arch_name="arm64" ;;
        x86_64 | amd64) arch_name="amd64" ;;
        *) skip "unsupported Darwin architecture ${machine}" ;;
    esac
    asset_name="gha-mac-broker_darwin_${arch_name}.tar.gz"
    download_release_asset "${release_base}" "checksums.txt"
    download_release_asset "${release_base}" "${asset_name}"
    expected_digest="$(
        awk -v asset="${asset_name}" '$2 == asset { print tolower($1); exit }' \
            "${WORK_DIR}/checksums.txt"
    )"
    if [[ -z "${expected_digest}" ]]; then
        skip "checksums.txt did not list ${asset_name}"
    fi
    actual_digest="$(shasum -a 256 "${WORK_DIR}/${asset_name}" | awk '{ print tolower($1) }')"
    if [[ "${actual_digest}" != "${expected_digest}" ]]; then
        skip "checksum mismatch for ${asset_name}"
    fi
    mkdir -p "${extract_dir}" "${cache_dir}"
    if ! tar -xzf "${WORK_DIR}/${asset_name}" -C "${extract_dir}"; then
        skip "could not extract ${asset_name}"
    fi
    if [[ ! -x "${extract_dir}/gha-mac-broker" ]]; then
        skip "extracted archive did not contain executable gha-mac-broker"
    fi
    mv -f "${extract_dir}/gha-mac-broker" "${BROKER_BIN}"
}

resolve_hosted_broker() {
    local capacity_url="${LOCAL_POOL_CAPACITY_URL:-}"

    if [[ -z "${CAPACITY_TOKEN:-}" || -z "${capacity_url}" ]]; then
        skip "hosted CAS coordinates absent"
    fi
    if [[ ! "${capacity_url}" =~ ^(https?://[^/?#]+) ]]; then
        skip "could not derive origin from ${capacity_url}"
    fi
    UPSTREAM_URL="${BASH_REMATCH[1]}"
    probe_hosted_upstream
    install_hosted_broker
}

launch_proxy() {
    local default_socket="/tmp/swift-mk-cas-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$.sock"
    local socket_path="${SWIFT_MK_CAS_SOCKET_PATH:-${default_socket}}"
    local ready_file="${WORK_DIR}/cas-proxy.ready"
    local fallback_dir="${WORK_DIR}/fallback-cas"
    local log_file="${WORK_DIR}/cas-proxy.log"
    local token_file="${WORK_DIR}/cas-token"
    local proxy_pid
    local poll_count=0
    local -a proxy_args

    mkdir -p "${fallback_dir}"
    rm -f "${ready_file}" "${socket_path}"
    proxy_args=(
        cas-proxy
        -socket "${socket_path}"
        -upstream "${UPSTREAM_URL}"
        -ready-file "${ready_file}"
        -fallback-dir "${fallback_dir}"
    )
    if [[ -n "${CAPACITY_TOKEN:-}" ]]; then
        printf '%s\n' "${CAPACITY_TOKEN}" > "${token_file}"
        proxy_args+=(-token-file "${token_file}")
    fi

    nohup "${BROKER_BIN}" "${proxy_args[@]}" < /dev/null > "${log_file}" 2>&1 &
    proxy_pid=$!
    while [[ ! -e "${ready_file}" && "${poll_count}" -lt "${READY_POLL_LIMIT}" ]]; do
        if ! kill -0 "${proxy_pid}" 2> /dev/null; then
            break
        fi
        sleep "${READY_POLL_INTERVAL_SECONDS}"
        poll_count=$((poll_count + 1))
    done
    rm -f "${token_file}"

    if [[ ! -e "${ready_file}" || ! -S "${socket_path}" ]]; then
        # Stopping the proxy is best effort. The proxy may already have exited.
        kill "${proxy_pid}" 2> /dev/null || true
        rm -f "${socket_path}"
        printf 'cas-proxy: proxy did not become ready within 5s; its log follows\n'
        cat "${log_file}"
        skip "continuing without remote CAS"
    fi
    printf 'SWIFT_MK_CAS_REMOTE_SERVICE_PATH=%s\n' "${socket_path}" >> "${ENV_FILE}"
    printf 'cas-proxy: ready at %s (upstream=%s, pid=%s)\n' \
        "${socket_path}" "${UPSTREAM_URL}" "${proxy_pid}"
}

main() {
    local cache_profile="${CACHE_PROFILE:-safe}"
    local is_fork_pr="${IS_FORK_PR:-false}"

    if [[ "${cache_profile}" == "off" || "${is_fork_pr}" == "true" ]]; then
        skip "profile=${cache_profile} fork=${is_fork_pr}"
    fi
    # The work directory stores the proxy token file.
    umask 077
    mkdir -p "${WORK_DIR}"
    if [[ "${SWIFT_MK_POOL:-}" == "1" ]]; then
        resolve_pool_broker
    else
        resolve_hosted_broker
    fi
    launch_proxy
}

main "$@"
