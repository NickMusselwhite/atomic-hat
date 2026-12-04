#!/usr/bin/env bash
# Require a bootc image with no `bootc container lint` warnings.
#
# Usage: ci/check-bootc-lint.sh IMAGE
#
# CI runs this twice: on the assembled image, and again after rechunking,
# since rechunking rewrites every layer. The lint inside the Containerfile
# may print warnings without failing the build; here any warning fails.
# It also checks the containers.bootc=1 label, which marks the image as
# bootable by bootc.

set -euo pipefail

image="$1"

label="$(podman image inspect "${image}" --format '{{ index .Config.Labels "containers.bootc" }}')"
if [[ "${label}" != 1 ]]; then
    echo "::error title=bootc label::${image} has containers.bootc='${label}', expected 1"
    exit 1
fi

lint_output="$(podman run --rm --entrypoint bootc "${image}" container lint 2>&1)"
printf '%s\n' "${lint_output}"
if grep -Eq '^Lint warning:|^Warnings: [1-9][0-9]*' <<< "${lint_output}"; then
    echo "::error title=bootc lint::${image} has unresolved lint warnings"
    exit 1
fi
echo "PASS: ${image} has no bootc lint warnings"
