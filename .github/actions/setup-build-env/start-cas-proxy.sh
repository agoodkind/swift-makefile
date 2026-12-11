#!/usr/bin/env bash
set -euo pipefail

# Starts a local gha-mac-broker cas-proxy daemon so Xcode and SwiftPM builds can
# share a remote LLVM compilation cache over a runner-local Unix domain socket.
#
# Self-hosted pool VMs run the mounted broker binary against the host LAN gateway
# on port 8081. GitHub-hosted runners probe LOCAL_POOL_CAPACITY_URL first, verify
# the downloaded gha-mac-broker tarball against checksums.txt, and start the proxy
# against that HTTPS origin.
#
# Caller: .github/actions/setup-build-env/action.yml ("Start remote CAS proxy").
# Required env: GITHUB_ENV.
# Optional env: SWIFT_MK_POOL, SWIFT_MK_POOL_CACHE_ROOT, CACHE_PROFILE, IS_FORK_PR,
#   LOCAL_POOL_CAPACITY_URL, CAPACITY_TOKEN, SWIFT_MK_CAS_BROKER_CACHE_DIR,
#   SWIFT_MK_CAS_PORT, SWIFT_MK_CAS_SOCKET_PATH, SWIFT_MK_BROKER_RELEASE_BASE,
#   RUNNER_TEMP.
# Output: Appends SWIFT_MK_CAS_REMOTE_SERVICE_PATH to GITHUB_ENV when ready.
# Exit: Always exits 0; skips cleanly if prerequisites fail or the proxy times out.

readonly ENV_FILE="${GITHUB_ENV:?GITHUB_ENV is required}"
readonly IS_POOL="${SWIFT_MK_POOL:-}"
readonly POOL_CACHE_ROOT="${SWIFT_MK_POOL_CACHE_ROOT:-}"
readonly CACHE_PROFILE="${CACHE_PROFILE:-safe}"
readonly IS_FORK_PR="${IS_FORK_PR:-false}"
readonly CAPACITY_URL="${LOCAL_POOL_CAPACITY_URL:-}"
readonly CAPACITY_TOKEN="${CAPACITY_TOKEN:-}"
readonly BROKER_CACHE_DIR="${SWIFT_MK_CAS_BROKER_CACHE_DIR:-${HOME}/.cache/swift-mk/gha-mac-broker}"
readonly POOL_CAS_PORT="${SWIFT_MK_CAS_PORT:-8081}"
readonly BROKER_RELEASE_BASE="${SWIFT_MK_BROKER_RELEASE_BASE:-https://github.com/agoodkind/gha-mac-broker/releases/latest/download}"

readonly READY_POLL_LIMIT=50
readonly READY_POLL_INTERVAL="0.1"
readonly PROBE_TIMEOUT_SECONDS=5
readonly DOWNLOAD_CONNECT_TIMEOUT=10
readonly DOWNLOAD_MAX_TIME=60
readonly KV_GET_VALUE_PATH="/compilation_cache_service.keyvalue.v1.KeyValueDB/GetValue"

log() {
    printf 'cas-proxy: %s\n' "$*" >&2
}

pool_gateway_ip() {
    local route_output

    if ! route_output="$(route -n get default 2>/dev/null)"; then
        return 1
    fi

    awk '$1 == "gateway:" { print $2; exit }' <<< "${route_output}"
}

