#!/usr/bin/env bash
set -euo pipefail

# Make container tooling (bootc, rpm-ostree, podman, skopeo) require a Cosign
# signature from the Atomic Hat release key before it accepts
# ghcr.io/nickmusselwhite/atomic-hat. Explained in docs/image-signatures.md.
#
# Usage:
#   install-signature-policy.sh image KEY.pub [KEY.pub ...]
#       Image build (Containerfile). Writes under /usr/share, which is part of
#       the image, read-only on the installed system, and replaced on every
#       upgrade, so a rotated key arrives with the image.
#   install-signature-policy.sh host KEY.pub [KEY.pub ...]
#       Run once as root on a stock Fedora Kinoite host, before the first
#       rebase, so that rebase is verified too. /usr is read-only there, so
#       the same files go to /etc, which takes precedence over /usr/share.
#   install-signature-policy.sh host-cleanup
#       Run once after first booting into Atomic Hat. Removes the /etc copies
#       made by "host", so the image's /usr/share policy (and future key
#       changes shipped in it) is what applies.
#
# Lookup order used by containers/image (Fedora 45 / Podman 6), first found
# wins for policy.json; same-named registries.d files in /etc override
# /usr/share:
#     /etc/containers/policy.json, then /usr/share/containers/policy.json
#
# Each mode writes exactly three things in its prefix ($PREFIX is /usr/share
# for "image", /etc for "host"):
#   1. $PREFIX/pki/containers/atomic-hat*.pub
#        The public key(s). A signature from any one of them is accepted.
#        More than one key is only expected during a planned key rotation.
#   2. $PREFIX/containers/registries.d/atomic-hat.yaml
#        Tells containers/image to look for Cosign signatures, which are
#        stored next to the image in the registry ("sigstore attachments").
#   3. $PREFIX/containers/policy.json
#        The policy currently in effect, plus one entry for this repository.
#        Every other entry (including "default") is kept unchanged.
#
# Scope: only this one repository is locked down. Other images (distrobox
# containers, podman pulls) keep Fedora's default policy.

readonly IMAGE_REPO="ghcr.io/nickmusselwhite/atomic-hat"

mode="${1:-}"
shift || true
case "$mode" in
    image) prefix=/usr/share ;;
    host) prefix=/etc ;;
    host-cleanup)
        if ! grep -qF "\"$IMAGE_REPO\"" /usr/share/containers/policy.json 2>/dev/null; then
            echo "The booted image does not ship the Atomic Hat policy; keeping /etc copies." >&2
            exit 1
        fi
        rm -fv -- /etc/containers/policy.json \
            /etc/containers/registries.d/atomic-hat.yaml \
            /etc/pki/containers/atomic-hat.pub /etc/pki/containers/atomic-hat-[0-9]*.pub
        echo "Now using the image's /usr/share/containers/policy.json"
        exit 0
        ;;
    *)
        echo "usage: $0 image|host KEY.pub [KEY.pub ...]" >&2
        echo "       $0 host-cleanup" >&2
        exit 2
        ;;
esac
if (( $# == 0 )); then
    echo "No public key given." >&2
    exit 2
fi

key_dir="$prefix/pki/containers"
policy_out="$prefix/containers/policy.json"
registries_d="$prefix/containers/registries.d/atomic-hat.yaml"

# Start from whichever policy is in effect now.
if [[ -s /etc/containers/policy.json ]]; then
    policy_in=/etc/containers/policy.json
    if [[ "$mode" == image ]]; then
        # It would shadow the /usr/share file written below.
        echo "The base image has /etc/containers/policy.json; expected only /usr/share." >&2
        exit 1
    fi
elif [[ -s /usr/share/containers/policy.json ]]; then
    policy_in=/usr/share/containers/policy.json
else
    echo "No policy.json in /etc or /usr/share; refusing to create one from scratch." >&2
    exit 1
fi

# 1. Public keys. The first is named atomic-hat.pub, any others
#    atomic-hat-2.pub, atomic-hat-3.pub, ... Old copies are removed first so a
#    key dropped from the repository is also dropped from the policy.
install -d -m 0755 "$key_dir"
rm -f -- "$key_dir"/atomic-hat.pub "$key_dir"/atomic-hat-[0-9]*.pub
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
    if (( n == 1 )); then dest="$key_dir/atomic-hat.pub"; else dest="$key_dir/atomic-hat-$n.pub"; fi
    install -m 0644 "$key" "$dest"
    installed_keys+=("$dest")
    echo "Trusting $(openssl pkey -pubin -in "$key" -outform DER | sha256sum | cut -d' ' -f1) as $dest"
done

# 2. Look for signatures as registry attachments (the "<digest>.sig" tag
#    that `cosign sign --new-bundle-format=false` pushes in CI).
install -d -m 0755 "$(dirname "$registries_d")"
cat > "$registries_d" <<EOF
# Installed by Atomic Hat (build_files/install-signature-policy.sh).
# Fetch Cosign signatures stored alongside the image in the registry.
docker:
  ${IMAGE_REPO}:
    use-sigstore-attachments: true
EOF
chmod 0644 "$registries_d"

# 3. Add (or replace) this repository's entry in policy.json.
#    "matchRepository" is required for Cosign signatures: they name the
#    repository, not a tag, so they cannot match a specific tag such as
#    :latest. The image digest is still covered by the signature.
#    One key -> keyPath; several (rotation) -> keyPaths, any one may sign.
python3 -I - "$policy_in" "$policy_out" "$IMAGE_REPO" "${installed_keys[@]}" <<'PY'
import json, os, sys

policy_in, policy_out, repo, *keys = sys.argv[1:]
with open(policy_in) as f:
    policy = json.load(f)

if "default" not in policy:
    sys.exit(f"{policy_in} has no 'default' entry; refusing to edit it")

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

os.makedirs(os.path.dirname(policy_out), exist_ok=True)
tmp = policy_out + ".atomic-hat.tmp"
with open(tmp, "w") as f:
    json.dump(policy, f, indent=4)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, policy_out)
print(f"{policy_out} (from {policy_in}): transports.docker[{repo!r}] = {json.dumps([requirement])}")
PY
