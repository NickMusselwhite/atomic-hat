#!/usr/bin/env bash
# Sign the SBOM and attach it to the published image, as a Cosign attestation.
#
# Usage: ci/attest-sbom.sh REPOSITORY DIGEST SBOM
#   SBOM is the file written by ci/sbom.sh for this image.
# Input: COSIGN_PRIVATE_KEY, the same key that signs the image (SIGNING_SECRET).
#
# Runs between signing and tagging, so `latest` only moves to an image whose
# SBOM is attached and verified (by build_files/fetch-verified-sbom.sh, the
# next workflow step).
#
# What an attestation is: Cosign wraps the SBOM in an in-toto statement that
# names the image digest ("this SBOM describes sha256:..."), signs it, and
# uploads it next to the image as the tag sha256-<digest>.att (the image
# signature is the separate sha256-<digest>.sig). Because the digest is inside
# the signed statement, the SBOM cannot be moved to another image unnoticed.
# Machines never download it; it does not change what `bootc upgrade` checks.
#
# Flags and why (keep in step with build_files/test-image-signing.sh, which
# rehearses this in pull requests):
#   --type spdxjson
#       the SBOM format ci/sbom.sh writes (SPDX 2.3 JSON).
#   --new-bundle-format=false, --use-signing-config=false
#       the same older format the image signature uses (see ci/sign-image.sh),
#       stored as a plain .att tag that GHCR and any Cosign version can read.
#   --tlog-upload=false
#       do not record this attestation in Sigstore's public transparency log
#       (Rekor). The SBOM is several MB, and the public Rekor rejects large
#       attestations (https://github.com/sigstore/cosign/issues/3599). Trust
#       comes from the key: verification checks the signature against
#       cosign.pub, the same thing the image's policy.json does for the image.
#       The cost: there is no public, timestamped record of this attestation,
#       so verifying it needs --insecure-ignore-tlog (see fetch-verified-sbom.sh).
#   --key env://COSIGN_PRIVATE_KEY
#       read the key from the environment, so it is never written to disk.

set -euo pipefail

repo="$1"
digest="$2"
sbom="$3"

if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Not a sha256 digest: ${digest}" >&2
    exit 1
fi

cosign attest -y \
    --type spdxjson \
    --predicate "${sbom}" \
    --new-bundle-format=false \
    --use-signing-config=false \
    --tlog-upload=false \
    --key env://COSIGN_PRIVATE_KEY \
    "${repo}@${digest}"