# Example: https://broker.example/capacity?repo=owner/name -> https://broker.example
url_origin() {
    local raw_url="$1"

    if [[ "${raw_url}" =~ ^([A-Za-z][A-Za-z0-9+.-]*://[^/?#]+) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi

    return 1
}

probe_remote_cas() {
    local upstream_url="$1"
    local target_url="${upstream_url}${KV_GET_VALUE_PATH}"
    local auth_config
    local http_code=""
    local -a curl_args=(
        -sS
        --connect-timeout "${PROBE_TIMEOUT_SECONDS}"
        --max-time "${PROBE_TIMEOUT_SECONDS}"
        -K -
        -X POST
        -H "Content-Type: application/json"
        --data "{}"
        -o /dev/null
        -w "%{http_code}"
        "${target_url}"
    )

    auth_config="header = \"Authorization: Bearer ${CAPACITY_TOKEN}\""
    if ! http_code="$(curl "${curl_args[@]}" 2>/dev/null <<< "${auth_config}")"; then
        log "remote CAS POST probe failed for ${upstream_url}; skipping"
        return 1
    fi

    if [[ "${http_code}" != "200" ]]; then
        log "remote CAS POST probe returned HTTP ${http_code} for ${upstream_url}; skipping"
        return 1
    fi
}

download_release_file() {
    local filename="$1"
    local destination="$2"
    local source_url="${BROKER_RELEASE_BASE}/${filename}"
    local -a curl_args=(
        -fsSL
        --connect-timeout "${DOWNLOAD_CONNECT_TIMEOUT}"
        --max-time "${DOWNLOAD_MAX_TIME}"
        -o "${destination}"
        "${source_url}"
    )

    if ! curl "${curl_args[@]}" 2>/dev/null; then
        log "could not download ${filename}; skipping"
        return 1
    fi
}

verify_sha256() {
    local checksums_path="$1"
    local asset_name="$2"
    local file_path="$3"
    local expected_digest
    local shasum_output
    local actual_digest

    expected_digest="$(awk -v name="${asset_name}" '$2 == name { print $1; exit }' "${checksums_path}")"
    if [[ -z "${expected_digest}" ]]; then
        log "checksums.txt did not list ${asset_name}; skipping"
        return 1
    fi

    shasum_output="$(shasum -a 256 "${file_path}")"
    actual_digest="${shasum_output%% *}"
    if [[ "${actual_digest}" != "${expected_digest}" ]]; then
        log "checksum mismatch for ${asset_name}; skipping"
        return 1
    fi
}

install_hosted_broker() {
    local work_dir="$1"
    local cached_bin="${BROKER_CACHE_DIR}/gha-mac-broker"
    local arch_name
    local asset_name
    local tarball_path
    local checksums_path
    local extract_dir

    if [[ -x "${cached_bin}" ]]; then
        printf '%s\n' "${cached_bin}"
        return 0
    fi

    case "$(uname -m)" in
        arm64 | aarch64)
            arch_name="arm64"
            ;;
        x86_64 | amd64)
            arch_name="amd64"
            ;;
        *)
            log "unsupported Darwin architecture; skipping"
            return 1
            ;;
    esac

    asset_name="gha-mac-broker_darwin_${arch_name}.tar.gz"
    tarball_path="${work_dir}/${asset_name}"
    checksums_path="${work_dir}/checksums.txt"
    extract_dir="${work_dir}/extract"

    if ! download_release_file "checksums.txt" "${checksums_path}"; then
        return 1
    fi
    if ! download_release_file "${asset_name}" "${tarball_path}"; then
        return 1
    fi
    if ! verify_sha256 "${checksums_path}" "${asset_name}" "${tarball_path}"; then
        return 1
    fi

    mkdir -p "${extract_dir}" "${BROKER_CACHE_DIR}"
    if ! tar -xzf "${tarball_path}" -C "${extract_dir}" 2>/dev/null; then
        log "could not extract ${asset_name}; skipping"
        return 1
    fi

    if [[ ! -x "${extract_dir}/gha-mac-broker" ]]; then
        log "extracted archive did not contain executable gha-mac-broker; skipping"
        return 1
    fi

    mv "${extract_dir}/gha-mac-broker" "${cached_bin}"
    printf '%s\n' "${cached_bin}"
}

