#!/usr/bin/env bash
set -euo pipefail

# Starts a local gha-mac-broker cas-proxy daemon for remote LLVM CAS caching.
#
# Purpose:
#   Provides a local Unix domain socket for Apple's libToolchainCASPlugin.dylib
#   by starting `gha-mac-broker cas-proxy` in the background and exporting
#   SWIFT_MK_CAS_REMOTE_SERVICE_PATH to GITHUB_ENV. On self-hosted Tart pool
#   VMs, discovers the host gateway dynamically from the default route and uses
#   the shared broker binary. On non-fork GitHub-hosted macOS runners, derives
#   the upstream origin from LOCAL_POOL_CAPACITY_URL, probes POST reachability
#   so network or WAF errors never break CI, downloads and verifies
#   gha-mac-broker when needed, and starts the proxy.
#
# Caller:
#   .github/actions/setup-build-env/action.yml (step "Start remote CAS proxy")
#
# Required environment variables:
#   GITHUB_ENV  Path to the GitHub Actions environment file.
#
# Optional environment variables:
#   SWIFT_MK_POOL                  Set to "1" on self-hosted pool VMs.
#   SWIFT_MK_POOL_CACHE_ROOT       Shared pool cache mount root
#                                  (default: /Volumes/My Shared Files/cache).
#   CACHE_PROFILE                  Cache profile; "off" skips remote CAS.
#   IS_FORK_PR                     "true" on fork pull requests; skips remote CAS.
#   LOCAL_POOL_CAPACITY_URL        Capacity endpoint URL used to derive the
#                                  remote broker origin on hosted runners.
#   CAPACITY_TOKEN                 Bearer token for remote CAS authentication.
#   SWIFT_MK_CAS_BROKER_CACHE_DIR  Directory caching downloaded gha-mac-broker
#                                  on hosted runners
#                                  (default: "${HOME}/.cache/swift-mk/gha-mac-broker").
#   SWIFT_MK_CAS_PORT              Pool host broker HTTP port (default: 8081).
#   SWIFT_MK_CAS_SOCKET_PATH       Optional override for the Unix socket path.
#   SWIFT_MK_BROKER_RELEASE_BASE   Override base URL for gha-mac-broker releases.
#   RUNNER_TEMP                    GitHub Actions runner temporary directory.
#   TMPDIR                         Fallback temporary directory.
#   GITHUB_RUN_ID                  Run identifier used to scope the socket name.
#   GITHUB_RUN_ATTEMPT             Run attempt used to scope the socket name.
#
# Outputs written to GITHUB_ENV:
#   SWIFT_MK_CAS_REMOTE_SERVICE_PATH  Path to the listening Unix domain socket
#                                     when the proxy reaches readiness.
#
# Exit codes:
#   0   Proxy started and exported, or skipped cleanly when unavailable.
#   1   Required GITHUB_ENV is unset.

readonly ENV_FILE="${GITHUB_ENV:?GITHUB_ENV is required}"
readonly IS_POOL="${SWIFT_MK_POOL:-}"
readonly POOL_CACHE_ROOT="${SWIFT_MK_POOL_CACHE_ROOT:-/Volumes/My Shared Files/cache}"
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

discover_pool_gateway() {
    local route_output
    local key
    local value

    if ! route_output="$(route -n get default 2>/dev/null)"; then
        return 1
    fi

    while IFS=':' read -r key value; do
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        if [[ "${key}" == "gateway" ]]; then
            value="${value#"${value%%[![:space:]]*}"}"
            value="${value%"${value##*[![:space:]]}"}"
            if [[ -n "${value}" ]]; then
                printf '%s\n' "${value}"
                return 0
            fi
        fi
    done <<< "${route_output}"

    return 1
}

format_pool_upstream_url() {
    local gateway="$1"

    if [[ "${gateway}" == *:* ]]; then
        printf 'http://[%s]:%s\n' "${gateway}" "${POOL_CAS_PORT}"
        return 0
    fi
    printf 'http://%s:%s\n' "${gateway}" "${POOL_CAS_PORT}"
}

derive_origin_from_url() {
    local url="$1"
    local scheme
    local remainder
    local authority

    if [[ "${url}" != *"://"* ]]; then
        return 1
    fi
    scheme="${url%%://*}"
    remainder="${url#*://}"
    authority="${remainder%%/*}"
    authority="${authority%%\?*}"
    authority="${authority%%#*}"
    if [[ -z "${scheme}" ]]; then
        return 1
    fi
    if [[ -z "${authority}" ]]; then
        return 1
    fi
    printf '%s://%s\n' "${scheme}" "${authority}"
}

detect_darwin_arch() {
    local machine_name

    machine_name="$(uname -m)"
    case "${machine_name}" in
        arm64 | aarch64)
            printf 'arm64\n'
            ;;
        x86_64 | amd64)
            printf 'amd64\n'
            ;;
        *)
            return 1
            ;;
    esac
}

