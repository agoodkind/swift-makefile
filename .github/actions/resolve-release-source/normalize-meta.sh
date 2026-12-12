#!/usr/bin/env bash
#
# normalize-meta.sh normalizes the tag and artifact version outputs produced by
# `make release-meta` in `_release.yml`.

set -euo pipefail

main() {
    local output_path
    local release_tag
    local artifact_version

    output_path="${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

    if [[ -n "${RELEASE_TAG:-}" ]]; then
        release_tag="${RELEASE_TAG}"
    else
        release_tag="${LEGACY_TAG:-}"
    fi

    if [[ -z "${release_tag}" ]]; then
        echo "normalize-meta: RELEASE_TAG and LEGACY_TAG are empty" >&2
        exit 1
    fi

    if [[ -n "${ARTIFACT_VERSION:-}" ]]; then
        artifact_version="${ARTIFACT_VERSION}"
    else
        artifact_version="${release_tag//+/-}"
    fi

    {
        printf 'release_tag=%s\n' "${release_tag}"
        printf 'artifact_version=%s\n' "${artifact_version}"
    } >> "${output_path}"
}

main "$@"
