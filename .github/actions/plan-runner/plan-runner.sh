#!/usr/bin/env bash
#
# plan-runner.sh resolves the runner label and declarative job settings for a
# CI or release job. When a job is skipped (upstream failure, unchanged commit,
# or zero bespoke extra targets), it emits `ubuntu-latest` immediately without
# querying the self-hosted pool broker.

set -euo pipefail

readonly BUILTIN_TARGETS_JSON='["build","test","lint","audit","build-check","quality-guard","lint-swiftlint","lint-format","lint-complexity","lint-deadcode","swiftcheck-extra"]'
readonly POLL_INTERVAL=15

count_bespoke_targets() {
    local extra_targets="$1"
    local legacy_targets="$2"

    jq -rn \
        --argjson extra "${extra_targets}" \
        --argjson legacy "${legacy_targets}" \
        --argjson builtin "${BUILTIN_TARGETS_JSON}" '
        (($extra + $legacy)
            | map(gsub("^\\s+|\\s+$"; ""))
            | map(select(length > 0))
            | map(select((ascii_downcase) as $name | ($builtin | index($name)) == null))
            | unique
            | length)
    '
}

select_runner_label() {
    local hosted_label="$1"
    local pool_label="$2"
    local capacity_url="$3"
    local capacity_token="$4"
    local is_fork_pr="$5"
    local force_hosted="$6"
    local force_pool="$7"
    local repo="$8"
    local run_id="$9"
    local pool_wait_timeout="${10}"
    local sep
    local auth_args=()
    local started
    local deadline
    local response
    local available
    local hosted_free
    local now

    if [[ "${force_hosted}" == "true" ]]; then
        echo "ci-force-hosted label set; routing to hosted" >&2
        printf '%s\n' "${hosted_label}"
        return 0
    fi

    if [[ "${is_fork_pr}" == "true" || -z "${capacity_url}" ]]; then
        printf '%s\n' "${hosted_label}"
        return 0
    fi

    if [[ "${force_pool}" == "true" ]]; then
        echo "ci-force-pool label set; routing to pool" >&2
        printf '%s\n' "${pool_label}"
        return 0
    fi

    sep='?'
    case "${capacity_url}" in
        *\?*) sep='&' ;;
    esac
    if [[ -n "${capacity_token}" ]]; then
        auth_args+=(-H "Authorization: Bearer ${capacity_token}")
    fi

    started="$(date +%s)"
    deadline=$((started + pool_wait_timeout))
    while true; do
        response="$(curl -sf --max-time 5 "${auth_args[@]}" \
            "${capacity_url}${sep}repo=${repo}&run_id=${run_id}" 2>/dev/null || printf '')"
        if [[ -z "${response}" ]]; then
            echo "capacity endpoint unreachable; routing to hosted" >&2
            printf '%s\n' "${hosted_label}"
            return 0
        fi

        available="$(printf '%s' "${response}" | jq -r '.available // false' 2>/dev/null || printf 'false')"
        hosted_free="$(printf '%s' "${response}" | jq -r 'if has("hosted_free") and .hosted_free != null then .hosted_free else true end' 2>/dev/null || printf 'true')"

        if [[ "${available}" == "true" ]]; then
            echo "pool slot available; routing to pool" >&2
            printf '%s\n' "${pool_label}"
            return 0
        fi
        if [[ "${hosted_free}" == "true" ]]; then
            echo "pool busy, hosted has headroom; routing to hosted" >&2
            printf '%s\n' "${hosted_label}"
            return 0
        fi

        now="$(date +%s)"
        if ((now >= deadline)); then
            echo "pool busy and hosted full for ${pool_wait_timeout}s; routing to hosted as last resort" >&2
            printf '%s\n' "${hosted_label}"
            return 0
        fi
        echo "pool busy and hosted full; waiting ${POLL_INTERVAL}s (elapsed $((now - started))s / ${pool_wait_timeout}s)" >&2
        sleep "${POLL_INTERVAL}"
    done
}

