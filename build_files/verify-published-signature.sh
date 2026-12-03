#!/usr/bin/env bash
set -euo pipefail

# Check that a published image has the Cosign signature that the image's own
# policy.json (install-signature-policy.sh) will demand on `bootc upgrade`.
#
# Usage: verify-published-signature.sh REPOSITORY DIGEST KEY.pub
#   e.g. verify-published-signature.sh ghcr.io/nickmusselwhite/atomic-hat \
#            sha256:8f8f... cosign.pub
#
# CI runs this right after `cosign sign`. It needs only skopeo, jq, openssl
# and sha256sum, and repeats by hand the checks containers/image makes for a
# "sigstoreSigned" + "matchRepository" policy, so each step can be audited:
#   1. the signature is stored where registries.d tells clients to look
#      (the "<repository>:sha256-<digest>.sig" tag),
#   2. the signed payload names this exact repository and image digest,
#   3. the signature over that payload verifies with KEY.pub.
# It does not check the Rekor transparency-log entry; policy.json does not
# require one either.

repo="$1"
digest="$2"
key="$3"

[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Not a sha256 digest: $digest" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# 1. Fetch the signature artifact. It is a tiny OCI image whose layers are
#    the signed payloads; copying it does not download the OS image itself.
sig_tag="${repo}:${digest/:/-}.sig"
skopeo copy --quiet "docker://${sig_tag}" "dir:${work}/sig"
manifest="${work}/sig/manifest.json"

# Several signatures may be attached; succeed if any one matches all checks.
count="$(jq '.layers | length' "$manifest")"
for ((i = 0; i < count; i++)); do
    layer_digest="$(jq -r ".layers[$i].digest" "$manifest")"
    signature="$(jq -r ".layers[$i].annotations[\"dev.cosignproject.cosign/signature\"] // empty" "$manifest")"
    payload="${work}/sig/${layer_digest#sha256:}"
    [[ -n "$signature" && -f "$payload" ]] || continue
    # The layer must be the payload its digest claims to be.
    [[ "sha256:$(sha256sum "$payload" | cut -d' ' -f1)" == "$layer_digest" ]] || continue

    # 2. The payload must name this repository and this exact digest.
    #    (matchRepository: the tag is not signed, the repository is.)
    jq -e --arg repo "$repo" --arg digest "$digest" '
        .critical.type == "cosign container image signature" and
        .critical.identity["docker-reference"] == $repo and
        .critical.image["docker-manifest-digest"] == $digest' \
        "$payload" >/dev/null || continue

    # 3. The signature must verify with the expected public key.
    base64 -d <<< "$signature" > "${work}/sig.der"
    if openssl dgst -sha256 -verify "$key" -signature "${work}/sig.der" "$payload" >/dev/null; then
        echo "PASS: ${repo}@${digest} is signed by $(basename "$key")"
        exit 0
    fi
done

echo "FAIL: no signature on ${repo}@${digest} verifies with ${key}" >&2
exit 1
