#!/usr/bin/env bash
set -euo pipefail

# Cancels the active workflow run when any job targeting POOL_LABEL stays queued
# longer than TIMEOUT_SECONDS without a self-hosted runner claiming it.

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

    if parsed="$(date -u -d "${timestamp}" +%s 2>/dev/null)"; then
        printf '%s\n' "${parsed}"
        return 0
    fi

    if parsed="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "${timestamp}" +%s 2>/dev/null)"; then
        printf '%s\n' "${parsed}"
        return 0
    fi

    return 1
}

fetch_pool_job_summary() {
    gh api --paginate --slurp \
        "repos/${REPOSITORY}/actions/runs/${RUN_ID}/jobs?per_page=100" \
        | jq -r --arg pool_label "${POOL_LABEL}" '
            [
                .[].jobs[]
                | select(any(.labels[]?; ascii_downcase == ($pool_label | ascii_downcase)))
            ]
            | {
                total: length,
                queued: ([.[] | select(.status == "queued")] | length),
                oldest_queued: (
                    [.[] | select(.status == "queued") | .created_at]
                    | sort
                    | first // ""
                )
            }
            | "\(.total)\t\(.queued)\t\(.oldest_queued)"
        '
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

        if [[ "${saw_pool_job}" == "true" ]] && (( queued_count == 0 )); then
            printf 'Pool job on label %s claimed or finished; exiting watchdog.\n' "${POOL_LABEL}"
            exit 0
        fi

        if [[ "${saw_pool_job}" == "false" ]] && (( elapsed >= APPEARANCE_GRACE_SECONDS )); then
            printf 'No job on label %s appeared within %ss; exiting watchdog.\n' \
                "${POOL_LABEL}" "${APPEARANCE_GRACE_SECONDS}"
            exit 0
        fi

        if (( queued_count > 0 )) && [[ -n "${oldest_queued}" ]]; then
            if oldest_epoch="$(parse_iso8601_epoch "${oldest_queued}")"; then
                queued_age=$(( now_epoch - oldest_epoch ))
                printf 'Pool job on label %s queued for %ss (limit %ss).\n' \
                    "${POOL_LABEL}" "${queued_age}" "${TIMEOUT_SECONDS}"
                if (( queued_age >= TIMEOUT_SECONDS )); then
                    printf '::error::Self-hosted pool job on label %s stayed queued for %ss (limit %ss); cancelling run %s.\n' \
                        "${POOL_LABEL}" "${queued_age}" "${TIMEOUT_SECONDS}" "${RUN_ID}"
                    gh api -X POST "repos/${REPOSITORY}/actions/runs/${RUN_ID}/cancel"
                    exit 1
                fi
            fi
        fi

        sleep "${POLL_INTERVAL_SECONDS}"
    done
}

main "$@"
