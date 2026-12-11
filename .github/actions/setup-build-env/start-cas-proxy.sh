#!/usr/bin/env bash
set -euo pipefail

# Starts a local gha-mac-broker cas-proxy daemon for remote LLVM CAS caching.
# Caller: .github/actions/setup-build-env/action.yml ("Start remote CAS proxy").
# Required env: GITHUB_ENV.
# Optional env: SWIFT_MK_POOL, SWIFT_MK_POOL_CACHE_ROOT, CACHE_PROFILE, IS_FORK_PR,
#   LOCAL_POOL_CAPACITY_URL, CAPACITY_TOKEN, SWIFT_MK_CAS_BROKER_CACHE_DIR,
#   SWIFT_MK_CAS_PORT, SWIFT_MK_CAS_SOCKET_PATH, SWIFT_MK_BROKER_RELEASE_BASE, RUNNER_TEMP.
# Exports SWIFT_MK_CAS_REMOTE_SERVICE_PATH to GITHUB_ENV when ready; exits 0 if skipped.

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

discover_pool_gateway() {
    local route_output
    if ! route_output="$(route -n get default 2>/dev/null)"; then
        return 1
    fi
    awk '$1 == "gateway:" { print $2; exit }' <<< "${route_output}"
}

probe_remote_cas_endpoint() {
    local upstream_url="$1"
    local http_code=""

    if ! http_code="$(
        curl -sS --connect-timeout "${PROBE_TIMEOUT_SECONDS}" --max-time "${PROBE_TIMEOUT_SECONDS}" \
            -K - -X POST -H 'Content-Type: application/json' --data '{}' -o /dev/null -w '%{http_code}' \
            "${upstream_url}${KV_GET_VALUE_PATH}" 2>/dev/null \
            <<< "header = \"Authorization: Bearer ${CAPACITY_TOKEN}\""
    )"; then
        printf 'cas-proxy: remote CAS POST probe failed for %s; skipping\n' "${upstream_url}"
        return 1
    fi
    if [[ "${http_code}" != "200" ]]; then
        printf 'cas-proxy: remote CAS POST probe returned HTTP %s for %s; skipping\n' \
            "${http_code}" "${upstream_url}"
        return 1
    fi
}

ensure_hosted_broker_binary() {
    local work_dir="$1"
    local cached_bin="${BROKER_CACHE_DIR}/gha-mac-broker"
    local arch_name asset_name tarball_path checksums_path extract_dir expected_digest actual_digest file

    if [[ -x "${cached_bin}" ]]; then
        printf '%s\n' "${cached_bin}"
        return 0
    fi
    case "$(uname -m)" in
        arm64 | aarch64) arch_name="arm64" ;;
        x86_64 | amd64) arch_name="amd64" ;;
        *)
            printf 'cas-proxy: unsupported Darwin architecture; skipping\n' >&2
            return 1
            ;;
    esac

    asset_name="gha-mac-broker_darwin_${arch_name}.tar.gz"
    tarball_path="${work_dir}/${asset_name}"
    checksums_path="${work_dir}/checksums.txt"
    extract_dir="${work_dir}/extract"

    for file in checksums.txt "${asset_name}"; do
        if ! curl -fsSL --connect-timeout "${DOWNLOAD_CONNECT_TIMEOUT}" --max-time "${DOWNLOAD_MAX_TIME}" \
            -o "${work_dir}/${file}" "${BROKER_RELEASE_BASE}/${file}" 2>/dev/null; then
            printf 'cas-proxy: could not download %s; skipping\n' "${file}" >&2
            return 1
        fi
    done

    expected_digest="$(awk -v name="${asset_name}" '$2 == name { print $1; exit }' "${checksums_path}")"
    if [[ -z "${expected_digest}" ]]; then
        printf 'cas-proxy: checksums.txt did not list %s; skipping\n' "${asset_name}" >&2
        return 1
    fi
    read -r actual_digest _ < <(shasum -a 256 "${tarball_path}")
    if [[ "${actual_digest}" != "${expected_digest}" ]]; then
        printf 'cas-proxy: checksum mismatch for %s; skipping\n' "${asset_name}" >&2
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
    local token_file="${work_dir}/cas-token"
    local -a proxy_args
    local proxy_pid
    local attempt=0

    mkdir -p "${fallback_dir}"
    rm -f "${ready_file}" "${socket_path}"
    proxy_args=(cas-proxy -socket "${socket_path}" -upstream "${upstream_url}" -ready-file "${ready_file}" -fallback-dir "${fallback_dir}")
    if [[ -n "${CAPACITY_TOKEN}" ]]; then
        (
            umask 077
            printf '%s\n' "${CAPACITY_TOKEN}" > "${token_file}"
        )
        proxy_args+=(-token-file "${token_file}")
    fi

    nohup "${broker_bin}" "${proxy_args[@]}" </dev/null >"${log_file}" 2>&1 &
    proxy_pid=$!

    while (( attempt < READY_POLL_LIMIT )); do
        if [[ -f "${ready_file}" ]] || ! kill -0 "${proxy_pid}" 2>/dev/null; then
            break
        fi
        sleep "${READY_POLL_INTERVAL}"
        attempt=$(( attempt + 1 ))
    done
    rm -f "${token_file}"

    if [[ -f "${ready_file}" && -e "${socket_path}" ]]; then
        printf 'SWIFT_MK_CAS_REMOTE_SERVICE_PATH=%s\n' "${socket_path}" >> "${ENV_FILE}"
        printf 'cas-proxy: ready at %s (upstream=%s, pid=%s)\n' "${socket_path}" "${upstream_url}" "${proxy_pid}"
        return 0
    fi

    # Stopping an unready proxy is best effort.
    kill "${proxy_pid}" 2>/dev/null || true
    rm -f "${socket_path}"
    printf 'cas-proxy: proxy did not become ready within 5s; continuing without remote CAS\n'
}

