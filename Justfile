set dotenv-filename := "image-template.env"
set dotenv-load

export image_name := env_var("IMAGE_NAME")
export repo_organization := env_var("REPO_ORGANIZATION")
export image_desc := env_var("IMAGE_DESC")
export default_tag := env_var("DEFAULT_TAG")

[private]
default:
    @just --list

# Check Just Syntax
[group('Just')]
check:
    #!/usr/bin/env bash
    find . -type f -name "*.just" | while read -r file; do
    	echo "Checking syntax: $file"
    	just --unstable --fmt --check -f $file
    done
    echo "Checking syntax: Justfile"
    just --unstable --fmt --check -f Justfile

# Fix Just Syntax
[group('Just')]
fix:
    #!/usr/bin/env bash
    find . -type f -name "*.just" | while read -r file; do
    	echo "Checking syntax: $file"
    	just --unstable --fmt -f $file
    done
    echo "Checking syntax: Justfile"
    just --unstable --fmt -f Justfile || { exit 1; }

# Clean Repo
[group('Utility')]
clean:
    #!/usr/bin/env bash
    set -eoux pipefail
    touch _build
    find *_build* -exec rm -rf {} \;
    rm -f previous.manifest.json
    rm -f changelog.md
    rm -f output.env
    rm -rf output/

# This Justfile recipe builds a container image using Podman.
#
# Arguments:
#   $target_image - The tag you want to apply to the image (default: $image_name).
#   $tag - The tag for the image (default: $default_tag).
#
# For clean git trees, the version label is Fedora-release.UTC-date.build-number
# plus the short Git SHA. The Fedora release comes from
# build_files/fedora-version.sh. GitHub Actions run numbers distinguish
# upstream-only rebuilds of the same source revision.
#
# just build $target_image $tag
#
# Example usage:
#   just build myimage mytag
#
# This will build an image 'myimage:mytag'
#

# Build the image using the specified parameters
build $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash

    set -euox pipefail

    # The NVIDIA module is compiled and signed inside the build (Containerfile
    # stage nvidia-builder). Pass file paths only; Podman mounts their
    # contents as build secrets, so the key never enters an image layer.
    # CI uses this same recipe, with a throwaway key for pull requests.
    MODULE_SIGNING_CERT_FILE="${MODULE_SIGNING_CERT_FILE:-atomic-hat.der}"
    test -s "${MODULE_SIGNING_CERT_FILE}"
    : "${MODULE_SIGNING_KEY_FILE:?Set MODULE_SIGNING_KEY_FILE to your private signing key file}"
    test -s "${MODULE_SIGNING_KEY_FILE}"
    BUILD_ARGS=(
        --secret "id=module_signing_key,src=${MODULE_SIGNING_KEY_FILE}"
        --secret "id=module_signing_cert,src=${MODULE_SIGNING_CERT_FILE}"
    )
    # The Fedora release (e.g. 45) is set once, in build_files/fedora-version.sh.
    source build_files/fedora-version.sh

    # Always build FROM an exact Kinoite digest, never a moving tag such as
    # ":45". CI passes the digest its kernel preflight checked. A local build
    # resolves the tag with the same script CI uses, so both pin the same way.
    # You may also export KINOITE_BASE yourself to rebuild an older base.
    if [[ -z "${KINOITE_BASE:-}" ]]; then
        KINOITE_BASE="$(bash build_files/resolve-kinoite-base.sh)"
    fi
    if [[ ! "${KINOITE_BASE}" =~ ^quay\.io/fedora/fedora-kinoite@sha256:[0-9a-f]{64}$ ]]; then
        echo "KINOITE_BASE must be quay.io/fedora/fedora-kinoite@sha256:<digest>, got: ${KINOITE_BASE}" >&2
        exit 1
    fi
    echo "Kinoite base: ${KINOITE_BASE}"
    BUILD_ARGS+=(--build-arg "KINOITE_BASE=${KINOITE_BASE}")
    # Readable boot menu name, e.g. "Atomic Hat 45 (2026-12-03, build 123)".
    # The number is the GitHub Actions run, so it matches the CI build page;
    # any build outside CI is labelled "local build". See set-boot-name.sh.
    BUILD_ARGS+=(--build-arg "BOOT_NAME_DATE=$(date -u +%Y-%m-%d)")
    if [[ -n "${GITHUB_RUN_NUMBER:-}" && -z "$(git status -s)" ]]; then
        BUILD_ARGS+=(--build-arg "BOOT_NAME_BUILD=${GITHUB_RUN_NUMBER}")
    else
        BUILD_ARGS+=(--build-arg "BOOT_NAME_BUILD=local")
    fi
    LABELS=()
    if [[ -z "$(git status -s)" ]]; then
        GIT_SHA=$(git rev-parse --short=12 HEAD)
        GIT_REVISION=$(git rev-parse HEAD)
        BUILD_DATE=$(date -u +%Y%m%d)
        BUILD_SEQUENCE=${GITHUB_RUN_NUMBER:-$(date -u +%H%M%S)}
        LABELS+=("--label" "org.opencontainers.image.revision=${GIT_REVISION}")
        LABELS+=("--label" "org.opencontainers.image.documentation=https://raw.githubusercontent.com/{{ repo_organization }}/{{ image_name }}/${GIT_SHA}/README.md")
        LABELS+=("--label" "org.opencontainers.image.source=https://github.com/{{ repo_organization }}/{{ image_name }}/blob/${GIT_SHA}/Containerfile")
        LABELS+=("--label" "org.opencontainers.image.url=https://github.com/{{ repo_organization }}/{{ image_name }}/tree/${GIT_SHA}")
        LABELS+=("--label" "org.opencontainers.image.version=${FEDORA_VERSION}.${BUILD_DATE}.${BUILD_SEQUENCE}-${GIT_SHA}")
    fi

    LABELS+=("--label" "org.opencontainers.image.created=$(date -u +%Y\-%m\-%d\T%H\:%M\:%S\Z)")
    LABELS+=("--label" "org.opencontainers.image.description={{ image_desc }}")
    LABELS+=("--label" "org.opencontainers.image.title={{ image_name }}")
    LABELS+=("--label" "org.opencontainers.image.vendor={{ repo_organization }}")

    # This actually builds the image!
    PODMAN_BUILD_ARGS=("${BUILD_ARGS[@]}" "${LABELS[@]}" --pull=newer --tag "${target_image}:${tag}" --file Containerfile)

    podman build "${PODMAN_BUILD_ARGS[@]}" .