probe_remote_cas_endpoint() {
    local upstream_url="$1"
    local work_dir="$2"
    local curl_config="${work_dir}/probe.curl"
    local probe_url="${upstream_url}${KV_GET_VALUE_PATH}"
    local http_code=""

    (
        umask 077
        if [[ -n "${CAPACITY_TOKEN}" ]]; then
            printf 'header = "Authorization: Bearer %s"\n' "${CAPACITY_TOKEN}" > "${curl_config}"
        else
            : > "${curl_config}"
        fi
    )

    if ! http_code="$(
        curl -sS \
            --connect-timeout "${PROBE_TIMEOUT_SECONDS}" \
            --max-time "${PROBE_TIMEOUT_SECONDS}" \
            -K "${curl_config}" \
            -X POST \
            -H 'Content-Type: application/json' \
            --data '{}' \
            -o /dev/null \
            -w '%{http_code}' \
            "${probe_url}" 2>/dev/null
    )"; then
        rm -f "${curl_config}"
        printf 'cas-proxy: remote CAS POST probe failed for %s; skipping\n' "${upstream_url}"
        return 1
    fi
    rm -f "${curl_config}"

    if [[ "${http_code}" != "200" ]]; then
        printf 'cas-proxy: remote CAS POST probe returned HTTP %s for %s; skipping\n' \
            "${http_code}" \
            "${upstream_url}"
        return 1
    fi
    return 0
}

lookup_checksum() {
    local checksums_path="$1"
    local asset_name="$2"
    local digest
    local filename

    while read -r digest filename; do
        if [[ "${filename}" == "${asset_name}" ]]; then
            printf '%s\n' "${digest}"
            return 0
        fi
    done < "${checksums_path}"

    return 1
}

verify_asset_checksum() {
    local checksums_path="$1"
    local asset_path="$2"
    local asset_name="$3"
    local expected_digest
    local actual_digest

    if ! expected_digest="$(lookup_checksum "${checksums_path}" "${asset_name}")"; then
        printf 'cas-proxy: checksums.txt did not list %s; skipping\n' "${asset_name}" >&2
        return 1
    fi
    read -r actual_digest _ < <(shasum -a 256 "${asset_path}")
    if [[ "${actual_digest}" != "${expected_digest}" ]]; then
        printf 'cas-proxy: checksum mismatch for %s; skipping\n' "${asset_name}" >&2
        return 1
    fi
    return 0
}

ensure_hosted_broker_binary() {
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

    if ! arch_name="$(detect_darwin_arch)"; then
        printf 'cas-proxy: unsupported Darwin architecture; skipping\n' >&2
        return 1
    fi

    asset_name="gha-mac-broker_darwin_${arch_name}.tar.gz"
    tarball_path="${work_dir}/${asset_name}"
    checksums_path="${work_dir}/checksums.txt"
    extract_dir="${work_dir}/extract"

    if ! curl -fsSL \
        --connect-timeout "${DOWNLOAD_CONNECT_TIMEOUT}" \
        --max-time "${DOWNLOAD_MAX_TIME}" \
        -o "${checksums_path}" \
        "${BROKER_RELEASE_BASE}/checksums.txt" 2>/dev/null; then
        printf 'cas-proxy: could not download gha-mac-broker checksums.txt; skipping\n' >&2
        return 1
    fi
    if ! curl -fsSL \
        --connect-timeout "${DOWNLOAD_CONNECT_TIMEOUT}" \
        --max-time "${DOWNLOAD_MAX_TIME}" \
        -o "${tarball_path}" \
        "${BROKER_RELEASE_BASE}/${asset_name}" 2>/dev/null; then
        printf 'cas-proxy: could not download %s; skipping\n' "${asset_name}" >&2
        return 1
    fi
    if ! verify_asset_checksum "${checksums_path}" "${tarball_path}" "${asset_name}"; then
        return 1
    fi

    mkdir -p "${extract_dir}" "${BROKER_CACHE_DIR}"
    if ! tar -xzf "${tarball_path}" -C "${extract_dir}" 2>/dev/null; then
        printf 'cas-proxy: could not extract %s; skipping\n' "${asset_name}" >&2
        return 1
    fi
    if [[ ! -x "${extract_dir}/gha-mac-broker" ]]; then
        printf 'cas-proxy: extracted archive did not contain executable gha-mac-broker; skipping\n' >&2
        return 1
    fi

    mv "${extract_dir}/gha-mac-broker" "${cached_bin}"
    chmod +x "${cached_bin}"
    printf '%s\n' "${cached_bin}"
}

