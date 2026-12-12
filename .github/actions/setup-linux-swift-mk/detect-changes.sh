#!/usr/bin/env bash
#
# detect-changes.sh runs `swift-mk ci-changed` inside the Linux change-detection
# job and emits declarative `changed` and `run` outputs for downstream jobs.
# When the Linux swift-mk binary is unavailable or fails, it defaults `changed`
# to true so every gate runs.

set -uo pipefail

main() {
    local output_path
    local diff_head
    local default_branch
    local ref_name
    local log_level
    local swift_mk_bin
    local temp_output
    local changed
    local run_flag

    output_path="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

    if [[ -n "${PR_HEAD_SHA:-}" ]]; then
        diff_head="${PR_HEAD_SHA}"
    else
        diff_head="${GITHUB_SHA:?GITHUB_SHA is required}"
    fi

    if [[ -n "${GITHUB_BASE_REF:-}" ]]; then
        default_branch="${GITHUB_BASE_REF}"
    else
        default_branch="${REPO_DEFAULT_BRANCH:?REPO_DEFAULT_BRANCH is required}"
    fi

    if [[ -n "${GITHUB_HEAD_REF:-}" ]]; then
        ref_name="${GITHUB_HEAD_REF}"
    else
        ref_name="${GITHUB_REF_NAME:?GITHUB_REF_NAME is required}"
    fi

    if [[ "${CI_DIAGNOSTICS:-}" == "true" ]]; then
        log_level="debug"
    else
        log_level="info"
    fi

    export SWIFT_MK_DIFF_HEAD="${diff_head}"
    export SWIFT_MK_DEFAULT_BRANCH="${default_branch}"
    export SWIFT_MK_REF_NAME="${ref_name}"
    export SWIFT_MK_LOG_LEVEL="${log_level}"

    swift_mk_bin="${SWIFT_MK_BIN:-${HOME}/.swift-mk-ci-toolchain/swift-mk}"
    temp_output="$(mktemp)"
    changed=""

    if GITHUB_OUTPUT="${temp_output}" "${swift_mk_bin}" ci-changed; then
        changed="$(sed -n 's/^changed=//p' "${temp_output}" | tail -n 1)"
    fi
    rm -f "${temp_output}"

    if [[ -z "${changed}" ]]; then
        echo "change detection unavailable; running full CI"
        changed="true"
    fi

    if [[ "${SKIP_UNCHANGED:-true}" != "true" || "${changed}" != "false" ]]; then
        run_flag="true"
    else
        run_flag="false"
    fi

    {
        printf 'changed=%s\n' "${changed}"
        printf 'run=%s\n' "${run_flag}"
    } >> "${output_path}"
}

main "$@"
