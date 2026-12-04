#!/usr/bin/env bash
set -euo pipefail

# Rehearse release signing in a pull request, before anything is published.
#
# Usage: test-image-signing.sh IMAGE SBOM
#   IMAGE is the freshly built Atomic Hat image (local podman storage).
#   SBOM  is that image's SBOM, written by ci/sbom.sh.
#
# On main, CI signs the published image with `cosign sign` and the installed
# system checks that signature on `bootc upgrade` (docs/image-signatures.md).
# A pull request cannot do that for real: it has no signing key and must not
# publish. So this script repeats the same steps against a throwaway registry
# on the runner, with a throwaway key:
#   1. push a tiny probe image to a local registry, under the same repository
#      path as the real image;
#   2. sign it with the release `cosign sign` flags (only the key, the
#      transparency log and the registry host differ; see below);
#   3. inside IMAGE, with its baked policy.json and registries.d, ask skopeo
#      (the tool bootc uses to pull) to fetch the probe as
#      ghcr.io/nickmusselwhite/atomic-hat. It must accept the throwaway key's
#      signature, and must reject the same signature checked against a
#      different key;
#   4. attach SBOM to the probe as a signed attestation, with the release
#      `cosign attest` flags (ci/attest-sbom.sh), and fetch it back with
#      build_files/fetch-verified-sbom.sh, as release CI does. It must come back
#      unchanged with the throwaway key, and be refused with a different key.
# If a cosign update changes the signature or attestation format, or the
# image's policy stops demanding or stops accepting signatures, this fails in
# the PR.
#
# Only the public key file is swapped (mounted over the baked one); the policy
# itself is used as built. The probe is signed instead of the real image
# because the signature does not depend on the image contents, and pushing
# and pulling a desktop image would add minutes of CI time for no extra check.

image="$1"
sbom="$2"
here="$(dirname "$(readlink -f "$0")")"