main() {
    local output_path
    local sign_release
    local timeout_minutes
    local import_signing_cert
    local install_provisioning_profile
    local run_post_publish
    local should_run
    local bespoke_count
    local label
    local on_pool
    local display
    local watch_post_publish

    output_path="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

    if [[ "${RELEASE_DRY_RUN:-false}" == "true" && "${IS_FORK_PR:-false}" != "true" && "${ACTOR:-}" != "dependabot[bot]" ]]; then
        sign_release="true"
    else
        sign_release="false"
    fi

    if [[ "${sign_release}" == "true" ]]; then
        timeout_minutes="${RELEASE_TIMEOUT_MINUTES:-90}"
    else
        timeout_minutes="${TIMEOUT_MINUTES:-60}"
    fi

    if [[ "${IMPORT_SIGNING_CERT:-false}" == "true" && ("${RELEASE_DRY_RUN:-false}" != "true" || "${sign_release}" == "true") ]]; then
        import_signing_cert="true"
    else
        import_signing_cert="false"
    fi

    if [[ "${INSTALL_PROVISIONING_PROFILE:-false}" == "true" && ("${RELEASE_DRY_RUN:-false}" != "true" || "${sign_release}" == "true") ]]; then
        install_provisioning_profile="true"
    else
        install_provisioning_profile="false"
    fi

    if [[ -n "${SMOKE_ASSET:-}" || -n "${POST_PUBLISH_COMMAND:-}" ]]; then
        run_post_publish="true"
    else
        run_post_publish="false"
    fi

    should_run="${RUN:-true}"
    if [[ "${UPSTREAM_RESULT:-success}" != "success" ]]; then
        should_run="false"
    fi

    if [[ "${should_run}" == "true" && "${CHECK_EXTRA_TARGETS:-false}" == "true" ]]; then
        bespoke_count="$(count_bespoke_targets "${EXTRA_TARGETS:-[]}" "${LEGACY_TARGETS:-[]}")"
        if [[ "${bespoke_count}" == "0" ]]; then
            should_run="false"
        fi
    fi

    if [[ "${should_run}" != "true" ]]; then
        {
            printf 'run=false\n'
            printf 'label=ubuntu-latest\n'
            printf 'display=skipped\n'
            printf 'on_pool=false\n'
            printf 'timeout_minutes=%s\n' "${timeout_minutes}"
            printf 'sign_release=%s\n' "${sign_release}"
            printf 'import_signing_cert=false\n'
            printf 'install_provisioning_profile=false\n'
            printf 'run_post_publish=false\n'
            printf 'watch_post_publish=false\n'
        } >> "${output_path}"
        return 0
    fi

    label="$(
        select_runner_label \
            "${HOSTED_LABEL:?HOSTED_LABEL is required}" \
            "${POOL_LABEL:?POOL_LABEL is required}" \
            "${CAPACITY_URL:-}" \
            "${CAPACITY_TOKEN:-}" \
            "${IS_FORK_PR:-false}" \
            "${FORCE_HOSTED:-false}" \
            "${FORCE_POOL:-false}" \
            "${REPO:?REPO is required}" \
            "${RUN_ID:?RUN_ID is required}" \
            "${POOL_WAIT_TIMEOUT:-1800}"
    )"

    if [[ "${label}" != "${HOSTED_LABEL}" ]]; then
        on_pool="true"
        display="self-hosted"
    else
        on_pool="false"
        display="github-hosted"
    fi

    if [[ "${run_post_publish}" == "true" && "${on_pool}" == "true" ]]; then
        watch_post_publish="true"
    else
        watch_post_publish="false"
    fi

    {
        printf 'run=true\n'
        printf 'label=%s\n' "${label}"
        printf 'display=%s\n' "${display}"
        printf 'on_pool=%s\n' "${on_pool}"
        printf 'timeout_minutes=%s\n' "${timeout_minutes}"
        printf 'sign_release=%s\n' "${sign_release}"
        printf 'import_signing_cert=%s\n' "${import_signing_cert}"
        printf 'install_provisioning_profile=%s\n' "${install_provisioning_profile}"
        printf 'run_post_publish=%s\n' "${run_post_publish}"
        printf 'watch_post_publish=%s\n' "${watch_post_publish}"
    } >> "${output_path}"
}

main "$@"
