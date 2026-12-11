#!/usr/bin/env bash
set -euo pipefail

# Watchdog for self-hosted macOS pool jobs in a GitHub Actions workflow run.
#
# Purpose:
#   Runs in parallel on an Ubuntu runner while a macOS job waits for a
#   self-hosted runner with POOL_LABEL. If the macOS job stays queued past
#   TIMEOUT_SECONDS, this script cancels the active workflow run so CI does not
#   sit blocked for hours when the pool or webhook delivery is unhealthy.
#
# Caller:
#   .github/actions/watch-pool-queue/action.yml
#
# Required environment variables:
#   GH_TOKEN            GitHub token with `actions: write` permission.
#   POOL_LABEL          Self-hosted runner label to monitor.
#   GITHUB_REPOSITORY   Repository in `owner/name` format.
#   GITHUB_RUN_ID       Numeric ID of the active workflow run.
#
# Optional environment variables:
#   TIMEOUT_SECONDS           Maximum queued duration in seconds (default: 180).
#   POLL_INTERVAL_SECONDS     Seconds between API checks (default: 15).
#   APPEARANCE_GRACE_SECONDS  Seconds to wait for a pool job to appear in the
#                             API before exiting cleanly (default: 60).
#
# Exit codes:
#   0   The pool job started or completed, or a matching pool job did not
#       appear within APPEARANCE_GRACE_SECONDS.
#   1   Required input is missing, or a pool job stayed queued past
#       TIMEOUT_SECONDS and cancellation was requested.

resolve_script_dir() {
    local source_path
    local parent_dir
    local resolved_dir

    source_path="${BASH_SOURCE[0]}"
    parent_dir="$(dirname "${source_path}")"
    resolved_dir="$(
        cd "${parent_dir}"
        pwd
    )"
    printf '%s\n' "${resolved_dir}"
}

SCRIPT_DIR="$(resolve_script_dir)"
readonly SCRIPT_DIR
readonly SUMMARY_FILTER="${SCRIPT_DIR}/pool-job-summary.jq"
readonly POOL_LABEL="${POOL_LABEL:?POOL_LABEL is required}"
readonly TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-180}"
readonly POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-15}"
readonly APPEARANCE_GRACE_SECONDS="${APPEARANCE_GRACE_SECONDS:-60}"
readonly REPOSITORY="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
readonly RUN_ID="${GITHUB_RUN_ID:?GITHUB_RUN_ID is required}"

if [[ -z "${GH_TOKEN:-}" ]]; then
    printf 'watch-pool-queue: GH_TOKEN is required\n' >&2
    exit 1
fi

parse_iso8601_epoch() {
    local timestamp="$1"
    local parsed

    # GNU date (Ubuntu hosted runners).
    if parsed="$(date -u -d "${timestamp}" +%s 2>/dev/null)"; then
        printf '%s\n' "${parsed}"
        return 0
    fi

    # BSD date (macOS local testing).
    if parsed="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "${timestamp}" +%s 2>/dev/null)"; then
        printf '%s\n' "${parsed}"
        return 0
    fi

    return 1
}

fetch_pool_job_summary() {
    local endpoint
    local jobs_file
    local summary

    endpoint="repos/${REPOSITORY}/actions/runs/${RUN_ID}/jobs?per_page=100"
    jobs_file="$(mktemp)"

    if ! gh api --paginate --slurp "${endpoint}" > "${jobs_file}"; then
        rm -f "${jobs_file}"
        return 1
    fi

    if ! summary="$(jq -r --arg pool_label "${POOL_LABEL}" -f "${SUMMARY_FILTER}" "${jobs_file}")"; then
        rm -f "${jobs_file}"
        return 1
    fi

    rm -f "${jobs_file}"
    printf '%s\n' "${summary}"
}

cancel_stranded_run() {
    local queued_age="$1"
    local cancel_endpoint

    cancel_endpoint="repos/${REPOSITORY}/actions/runs/${RUN_ID}/cancel"
    printf '::error::Self-hosted pool job on label %s stayed queued for %ss (limit %ss); cancelling run %s.\n' \
        "${POOL_LABEL}" \
        "${queued_age}" \
        "${TIMEOUT_SECONDS}" \
        "${RUN_ID}"
    gh api -X POST "${cancel_endpoint}"
    exit 1
}

main() {
    local start_epoch
    local saw_pool_job
    local now_epoch
    local elapsed
    local summary
    local total_pool_jobs
    local queued_count
    local oldest_queued
    local oldest_epoch
    local queued_age

    start_epoch="$(date -u +%s)"
    saw_pool_job="false"

    while true; do
        now_epoch="$(date -u +%s)"
        elapsed=$(( now_epoch - start_epoch ))

        if ! summary="$(fetch_pool_job_summary)"; then
            printf 'watch-pool-queue: failed to query run %s jobs; retrying\n' "${RUN_ID}" >&2
            if (( elapsed >= TIMEOUT_SECONDS )); then
                printf '::warning::watch-pool-queue could not query run %s before timeout.\n' "${RUN_ID}"
                exit 0
            fi
            sleep "${POLL_INTERVAL_SECONDS}"
            continue
        fi

        IFS=$'\t' read -r total_pool_jobs queued_count oldest_queued <<< "${summary}"
        total_pool_jobs="${total_pool_jobs:-0}"
        queued_count="${queued_count:-0}"

        if (( total_pool_jobs > 0 )); then
            saw_pool_job="true"
        fi

        if [[ "${saw_pool_job}" == "true" ]]; then
            if (( queued_count == 0 )); then
                printf 'Pool job on label %s claimed or finished; exiting watchdog.\n' "${POOL_LABEL}"
                exit 0
            fi
        fi

        if [[ "${saw_pool_job}" == "false" ]]; then
            if (( elapsed >= APPEARANCE_GRACE_SECONDS )); then
                printf 'No job on label %s appeared within %ss; exiting watchdog.\n' \
                    "${POOL_LABEL}" \
                    "${APPEARANCE_GRACE_SECONDS}"
                exit 0
            fi
        fi

        if (( queued_count > 0 )); then
            if [[ -n "${oldest_queued}" ]]; then
                if oldest_epoch="$(parse_iso8601_epoch "${oldest_queued}")"; then
                    queued_age=$(( now_epoch - oldest_epoch ))
                    printf 'Pool job on label %s queued for %ss (limit %ss).\n' \
                        "${POOL_LABEL}" \
                        "${queued_age}" \
                        "${TIMEOUT_SECONDS}"
                    if (( queued_age >= TIMEOUT_SECONDS )); then
                        cancel_stranded_run "${queued_age}"
                    fi
                fi
            fi
        fi

        sleep "${POLL_INTERVAL_SECONDS}"
    done
}

main "$@"
