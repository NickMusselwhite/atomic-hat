#!/usr/bin/env bash
# Publishing, step 2 of 3: sign the uploaded image digest with Cosign.
#
# Usage: ci/sign-image.sh REPOSITORY DIGEST
# Input: COSIGN_PRIVATE_KEY, the private key (from the SIGNING_SECRET
#        secret of the release environment). Its public half is cosign.pub, which the
#        image's policy.json requires on `bootc upgrade`.
#
# Keep these flags in step with build_files/test-image-signing.sh, which
# rehearses this signature in pull requests.
#   --new-bundle-format=false, --use-signing-config=false
#       Cosign 3 writes a new signature format by default, which the
#       containers/image library used by bootc and rpm-ostree cannot read
#       yet. These flags keep the older, readable format:
#       https://github.com/containers/container-libs/issues/388
#       https://github.com/coreos/rpm-ostree/issues/5509
#   --key env://COSIGN_PRIVATE_KEY
#       read the key from the environment, so it is never written to disk.

set -euo pipefail

repo="$1"
digest="$2"

if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Not a sha256 digest: ${digest}" >&2
    exit 1
fi

cosign sign -y \
    --new-bundle-format=false \
    --use-signing-config=false \
    --key env://COSIGN_PRIVATE_KEY \
    "${repo}@${digest}"
