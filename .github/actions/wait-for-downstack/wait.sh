#!/usr/bin/env bash
set -euo pipefail

# Waits until the calling workflow finishes on the branch below in a stack.
#
# Caller: .github/actions/wait-for-downstack/action.yml
#
# Required env: GH_TOKEN, BASE_BRANCH, GITHUB_REPOSITORY, GITHUB_WORKFLOW_REF.
# Optional env:
#   POLL_INTERVAL_SECONDS  Seconds between checks (default: 120). Each check makes
#                          two API requests, and GitHub limits a repository's
#                          workflow tokens to 1,000 requests per hour.
#   CONFIRMATIONS          Checks in a row that must agree before the script acts on
#                          a missing or unsuccessful run (default: 2). A restarted or
#                          replaced run looks unsuccessful for a short time.
#
# Exit codes:
#   0  The run succeeded or was skipped, the branch is gone, or it has no run.
#   1  The run did not succeed, or GitHub rejected CONFIRMATIONS checks in a row.

: "${GH_TOKEN:?GH_TOKEN is required}"
readonly BASE_BRANCH="${BASE_BRANCH:?BASE_BRANCH is required}"
readonly REPOSITORY="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
readonly WORKFLOW_REF="${GITHUB_WORKFLOW_REF:?GITHUB_WORKFLOW_REF is required}"
readonly POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-120}"
readonly CONFIRMATIONS="${CONFIRMATIONS:-2}"

# Prints one of: gone, missing, or "<status> <conclusion> <url>".
read_downstack_state() {
    local workflow_path
    local refs
    local head_sha
    local runs

    workflow_path="${WORKFLOW_REF#"${REPOSITORY}/"}"
    workflow_path="${workflow_path%%@*}"

    # matching-refs returns an empty list for a deleted branch instead of an error.
    refs="$(gh api "repos/${REPOSITORY}/git/matching-refs/heads/${BASE_BRANCH}")" || return 1
    head_sha="$(jq -r --arg ref "refs/heads/${BASE_BRANCH}" \
        '[.[] | select(.ref == $ref) | .object.sha] | first // ""' <<< "${refs}")" || return 1
    if [[ -z "${head_sha}" ]]; then
        printf 'gone\n'
        return 0
    fi

    runs="$(gh api "repos/${REPOSITORY}/actions/runs?head_sha=${head_sha}&event=pull_request&per_page=100")" || return 1
    jq -r --arg path "${workflow_path}" '
        [.workflow_runs[] | select(.path == $path)] | max_by(.id)
        | if . == null then "missing"
          else "\(.status) \(.conclusion // "none") \(.html_url)" end
    ' <<< "${runs}"
}

main() {
    local state
    local status
    local conclusion
    local url
    local previous=""
    local repeats=0

    while true; do
        state="$(read_downstack_state)" || state="error"
        if [[ "${state}" == "${previous}" ]]; then
            repeats=$((repeats + 1))
        else
            repeats=1
            previous="${state}"
        fi
        read -r status conclusion url <<< "${state}"
        printf 'CI on %s: %s\n' "${BASE_BRANCH}" "${state}"

        case "${status}:${conclusion}" in
            gone:* | completed:success | completed:skipped | completed:neutral)
                return 0
                ;;
            missing:*)
                if ((repeats >= CONFIRMATIONS)); then
                    return 0
                fi
                ;;
            error:*)
                if ((repeats >= CONFIRMATIONS)); then
                    printf '::error::GitHub did not return the CI state of %s.\n' "${BASE_BRANCH}"
                    return 1
                fi
                ;;
            completed:*)
                if ((repeats >= CONFIRMATIONS)); then
                    printf '::error::CI on %s, the branch below in this stack, ended with "%s": %s\n' \
                        "${BASE_BRANCH}" "${conclusion}" "${url}"
                    return 1
                fi
                ;;
        esac
        sleep "${POLL_INTERVAL_SECONDS}"
    done
}

main "$@"
