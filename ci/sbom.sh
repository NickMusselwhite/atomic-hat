#!/usr/bin/env bash
# Write the SBOM (software bill of materials) for a built image: a list of
# every package in it, with exact versions, that a vulnerability scanner such
# as grype can check later without downloading the image.
#
# Usage: ci/sbom.sh IMAGE OUTPUT
#   IMAGE   the finished (rechunked) image in local podman storage
#   OUTPUT  where to write the SBOM, in SPDX 2.3 JSON
#
# Runs on every build, pull requests included, so a broken SBOM fails before
# anything is published. On main, ci/attest-sbom.sh then signs this file and
# attaches it to the published image.
#
# How it is made:
#   - syft comes from the image pinned by digest in tools/syft/Containerfile.
#   - IMAGE is mounted read-only into the syft container (--mount type=image,
#     the same way `just rechunk` hands the image to chunkah). Nothing is
#     copied or exported, and syft cannot change the image.
#   - --network=none: syft needs nothing from the internet, and this way it
#     cannot send anything there either.
#
# What goes in, and what is left out to keep it readable (about 8 MB instead
# of about 90 MB for Kinoite 45):
#   --override-default-catalogers image
#       Use the catalogers syft uses for container images. Syft only sees a
#       directory here, and its directory defaults would also report
#       manifests such as requirements.txt that are not installed packages.
#       This finds the RPMs (from the RPM database), Python packages, and the
#       Go modules compiled into binaries.
#   --select-catalogers=-linux-kernel-cataloger
#       Do not list each of the ~5,000 kernel module files as a package. The
#       kernel and the NVIDIA kmod are already listed as RPMs.
#   SYFT_FILE_METADATA_SELECTION=none, SYFT_RELATIONSHIPS_PACKAGE_FILE_OWNERSHIP=false
#       Do not list every file each RPM owns (about 130,000 entries). A
#       vulnerability scan only needs package names and versions.
#
# Check: the RPMs in the SBOM must be exactly the ones `rpm -qa` reports
# inside IMAGE (same name, architecture, epoch, version and release). If syft
# ever misreads the RPM database, the build fails instead of publishing an
# SBOM that silently misses packages.
#
# Requires podman and jq.

set -euo pipefail

image="$1"
output="$2"

repo_root="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"

# Read the image named on the single FROM line, and refuse anything that is
# not syft pinned to a sha256 digest.
syft_image="$(sed -n 's/^FROM[[:space:]]\{1,\}\([^[:space:]]*\)[[:space:]]*$/\1/p' "${repo_root}/tools/syft/Containerfile")"
if [[ ! "${syft_image}" =~ ^docker\.io/anchore/syft(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$ ]]; then
    echo "tools/syft/Containerfile must contain one FROM docker.io/anchore/syft[:tag]@sha256:<digest>, got: ${syft_image}" >&2
    exit 1
fi
echo "SBOM generator: ${syft_image}"

out_dir="$(mktemp -d)"
trap 'rm -rf -- "${out_dir}"' EXIT

podman run --rm --network=none \
    --mount=type=image,src="${image}",target=/rootfs \
    -v "${out_dir}:/out:Z" \
    -e SYFT_CHECK_FOR_APP_UPDATE=false \
    -e SYFT_FILE_METADATA_SELECTION=none \
    -e SYFT_RELATIONSHIPS_PACKAGE_FILE_OWNERSHIP=false \
    "${syft_image}" \
    scan dir:/rootfs \
    --override-default-catalogers image \
    --select-catalogers=-linux-kernel-cataloger \
    --source-name "${image}" \
    --quiet \
    --output spdx-json=/out/sbom.spdx.json

# --- check the RPM list -------------------------------------------------------
# Both lists use the format of ci/rpm-inventory.sh: "NAME.ARCH EPOCH:VERSION-RELEASE".
# From the SBOM: the name and version come from the SPDX package entry, the
# architecture from its package URL (pkg:rpm/fedora/NAME@...?arch=x86_64&...).
# syft writes the epoch into the version only when it is not 0.
rpms_in_image="${out_dir}/rpms-image.txt"
rpms_in_sbom="${out_dir}/rpms-sbom.txt"

# gpg-pubkey entries are left out: they are the repository signing keys the
# build imported (RPM Fusion, 1Password, ...), which rpm stores as pseudo-
# packages with arch "(none)". They are not installed software, and syft
# correctly does not list them.
podman run --rm --network=none --entrypoint rpm "${image}" \
    -qa --qf '%{NAME}.%{ARCH} %{EPOCHNUM}:%{VERSION}-%{RELEASE}\n' |
    { grep -v '^gpg-pubkey\.' || true; } |
    sort > "${rpms_in_image}"

jq -r '
    .packages[]
    | ([.externalRefs[]? | select(.referenceType == "purl") | .referenceLocator] | first) as $purl
    | select($purl != null and ($purl | startswith("pkg:rpm/")))
    | ($purl | capture("[?&]arch=(?<arch>[^&]+)").arch) as $arch
    | "\(.name).\($arch) \(if (.versionInfo | test("^[0-9]+:")) then .versionInfo else "0:" + .versionInfo end)"
' "${out_dir}/sbom.spdx.json" | sort > "${rpms_in_sbom}"

if ! diff -u --label "rpm -qa" --label "SBOM" "${rpms_in_image}" "${rpms_in_sbom}"; then
    echo "::error title=SBOM::The SBOM's RPM list does not match the image's RPM database (diff above)"
    exit 1
fi

mv "${out_dir}/sbom.spdx.json" "${output}"
echo "PASS: SBOM lists all $(wc -l < "${rpms_in_image}") RPMs in the image, plus $(jq '[.packages[] | [.externalRefs[]? | select(.referenceType == "purl") | .referenceLocator] | first | select(. != null and (startswith("pkg:rpm/") | not))] | length' "${output}") other packages"
echo "Wrote ${output} ($(du -h "${output}" | cut -f1))"