start_proxy_daemon() {
    local broker_bin="$1"
    local upstream_url="$2"
    local work_dir="$3"
    local run_slug="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$"
    local socket_path="${SWIFT_MK_CAS_SOCKET_PATH:-/tmp/swift-mk-cas-${run_slug}.sock}"
    local ready_file="${work_dir}/cas-proxy.ready"
    local fallback_dir="${work_dir}/fallback-cas"
    local log_file="${work_dir}/cas-proxy.log"
    local pid_file="${work_dir}/cas-proxy.pid"
    local token_file="${work_dir}/cas-token"
    local -a proxy_args
    local proxy_pid
    local attempt

    mkdir -p "${fallback_dir}"
    rm -f "${ready_file}" "${socket_path}"

    proxy_args=(
        cas-proxy
        -socket "${socket_path}"
        -upstream "${upstream_url}"
        -ready-file "${ready_file}"
        -fallback-dir "${fallback_dir}"
    )

    if [[ -n "${CAPACITY_TOKEN}" ]]; then
        (
            umask 077
            printf '%s\n' "${CAPACITY_TOKEN}" > "${token_file}"
        )
        proxy_args+=(-token-file "${token_file}")
    fi

    nohup "${broker_bin}" "${proxy_args[@]}" </dev/null >"${log_file}" 2>&1 &
    proxy_pid=$!
    printf '%s\n' "${proxy_pid}" > "${pid_file}"

    attempt=0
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

    if [[ -f "${ready_file}" ]]; then
        if [[ -e "${socket_path}" ]]; then
            printf 'SWIFT_MK_CAS_REMOTE_SERVICE_PATH=%s\n' "${socket_path}" >> "${ENV_FILE}"
            printf 'cas-proxy: ready at %s (upstream=%s, pid=%s)\n' \
                "${socket_path}" \
                "${upstream_url}" \
                "${proxy_pid}"
            return 0
        fi
    fi

    # Cleaning up a proxy that did not reach readiness is best effort.
    kill "${proxy_pid}" 2>/dev/null || true
    rm -f "${socket_path}"
    printf 'cas-proxy: proxy did not become ready within 5s; continuing without remote CAS\n'
    return 0
}

main() {
    local kernel_name
    local temp_root
    local work_dir
    local broker_bin
    local gateway_ip
    local upstream_url

    kernel_name="$(uname -s)"
    if [[ "${kernel_name}" != "Darwin" ]]; then
        exit 0
    fi
    if [[ "${CACHE_PROFILE}" == "off" ]]; then
        exit 0
    fi
    if [[ "${IS_FORK_PR}" == "true" ]]; then
        exit 0
    fi

    temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
    work_dir="${temp_root}/swift-mk-cas-proxy-$$"
    (
        umask 077
        mkdir -p "${work_dir}"
    )

    if [[ "${IS_POOL}" == "1" ]]; then
        broker_bin="${POOL_CACHE_ROOT}/bin/gha-mac-broker"
        if [[ ! -x "${broker_bin}" ]]; then
            printf 'cas-proxy: pool broker binary absent at %s; skipping\n' "${broker_bin}"
            exit 0
        fi
        if ! gateway_ip="$(discover_pool_gateway)"; then
            printf 'cas-proxy: could not discover pool default gateway; skipping\n'
            exit 0
        fi
        upstream_url="$(format_pool_upstream_url "${gateway_ip}")"
        start_proxy_daemon "${broker_bin}" "${upstream_url}" "${work_dir}"
        exit 0
    fi

    if [[ -z "${CAPACITY_TOKEN}" ]]; then
        exit 0
    fi
    if [[ -z "${CAPACITY_URL}" ]]; then
        exit 0
    fi
    if ! upstream_url="$(derive_origin_from_url "${CAPACITY_URL}")"; then
        printf 'cas-proxy: could not derive origin from %s; skipping\n' "${CAPACITY_URL}"
        exit 0
    fi
    if ! probe_remote_cas_endpoint "${upstream_url}" "${work_dir}"; then
        exit 0
    fi
    if ! broker_bin="$(ensure_hosted_broker_binary "${work_dir}")"; then
        exit 0
    fi
    start_proxy_daemon "${broker_bin}" "${upstream_url}" "${work_dir}"
}

main "$@"
