#!/usr/bin/env bash
# Download a published image's SBOM, and write it out only if it is signed by
# the right key and describes exactly that image.
#
# Usage: fetch-verified-sbom.sh REPOSITORY DIGEST PUBLIC_KEY OUTPUT [EXPECTED]
#   e.g. bash build_files/fetch-verified-sbom.sh \
#            ghcr.io/nickmusselwhite/atomic-hat sha256:<digest> cosign.pub sbom.spdx.json
#   EXPECTED (optional, used by CI): an SBOM file the downloaded one must equal.
#
# Used by CI right after ci/attest-sbom.sh, by build_files/test-image-signing.sh
# in pull requests, and by you to get an SBOM to scan (README, "Software
# inventory"). Requires cosign and jq.
#
# Checks, in order:
#   1. cosign verify-attestation: at least one attestation of type SPDX on
#      REPOSITORY@DIGEST is signed by PUBLIC_KEY. Others are ignored.
#      --insecure-ignore-tlog=true: CI does not upload the attestation to the
#      public Rekor log (see ci/attest-sbom.sh), so there is no log entry to
#      check. Cosign prints a warning about this; it is expected. The
#      signature check against PUBLIC_KEY still happens and is what matters.
#   2. The signed statement names exactly REPOSITORY and DIGEST as its
#      subject, and carries an SPDX document.
#   3. With EXPECTED: the downloaded SBOM is the same JSON as EXPECTED.
#
# If a workflow run ever attested the same digest twice, the newest verified
# attestation is used.

set -euo pipefail

repo="$1"
digest="$2"
pubkey="$3"
output="$4"
expected="${5:-}"

if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Not a sha256 digest: ${digest}" >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf -- "${work}"' EXIT

# 1. Prints one JSON line per attestation that verified (a DSSE envelope; the
#    signed statement is base64 in .payload). Fails if none did.
cosign verify-attestation \
    --key "${pubkey}" \
    --type spdxjson \
    --insecure-ignore-tlog=true \
    "${repo}@${digest}" > "${work}/verified.jsonl"

tail -n 1 "${work}/verified.jsonl" | jq -r '.payload' | base64 -d > "${work}/statement.json"

# 2. The statement must be about this image, and nothing else.
if ! jq -e --arg repo "${repo}" --arg hex "${digest#sha256:}" '
        .predicateType == "https://spdx.dev/Document"
        and (.subject | length) == 1
        and .subject[0].name == $repo
        and .subject[0].digest.sha256 == $hex
        and (.predicate.spdxVersion | startswith("SPDX-"))
    ' "${work}/statement.json" > /dev/null; then
    echo "::error title=SBOM::The signed SBOM statement does not describe ${repo}@${digest}:" >&2
    jq '{predicateType, subject}' "${work}/statement.json" >&2
    exit 1
fi

jq '.predicate' "${work}/statement.json" > "${work}/sbom.spdx.json"

# 3. Compare as normalized JSON (-S sorts keys), since Cosign re-encodes it.
if [[ -n "${expected}" ]] && ! cmp -s <(jq -S . "${work}/sbom.spdx.json") <(jq -S . "${expected}"); then
    echo "::error title=SBOM::The published SBOM differs from the one this build generated" >&2
    exit 1
fi

mv "${work}/sbom.spdx.json" "${output}"
echo "PASS: SBOM for ${repo}@${digest} is signed by ${pubkey}; written to ${output}"
