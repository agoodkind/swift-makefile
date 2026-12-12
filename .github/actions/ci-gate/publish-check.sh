#!/usr/bin/env bash

set -euo pipefail

# Publish one named GitHub check run for a CI stage, so a branch ruleset can
# require a stage by name instead of requiring the whole job.
#
# Publishing is reporting, never a gate. A token without `checks: write` (a fork
# pull request, or a caller whose workflow-level permissions omit it) must not
# change the job's own result, so a failed API call is logged with its exit
# status and output and the script still exits 0.

publish_check() {
    local check_name
    local conclusion
    local head_sha
    local repository
    local api_output
    local api_status

    check_name="$1"
    conclusion="$2"
    if [[ -n "${HEAD_SHA:-}" ]]; then
        head_sha="${HEAD_SHA}"
    elif [[ -n "${PR_HEAD_SHA:-}" ]]; then
        head_sha="${PR_HEAD_SHA}"
    else
        head_sha="${GITHUB_SHA:?GITHUB_SHA is required}"
    fi
    repository="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

    api_status=0
    api_output="$(
        gh api "repos/${repository}/check-runs" \
            --method POST \
            --field "name=${check_name}" \
            --field "head_sha=${head_sha}" \
            --field status=completed \
            --field "conclusion=${conclusion}" 2>&1
    )" || api_status=$?

    if ((api_status != 0)); then
        printf 'publish-check: could not publish %s=%s (exit %s): %s\n' \
            "${check_name}" "${conclusion}" "${api_status}" "${api_output}" >&2
        return 0
    fi

    printf 'publish-check: published %s=%s on %s\n' \
        "${check_name}" "${conclusion}" "${head_sha}"
}

main() {
    local check_name

    if (($# == 1)) && [[ "$1" == "--all-skipped" ]]; then
        for check_name in Build Tests Quality "Release dry run"; do
            publish_check "${check_name}" success
        done
        return 0
    fi

    if (($# != 2)); then
        printf 'publish-check: usage: publish-check.sh <check name> <conclusion> | --all-skipped\n' >&2
        exit 2
    fi

    publish_check "$1" "$2"
}

main "$@"