launch_proxy() {
    local broker_bin="$1"
    local upstream_url="$2"
    local work_dir="$3"
    local run_slug="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$"
    local default_socket="/tmp/swift-mk-cas-${run_slug}.sock"
    local socket_path="${SWIFT_MK_CAS_SOCKET_PATH:-${default_socket}}"
    local ready_file="${work_dir}/cas-proxy.ready"
    local fallback_dir="${work_dir}/fallback-cas"
    local log_file="${work_dir}/cas-proxy.log"
    local token_file="${work_dir}/cas-token"
    local proxy_pid
    local attempt=0
    local -a proxy_args=(
        cas-proxy
        -socket "${socket_path}"
        -upstream "${upstream_url}"
        -ready-file "${ready_file}"
        -fallback-dir "${fallback_dir}"
    )

    mkdir -p "${fallback_dir}"
    rm -f "${ready_file}" "${socket_path}"

    if [[ -n "${CAPACITY_TOKEN}" ]]; then
        install -m 600 /dev/null "${token_file}"
        printf '%s\n' "${CAPACITY_TOKEN}" > "${token_file}"
        proxy_args+=(-token-file "${token_file}")
    fi

    nohup "${broker_bin}" "${proxy_args[@]}" </dev/null >"${log_file}" 2>&1 &
    proxy_pid=$!

    while (( attempt < READY_POLL_LIMIT )); do
        if [[ -f "${ready_file}" ]]; then
            break
        fi
        if ! kill -0 "${proxy_pid}" 2>/dev/null; then
            break
        fi
        sleep "${READY_POLL_INTERVAL}"
        attempt=$(( attempt + 1 ))
    done
    rm -f "${token_file}"

    if [[ -f "${ready_file}" && -e "${socket_path}" ]]; then
        printf 'SWIFT_MK_CAS_REMOTE_SERVICE_PATH=%s\n' "${socket_path}" >> "${ENV_FILE}"
        log "ready at ${socket_path} (upstream=${upstream_url}, pid=${proxy_pid})"
        return 0
    fi

    # Stopping an unready proxy is best effort.
    kill "${proxy_pid}" 2>/dev/null || true
    rm -f "${socket_path}"
    log "proxy did not become ready within 5s; continuing without remote CAS"
}

start_pool_proxy() {
    local work_dir="$1"
    local broker_bin="${POOL_CACHE_ROOT}/bin/gha-mac-broker"
    local gateway_ip
    local upstream_url

    if [[ -z "${POOL_CACHE_ROOT}" || ! -x "${broker_bin}" ]]; then
        log "pool broker binary absent at ${broker_bin}; skipping"
        return 0
    fi

    if ! gateway_ip="$(pool_gateway_ip)" || [[ -z "${gateway_ip}" ]]; then
        log "could not discover pool default gateway; skipping"
        return 0
    fi

    upstream_url="http://${gateway_ip}:${POOL_CAS_PORT}"
    launch_proxy "${broker_bin}" "${upstream_url}" "${work_dir}"
}

start_hosted_proxy() {
    local work_dir="$1"
    local upstream_url
    local broker_bin

    if [[ -z "${CAPACITY_TOKEN}" || -z "${CAPACITY_URL}" ]]; then
        return 0
    fi

    if ! upstream_url="$(url_origin "${CAPACITY_URL}")"; then
        log "could not derive origin from ${CAPACITY_URL}; skipping"
        return 0
    fi

    if ! probe_remote_cas "${upstream_url}"; then
        return 0
    fi

    if ! broker_bin="$(install_hosted_broker "${work_dir}")"; then
        return 0
    fi

    launch_proxy "${broker_bin}" "${upstream_url}" "${work_dir}"
}

main() {
    local temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
    local work_dir="${temp_root}/swift-mk-cas-proxy-$$"

    if [[ "${CACHE_PROFILE}" == "off" || "${IS_FORK_PR}" == "true" ]]; then
        exit 0
    fi

    mkdir -p "${temp_root}"
    rm -rf "${work_dir}"
    mkdir -m 700 "${work_dir}"

    if [[ "${IS_POOL}" == "1" ]]; then
        start_pool_proxy "${work_dir}"
        exit 0
    fi

    start_hosted_proxy "${work_dir}"
}

main "$@"
