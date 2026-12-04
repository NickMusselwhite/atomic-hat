#!/usr/bin/env bash
# Check the image's OCI labels survive rechunking.
#
# Usage: ci/oci-metadata.sh record IMAGE
#        ci/oci-metadata.sh check IMAGE EXPECTED_VERSION
#
# record  (before rechunking) reads the version label, checks the revision
#         label is the commit being built ($GITHUB_SHA), and writes
#         version=<label> to $GITHUB_OUTPUT for the "check" step.
# check   (after rechunking) prints the labels, then requires: the same
#         version and revision, and non-empty title, created and
#         containers.bootc labels. `just build` sets these labels; users see
#         them in `bootc status` and on the GHCR package page.

set -euo pipefail

mode="$1"
image="$2"

case "${mode}" in
    record)
        info="$(podman image inspect "${image}")"
        version="$(jq -er '.[0].Labels["org.opencontainers.image.version"]' <<< "${info}")"
        revision="$(jq -er '.[0].Labels["org.opencontainers.image.revision"]' <<< "${info}")"
        if [[ "${revision}" != "${GITHUB_SHA}" ]]; then
            echo "::error title=OCI metadata::revision label ${revision} is not the built commit ${GITHUB_SHA}"
            exit 1
        fi
        echo "version=${version}" >> "${GITHUB_OUTPUT}"
        echo "Image version: ${version}"
        echo "Git revision: ${revision}"
        ;;
    check)
        expected_version="$3"
        info="$(podman image inspect "${image}")"
        # Show the relevant labels in the log.
        jq -S '.[0].Labels | with_entries(select(
            .key | startswith("org.opencontainers.image.") or . == "containers.bootc"
        ))' <<< "${info}"
        # Print PASS/FAIL per label; `jq -e` exits non-zero when the last
        # value printed (all checks passed?) is false.
        jq -er --arg version "${expected_version}" --arg revision "${GITHUB_SHA}" '
            .[0].Labels as $labels |
            [
                {name: "version", pass: ($labels["org.opencontainers.image.version"] == $version)},
                {name: "revision", pass: ($labels["org.opencontainers.image.revision"] == $revision)},
                {name: "title", pass: (($labels["org.opencontainers.image.title"] // "") | length > 0)},
                {name: "created", pass: (($labels["org.opencontainers.image.created"] // "") | length > 0)},
                {name: "containers.bootc", pass: (($labels["containers.bootc"] // "") | length > 0)}
            ] as $checks |
            ($checks | map("\(.name): \(if .pass then "PASS" else "FAIL" end)") | .[]),
            ($checks | all(.pass))
        ' <<< "${info}"
        ;;
    *)
        echo "Usage: $0 record IMAGE | check IMAGE EXPECTED_VERSION" >&2
        exit 1
        ;;
esac
