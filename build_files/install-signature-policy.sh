#!/usr/bin/env bash
set -euo pipefail

# Make this image's container tooling (bootc, rpm-ostree, podman, skopeo)
# require a Cosign signature from the Atomic Hat release key before it
# accepts ghcr.io/nickmusselwhite/atomic-hat.
#
# Usage: install-signature-policy.sh KEY.pub [KEY.pub ...]
#
# Runs at image build time (Containerfile) with the repository's cosign*.pub
# files. It can also be run once as root on a stock Fedora Kinoite host,
# from a checkout of this repository, so that the *first* rebase is verified:
#     sudo bash build_files/install-signature-policy.sh cosign.pub
#
# It changes exactly three things, and nothing else:
#   1. /etc/pki/containers/atomic-hat*.pub
#        The public key(s). A signature from any one of them is accepted.
#        More than one key is only expected during a planned key rotation.
#   2. /etc/containers/registries.d/atomic-hat.yaml
#        Tells containers/image to look for Cosign signatures, which are
#        stored next to the image in the registry ("sigstore attachments").
#   3. /etc/containers/policy.json
#        Adds one entry for this image's repository. Every other entry in the
#        base image's file (including its "default") is kept unchanged.
#
# Scope: only this one repository is locked down. Other images (distrobox
# containers, podman pulls) keep Fedora's default policy.

readonly IMAGE_REPO="ghcr.io/nickmusselwhite/atomic-hat"
readonly KEY_DIR="/etc/pki/containers"
readonly POLICY="/etc/containers/policy.json"
readonly REGISTRIES_D="/etc/containers/registries.d/atomic-hat.yaml"

if (( $# == 0 )); then
    echo "usage: $0 KEY.pub [KEY.pub ...]" >&2
    exit 2
fi
if [[ ! -s "$POLICY" ]]; then
    echo "Missing $POLICY; refusing to create a policy from scratch." >&2
    exit 1
fi

# 1. Public keys. The first is named atomic-hat.pub, any others
#    atomic-hat-2.pub, atomic-hat-3.pub, ... Old copies are removed first so a
#    key dropped from the repository is also dropped from the image.
install -d -m 0755 "$KEY_DIR"
rm -f -- "$KEY_DIR"/atomic-hat.pub "$KEY_DIR"/atomic-hat-[0-9]*.pub
installed_keys=()
n=0
for key in "$@"; do
    n=$((n + 1))
    # Refuse anything that is not a single PEM public key (for example a
    # private key passed by mistake).
    if [[ "$(head -n1 "$key")" != "-----BEGIN PUBLIC KEY-----" ]] ||
       [[ "$(grep -c -- '-----BEGIN' "$key")" != 1 ]] ||
       ! openssl pkey -pubin -in "$key" -noout 2>/dev/null; then
        echo "Not a single PEM public key: $key" >&2
        exit 1
    fi
    if (( n == 1 )); then dest="$KEY_DIR/atomic-hat.pub"; else dest="$KEY_DIR/atomic-hat-$n.pub"; fi
    install -m 0644 "$key" "$dest"
    installed_keys+=("$dest")
    echo "Trusting $(openssl pkey -pubin -in "$key" -outform DER | sha256sum | cut -d' ' -f1) as $dest"
done

# 2. Look for signatures as registry attachments (the "<digest>.sig" tag
#    that `cosign sign --new-bundle-format=false` pushes in CI).
install -d -m 0755 "$(dirname "$REGISTRIES_D")"
cat > "$REGISTRIES_D" <<EOF
# Installed by Atomic Hat (build_files/install-signature-policy.sh).
# Fetch Cosign signatures stored alongside the image in the registry.
docker:
  ${IMAGE_REPO}:
    use-sigstore-attachments: true
EOF
chmod 0644 "$REGISTRIES_D"

# 3. Add (or replace) this repository's entry in policy.json.
#    "matchRepository" is required for Cosign signatures: they name the
#    repository, not a tag, so they cannot match a specific tag such as
#    :latest. The image digest is still covered by the signature.
#    One key -> keyPath; several (rotation) -> keyPaths, any one may sign.
python3 -I - "$POLICY" "$IMAGE_REPO" "${installed_keys[@]}" <<'PY'
import json, os, sys

policy_path, repo, *keys = sys.argv[1:]
with open(policy_path) as f:
    policy = json.load(f)

if "default" not in policy:
    sys.exit(f"{policy_path} has no 'default' entry; refusing to edit it")

requirement = {
    "type": "sigstoreSigned",
    "signedIdentity": {"type": "matchRepository"},
}
if len(keys) == 1:
    requirement["keyPath"] = keys[0]
else:
    requirement["keyPaths"] = keys

docker = policy.setdefault("transports", {}).setdefault("docker", {})
docker[repo] = [requirement]

tmp = policy_path + ".atomic-hat.tmp"
with open(tmp, "w") as f:
    json.dump(policy, f, indent=4)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, policy_path)
print(f"{policy_path}: transports.docker[{repo!r}] = {json.dumps([requirement])}")
PY