# The repository the baked policy protects, e.g. ghcr.io/nickmusselwhite/atomic-hat
repo="$(sed -n 's/^readonly IMAGE_REPO="\(.*\)"$/\1/p' "$here/install-signature-policy.sh")"
[[ "$repo" == */* ]] || { echo "Could not read IMAGE_REPO from install-signature-policy.sh" >&2; exit 1; }
local_repo="localhost:5000/${repo#*/}"

# registry 3.0.0 (Distribution), pinned by digest.
readonly REGISTRY_IMAGE="docker.io/library/registry@sha256:6c5666b861f3505b116bb9aa9b25175e71210414bd010d92035ff64018f9457e"
readonly REGISTRY_NAME=atomic-hat-signing-test
readonly PROBE=localhost/atomic-hat-signing-probe:latest

work="$(mktemp -d)"
cleanup() {
    podman rm -f "$REGISTRY_NAME" >/dev/null 2>&1 || true
    podman rmi -f "$PROBE" >/dev/null 2>&1 || true
    rm -rf -- "$work"
}
trap cleanup EXIT

podman run -d --rm --name "$REGISTRY_NAME" -p 127.0.0.1:5000:5000 "$REGISTRY_IMAGE" >/dev/null
for _ in {1..30}; do
    curl -fs http://localhost:5000/v2/ >/dev/null && break
    sleep 1
done

# 1. A one-file probe image, built locally (nothing downloaded).
echo "Atomic Hat signing test" > "$work/probe.txt"
tar -cf "$work/probe.tar" -C "$work" probe.txt
podman import --quiet "$work/probe.tar" "$PROBE" >/dev/null
podman push --quiet --tls-verify=false --digestfile "$work/digest" "$PROBE" "docker://${local_repo}:probe"
digest="$(< "$work/digest")"
echo "Probe pushed as ${local_repo}@${digest}"

# 2. Sign with a throwaway key. Keep these flags in step with
#    ci/sign-image.sh (CI step "Sign container image"). Test-only extras:
#    --tlog-upload=false   do not record a throwaway signature in the public
#                          Rekor log (policy.json does not require it);
#    --sign-container-identity
#                          sign the probe under the name the policy protects,
#                          since it is served from localhost, not ghcr.io.
(
    cd "$work"
    COSIGN_PASSWORD='' cosign generate-key-pair --output-key-prefix ci >/dev/null
    COSIGN_PASSWORD='' cosign generate-key-pair --output-key-prefix other >/dev/null
)
COSIGN_PASSWORD='' COSIGN_PRIVATE_KEY="$(< "$work/ci.key")" \
    cosign sign -y --new-bundle-format=false --use-signing-config=false \
    --tlog-upload=false --sign-container-identity "$repo" \
    --key env://COSIGN_PRIVATE_KEY "${local_repo}@${digest}"

# 3. Check with the image's own policy. Two small test-only config files point
#    the protected name at the local registry, and enable signature lookup
#    there (registries.d is matched on the registry actually contacted).
cat > "$work/registries.conf" <<EOF
[[registry]]
prefix = "${repo}"
location = "${local_repo}"
insecure = true
EOF
cat > "$work/registries.d.yaml" <<EOF
docker:
  localhost:5000:
    use-sigstore-attachments: true
EOF

# Fetch the probe through IMAGE's policy, trusting public key $1.
fetch_probe() {
    podman run --rm --network host --entrypoint skopeo \
        -v "$work/registries.conf:/etc/containers/registries.conf.d/99-atomic-hat-signing-test.conf:ro" \
        -v "$work/registries.d.yaml:/etc/containers/registries.d/99-atomic-hat-signing-test.yaml:ro" \
        -v "$1:/usr/share/pki/containers/atomic-hat.pub:ro" \
        "$image" copy --quiet "docker://${repo}@${digest}" dir:/var/tmp/probe
}

if ! fetch_probe "$work/ci.pub"; then
    echo "::error title=Image signing::The image's policy rejected a signature made the way release CI makes it"
    exit 1
fi
echo "PASS: the image's policy accepts the CI-style signature"

if output="$(fetch_probe "$work/other.pub" 2>&1)"; then
    echo "::error title=Image signing::The image's policy accepted a signature from the wrong key"
    exit 1
fi
# Make sure it failed on the signature, not on something unrelated.
if ! grep -q 'Source image rejected' <<< "$output"; then
    printf '%s\n' "$output"
    echo "::error title=Image signing::Unexpected failure while checking the wrong-key case"
    exit 1
fi
echo "PASS: the image's policy rejects a signature from a different key"

# 4. Attest the probe with this build's SBOM. Keep these flags in step with
#    ci/attest-sbom.sh (CI step "Attach signed SBOM"). The attestation is
#    stored under the local registry name: unlike `cosign sign`, `cosign
#    attest` has no --sign-container-identity, and no policy.json reads it.
COSIGN_PASSWORD='' COSIGN_PRIVATE_KEY="$(< "$work/ci.key")" \
    cosign attest -y --type spdxjson --predicate "$sbom" \
    --new-bundle-format=false --use-signing-config=false --tlog-upload=false \
    --key env://COSIGN_PRIVATE_KEY "${local_repo}@${digest}"

if ! bash "$here/fetch-verified-sbom.sh" "$local_repo" "$digest" "$work/ci.pub" "$work/sbom.json" "$sbom"; then
    echo "::error title=SBOM attestation::An SBOM attested the way release CI does it could not be fetched and verified"
    exit 1
fi
echo "PASS: the SBOM attestation verifies with the signing key and matches the build's SBOM"

if output="$(bash "$here/fetch-verified-sbom.sh" "$local_repo" "$digest" "$work/other.pub" "$work/sbom-other.json" 2>&1)"; then
    echo "::error title=SBOM attestation::An SBOM attestation verified against the wrong key"
    exit 1
fi
if ! grep -q 'no matching attestations' <<< "$output"; then
    printf '%s\n' "$output"
    echo "::error title=SBOM attestation::Unexpected failure while checking the wrong-key case"
    exit 1
fi
echo "PASS: the SBOM attestation is refused with a different key"
