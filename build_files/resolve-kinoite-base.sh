#!/usr/bin/env bash
# Resolve the moving Fedora Kinoite tag (for example ":45") to one immutable
# image digest. The release number comes from fedora-version.sh.
#
# Why: a tag such as ":45" can point at a different image every day, so two
# builds that both say ":45" may not start from the same bytes. A digest
# ("@sha256:...") names exactly one image and cannot be repointed.
#
# CI's kernel preflight and the local `just build` both call this script, so
# the tag is resolved the same way in both places and the NVIDIA kernel check,
# the NVIDIA module build and the final image all refer to one exact base.
#
# Output (stdout, one line): quay.io/fedora/fedora-kinoite@sha256:<64 hex>
# Runs on the build host, not inside the image. Requires skopeo, which is
# preinstalled on Fedora Atomic desktops and installed by CI.

set -euo pipefail

# The Fedora release is set in fedora-version.sh, next to this script.
# shellcheck source=build_files/fedora-version.sh
source "$(dirname "${BASH_SOURCE[0]}")/fedora-version.sh"

# The only place the Kinoite image repository is named.
readonly KINOITE_REPOSITORY='quay.io/fedora/fedora-kinoite'
readonly KINOITE_TAG="${FEDORA_VERSION}"

if ! command -v skopeo >/dev/null 2>&1; then
    echo 'resolve-kinoite-base.sh: skopeo is required to pin the Kinoite base digest.' >&2
    exit 1
fi

# skopeo reads the registry's manifest for the tag without pulling the image.
# .Digest is the digest of that top-level manifest, which podman uses as is.
digest="$(skopeo inspect --format '{{.Digest}}' \
    "docker://${KINOITE_REPOSITORY}:${KINOITE_TAG}")"

# Refuse anything that is not exactly one SHA-256 digest.
if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "resolve-kinoite-base.sh: unexpected digest from registry: ${digest}" >&2
    exit 1
fi

printf '%s@%s\n' "${KINOITE_REPOSITORY}" "${digest}"