main() {
    local temp_root work_dir broker_bin gateway_ip upstream_url

    if [[ "${CACHE_PROFILE}" == "off" || "${IS_FORK_PR}" == "true" ]]; then
        exit 0
    fi
    temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
    mkdir -p "${temp_root}"
    work_dir="${temp_root}/swift-mk-cas-proxy-$$"
    rm -rf "${work_dir}"
    mkdir -m 700 "${work_dir}"

    if [[ "${IS_POOL}" == "1" ]]; then
        broker_bin="${POOL_CACHE_ROOT}/bin/gha-mac-broker"
        if [[ -z "${POOL_CACHE_ROOT}" || ! -x "${broker_bin}" ]]; then
            printf 'cas-proxy: pool broker binary absent at %s; skipping\n' "${broker_bin}"
            exit 0
        fi
        if ! gateway_ip="$(discover_pool_gateway)" || [[ -z "${gateway_ip}" ]]; then
            printf 'cas-proxy: could not discover pool default gateway; skipping\n'
            exit 0
        fi
        if [[ "${gateway_ip}" == *:* ]]; then
            upstream_url="http://[${gateway_ip}]:${POOL_CAS_PORT}"
        else
            upstream_url="http://${gateway_ip}:${POOL_CAS_PORT}"
        fi
        start_proxy_daemon "${broker_bin}" "${upstream_url}" "${work_dir}"
        exit 0
    fi

    if [[ -z "${CAPACITY_TOKEN}" || -z "${CAPACITY_URL}" ]]; then
        exit 0
    fi
    if [[ "${CAPACITY_URL}" =~ ^([A-Za-z][A-Za-z0-9+.-]*://[^/?#]+) ]]; then
        upstream_url="${BASH_REMATCH[1]}"
    else
        printf 'cas-proxy: could not derive origin from %s; skipping\n' "${CAPACITY_URL}"
        exit 0
    fi
    if ! probe_remote_cas_endpoint "${upstream_url}"; then
        exit 0
    fi
    if ! broker_bin="$(ensure_hosted_broker_binary "${work_dir}")"; then
        exit 0
    fi
    start_proxy_daemon "${broker_bin}" "${upstream_url}" "${work_dir}"
}

main "$@"
