#!/usr/bin/env bash
# CI step "Set image name and tag" (build_push job).
#
# Writes to $GITHUB_ENV, for every later step:
#   IMAGE_NAME      from image-template.env, via `just image_name`
#   DEFAULT_TAG     from image-template.env, via `just generate-default-tag`
#   IMAGE_REGISTRY  ghcr.io/<owner>, as set at the top of build.yml
# Registry paths must be lower case, but GitHub owner names may not be
# (https://github.com/macbre/push-to-ghcr/issues/12), so IMAGE_NAME and
# IMAGE_REGISTRY are lower-cased here. DEFAULT_TAG is used as written.

set -euo pipefail

: "${IMAGE_REGISTRY:?IMAGE_REGISTRY must be set by the workflow}"

image_name="$(just image_name)"
default_tag="$(just generate-default-tag)"

{
    echo "IMAGE_NAME=${image_name,,}"
    echo "DEFAULT_TAG=${default_tag}"
    echo "IMAGE_REGISTRY=${IMAGE_REGISTRY,,}"
} >> "${GITHUB_ENV}"

echo "Image: ${IMAGE_REGISTRY,,}/${image_name,,}:${default_tag}"
