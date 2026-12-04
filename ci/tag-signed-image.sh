#!/usr/bin/env bash
# Publishing, step 3 of 3: point the tags at the signed, verified digest.
#
# Usage: ci/tag-signed-image.sh REPOSITORY DIGEST DEFAULT_TAG "ALIAS TAGS..."
#   ALIAS TAGS is the space-separated list from `just generate-build-tags`.
#
# The workflow runs this only after signing and verification passed. Each
# copy re-uses the uploaded layers and only writes the tag; --preserve-digests
# makes it fail rather than tag anything but the signed digest.
# DEFAULT_TAG (`latest`) is written last, so machines only see the new image
# once every other tag is in place.

set -euo pipefail

repo="$1"
digest="$2"
default_tag="$3"
read -ra alias_tags <<< "$4"

if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Not a sha256 digest: ${digest}" >&2
    exit 1
fi

for tag in "${alias_tags[@]}"; do
    [[ "${tag}" == "${default_tag}" ]] && continue
    echo "Tagging ${repo}:${tag}"
    skopeo copy --preserve-digests "docker://${repo}@${digest}" "docker://${repo}:${tag}"
done
echo "Tagging ${repo}:${default_tag}"
skopeo copy --preserve-digests "docker://${repo}@${digest}" "docker://${repo}:${default_tag}"