# Split the image for smaller updates (New)!
rechunk $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash

    set -xeuo pipefail

    # chunkah reads the whole image and writes the one we publish, so it is
    # pinned to an exact digest in tools/chunkah/Containerfile, where
    # Dependabot can update it. Read the single FROM line and refuse anything
    # that is not chunkah pinned to a digest.
    chunkah_image="$(sed -n 's/^FROM[[:space:]]\{1,\}\([^[:space:]]*\)[[:space:]]*$/\1/p' tools/chunkah/Containerfile)"
    if [[ ! "${chunkah_image}" =~ ^quay\.io/coreos/chunkah(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$ ]]; then
        echo "tools/chunkah/Containerfile must contain one FROM quay.io/coreos/chunkah[:tag]@sha256:<digest>, got: ${chunkah_image}" >&2
        exit 1
    fi
    echo "Rechunker: ${chunkah_image}"

    # You may run into space issues on github runners as we are making a
    # complete copy of the image, which likely has no shared layers, unless your
    # base image is also using chunkah
    CHUNKAH_CONFIG_FILE="$(mktemp)"

    # You may omit the current directory here if you are confident that you
    # won't run out of space on /tmp for your image
    CHUNKAH_OUTPUT_DIR="$(mktemp -d ./"${target_image}"_chunkah_XXXXXX)"

    trap 'rm -f "${CHUNKAH_CONFIG_FILE}"; rm -rf "${CHUNKAH_OUTPUT_DIR}"' EXIT
    podman inspect "${target_image}:${tag}" > "${CHUNKAH_CONFIG_FILE}"

    podman run --rm \
      --mount=type=image,src="${target_image}:${tag}",target=/chunkah \
      -v "${CHUNKAH_CONFIG_FILE}:/chunkah-config.json:ro,Z" \
      -v "${CHUNKAH_OUTPUT_DIR}:/run/out:Z" \
      "${chunkah_image}" \
      build \
      --verbose \
      --compressed \
      --max-layers 256 \
      --prune /sysroot/ \
      --label ostree.commit- --label ostree.final-diffid- \
      --config /chunkah-config.json \
      --output oci:/run/out/chunked

    CHUNKED_IMAGE="$(podman pull "oci:${CHUNKAH_OUTPUT_DIR}/chunked")"
    podman tag "${CHUNKED_IMAGE}" "${target_image}:${tag}"

# Generate Default Tag
[group('Utility')]
generate-default-tag $tag=default_tag:
    #!/usr/bin/env bash
    set -eoux pipefail

    echo "${tag}"

# Generate Tags
[group('Utility')]
generate-build-tags $target_image=image_name $tag=default_tag:
    #!/usr/bin/env bash
    set -eoux pipefail

    DATE=$(date +%Y%m%d)
    BUILD_TAGS=()
    if [[ -z "$(git status -s)" ]]; then
        GIT_SHA=$(git rev-parse --short HEAD)
        BUILD_TAGS+=("${tag}-${GIT_SHA}")
        BUILD_TAGS+=("${tag}-${DATE}-${GIT_SHA}")
        BUILD_TAGS+=("${DATE}-${GIT_SHA}")
    fi

    BUILD_TAGS+=("${DATE}")
    BUILD_TAGS+=("${tag}")
    BUILD_TAGS+=("${tag}-${DATE}")

    echo "${BUILD_TAGS[@]}"

# Tag Images
[group('Utility')]
tag-images $target_image=image_name $tag=default_tag tags="":
    #!/usr/bin/env bash
    set -eoux pipefail

    # Get Image, and untag
    IMAGE=$(podman inspect ${target_image}:${tag} | jq -r .[].Id)
    podman untag ${IMAGE}

    # Tag Image
    for tag in {{ tags }}; do
        podman tag $IMAGE "${target_image}:${tag}"
    done

    # Show Images
    podman images

# Image Name
[group('Utility')]
[private]
image_name $target_image=image_name:
    #!/usr/bin/env bash
    set -eoux pipefail

    echo "${image_name}"

# Runs shell check on all Bash scripts
lint:
    #!/usr/bin/env bash
    set -eoux pipefail
    # Check if shellcheck is installed
    if ! command -v shellcheck &> /dev/null; then
        echo "shellcheck could not be found. Please install it."
        exit 1
    fi
    # Run shellcheck on all Bash scripts
    find . -iname "*.sh" -type f -exec shellcheck "{}" ';'

# Runs shfmt on all Bash scripts
format:
    #!/usr/bin/env bash
    set -eoux pipefail
    # Check if shfmt is installed
    if ! command -v shfmt &> /dev/null; then
        echo "shfmt could not be found. Please install it."
        exit 1
    fi
    # Run shfmt on all Bash scripts
    find . -iname "*.sh" -type f -exec shfmt --write "{}" ';'
