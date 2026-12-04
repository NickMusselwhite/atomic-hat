#!/usr/bin/env bash
# Publishing, step 1 of 3: upload the image by digest only, with no tag.
#
# Usage: ci/push-by-digest.sh LOCAL_IMAGE REPOSITORY
#   e.g. ci/push-by-digest.sh atomic-hat:latest ghcr.io/nickmusselwhite/atomic-hat
# Writes digest=sha256:<hex> to $GITHUB_OUTPUT.
#
# The publishing order guarantees no tag ever points at an unsigned image:
#   1. this script uploads the image untagged;
#   2. the workflow signs that digest and verifies the signature;
#   3. ci/tag-signed-image.sh then points the tags at it.
# If signing fails, `latest` keeps pointing at the last signed image.
#
# Requires podman and skopeo, logged in to the registry.

set -euo pipefail

local_image="$1"
repo="$2"

# A registry push needs a tag or a digest, and the digest is only known once
# the image is compressed. So write the image to a local OCI directory first,
# which fixes its manifest and so its digest (the SHA-256 of the manifest)...
layout="${RUNNER_TEMP}/atomic-hat-oci"
trap 'rm -rf -- "${layout}"' EXIT
podman push "${local_image}" "oci:${layout}:image"
digest="sha256:$(skopeo inspect --raw "oci:${layout}:image" | sha256sum | cut -d' ' -f1)"

# ...then upload exactly that manifest by digest. --preserve-digests makes
# skopeo fail rather than change (and so re-digest) the image.
skopeo copy --preserve-digests "oci:${layout}:image" "docker://${repo}@${digest}"

echo "Pushed ${repo}@${digest}"
echo "digest=${digest}" >> "${GITHUB_OUTPUT}"
