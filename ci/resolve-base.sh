#!/usr/bin/env bash
# CI step "Resolve Kinoite base and kernel" (kernel_preflight job).
#
# Pins the Kinoite tag (the release in build_files/fedora-version.sh, e.g.
# ":45") to one digest, using the same script `just build` uses locally, and
# reads which kernel that exact image ships. Every later job receives this
# digest, so the kernel checked by the preflight is the kernel the NVIDIA
# module is built against.
#
# Writes to $GITHUB_OUTPUT:
#   base_image=quay.io/fedora/fedora-kinoite@sha256:<digest>
#   version=<kernel version, e.g. 6.17.7-300.fc45.x86_64>
#
# Requires skopeo and jq.

set -euo pipefail

base_image="$(bash build_files/resolve-kinoite-base.sh)"
# Defence in depth: resolve-kinoite-base.sh already checks this form.
if [[ ! "${base_image}" =~ ^quay\.io/fedora/fedora-kinoite@sha256:[0-9a-f]{64}$ ]]; then
    echo "Unexpected Kinoite base reference: ${base_image}" >&2
    exit 1
fi

# The kernel version is recorded as a label on the image configuration, so it
# can be read without downloading the image.
kernel="$(skopeo inspect --config "docker://${base_image}" |
    jq -er '.config.Labels["ostree.linux"]')"

echo "Kinoite base: ${base_image}"
echo "Kinoite kernel: ${kernel}"
{
    echo "base_image=${base_image}"
    echo "version=${kernel}"
} >> "${GITHUB_OUTPUT}"
