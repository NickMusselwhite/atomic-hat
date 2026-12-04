# Image signature enforcement

Atomic Hat images are signed in CI with Cosign (`SIGNING_SECRET`, public half
in [`cosign.pub`](../cosign.pub)). The image itself carries a container
signature policy that makes `bootc upgrade` **refuse** any
`ghcr.io/nickmusselwhite/atomic-hat` image that is not signed by that key.
Without it, Fedora's default policy (`insecureAcceptAnything`) would accept
whatever the registry serves.

## What is installed, and by what

Everything is done by one script,
[`build_files/install-signature-policy.sh`](../build_files/install-signature-policy.sh),
called from the `Containerfile` (`install-signature-policy.sh image cosign.pub`)
right after the applications are installed. It writes three things, all
under `/usr/share`:

| File | Purpose |
| --- | --- |
| `/usr/share/pki/containers/atomic-hat.pub` | Copy of `cosign.pub`. During a key rotation there is also `atomic-hat-2.pub`. |
| `/usr/share/containers/registries.d/atomic-hat.yaml` | `use-sigstore-attachments: true` for this repository, so clients fetch the signature that Cosign stores next to the image (the `sha256-<digest>.sig` tag). |
| `/usr/share/containers/policy.json` | Fedora's own policy plus one added entry, shown below. Everything else in the file is kept as-is. |

Why `/usr/share` and not `/etc`: since Fedora 45 (Podman 6), Fedora ships
its container defaults in `/usr/share/containers`, and containers/image reads
`/etc/containers/policy.json` if it exists, otherwise
`/usr/share/containers/policy.json` (the first one found is used, they are
not merged). On an installed system `/usr` is read-only and replaced on every
upgrade, so the policy cannot be edited by accident and a new key shipped in
a later image simply arrives with it. The build fails if the base image ever
starts shipping an `/etc/containers/policy.json`, because that would shadow
this one.

The added `policy.json` entry:

```json
"transports": {
    "docker": {
        "ghcr.io/nickmusselwhite/atomic-hat": [
            {
                "type": "sigstoreSigned",
                "signedIdentity": { "type": "matchRepository" },
                "keyPath": "/usr/share/pki/containers/atomic-hat.pub"
            }
        ]
    }
}
```

Line by line:

- **`docker` → `ghcr.io/nickmusselwhite/atomic-hat`**: the rule applies to
  this repository, whatever the tag. Most specific scope wins, so the
  permissive `default` no longer applies to it.
- **`sigstoreSigned`**: at least one Cosign signature attached to the image
  must verify, otherwise the pull fails with
  `A signature was required, but no signature exists` or
  `... signature is not valid`.
- **`keyPath`**: the only key accepted. During a rotation this becomes
  `keyPaths` with two files, and a signature from either is accepted.
- **`matchRepository`**: Cosign signs a payload that names the repository and
  the exact manifest digest, not the tag. So this checks "the signed
  repository is `ghcr.io/nickmusselwhite/atomic-hat`", and the digest in the
  signature must equal the image being pulled. A signature copied from
  another repository is rejected.

Deliberately **not** changed: the global `default`, so podman, distrobox and
toolbox can still pull other images (for example `fedora-toolbox`). A strict
`"default": [{"type": "reject"}]` is possible but would require listing every
image you ever pull. Flatpak does not use this file.

### Checks

- `build_files/validate-final.sh` (run in the build and again after
  rechunking) fails the build unless there is no `/etc/containers/policy.json`,
  the policy entry has exactly the shape above, every key it names parses as a public key, the shipped key is
  byte-identical to `cosign.pub`, and the `registries.d` file is present.
- After `cosign sign`, CI runs
  [`build_files/verify-published-signature.sh`](../build_files/verify-published-signature.sh).
  It fetches the `.sig` artifact and checks, with plain `skopeo`, `jq` and
  `openssl`, the same things the policy checks: right repository, right
  digest, valid signature from `cosign.pub`. It also fails if the image was
  pushed to a repository other than the one hard-coded in the policy (a
  renamed or forked repository would otherwise be silently unprotected).
- CI uploads the image by digest with no tag, signs and verifies it, and only
  then points `latest` and the other tags at that digest. If signing or
  verification fails, every tag still points at the previous signed image,
  so `bootc upgrade` keeps working instead of refusing an unsigned update.
- Pull requests have no signing key and publish nothing, so they run
  [`build_files/test-image-signing.sh`](../build_files/test-image-signing.sh)
  instead: it signs a tiny probe image in a local registry with a throwaway
  key, using the release `cosign sign` flags, then has `skopeo` inside the
  newly built image fetch it under the protected name. The image's own
  policy must accept that signature and reject one checked against a
  different key. A Cosign update or policy change that would break
  `bootc upgrade` therefore fails the pull request, not the published image.

You can run that script yourself before switching to a new image:

```bash
digest=$(skopeo inspect --format '{{.Digest}}' docker://ghcr.io/nickmusselwhite/atomic-hat:latest)
bash build_files/verify-published-signature.sh ghcr.io/nickmusselwhite/atomic-hat "$digest" cosign.pub
```

## When the policy is actually enforced

The policy is only read when the deployment's origin says to. Check with
`rpm-ostree status` (or `sudo bootc status`):

- `ostree-image-signed:docker://ghcr.io/nickmusselwhite/atomic-hat:latest`
  → enforced. `bootc upgrade` keeps this mode.
- `ostree-unverified-registry:ghcr.io/nickmusselwhite/atomic-hat:latest`
  → **not** enforced; the policy is skipped. This is what a plain
  `bootc switch` without `--enforce-container-sigpolicy` produces.

To move to the enforced mode:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/nickmusselwhite/atomic-hat:latest
```

### The first rebase from stock Kinoite

Stock Kinoite does not have this policy yet, so on the very first
`rpm-ostree rebase ostree-image-signed:...` nothing would actually be
checked. Install the policy on the stock system first, from a checkout of
this repository you have reviewed. `/usr` is read-only there, so `host` mode
writes the same three files to `/etc` instead (`/etc/containers/policy.json`,
`/etc/containers/registries.d/atomic-hat.yaml`,
`/etc/pki/containers/atomic-hat.pub`), which take precedence:

```bash
git clone https://github.com/NickMusselwhite/atomic-hat && cd atomic-hat
sudo bash build_files/install-signature-policy.sh host cosign.pub
sudo rpm-ostree cleanup -p   # drop any deployment staged under the old policy
```

`rpm-ostree cleanup -p` matters: a deployment that was already staged before
the policy existed is finalized on reboot without being re-checked
(CVE-2026-16460). Then follow the rebase steps in the README.

After the first boot into Atomic Hat, remove the `/etc` copies so the
image's own policy applies from then on. Otherwise they keep shadowing it,
and a future key change shipped in the image would never take effect:

```bash
sudo bash build_files/install-signature-policy.sh host-cleanup
```

It refuses to remove anything unless the booted image ships the policy. It
deletes `/etc/containers/policy.json` outright, so if you had your own
changes in that file, re-add them afterwards.

## Rotating the signing key

### Planned rotation (old key still available)

Machines only trust the key baked into the image they are running, so a new
key must reach them inside an image signed by the old key.

1. Generate the new pair: `COSIGN_PASSWORD="" cosign generate-key-pair --output-key-prefix cosign-next`.
   Keep `cosign-next.key` out of git.
2. Commit **`cosign-next.pub`** next to `cosign.pub`. The `Containerfile`
   picks up every `cosign*.pub`, so the image now trusts both keys
   (`keyPaths`). CI still signs with the old key.
3. Let that image build, and `bootc upgrade` every machine onto it. Check
   with `jq '.transports.docker["ghcr.io/nickmusselwhite/atomic-hat"]' /usr/share/containers/policy.json`
   that both keys are listed.
4. Switch over in one commit: replace the `SIGNING_SECRET` secret of the
   `release` environment ([github-settings.md](github-settings.md)) with the contents of
   `cosign-next.key`, rename `cosign-next.pub` to `cosign.pub` (overwriting
   the old one). The next image is signed with, and trusts only, the new key.
5. Upgrade again. Destroy the old private key.

If a machine misses step 3, it is in the "lost key" case below.

### Unplanned rotation (old key lost or leaked)

New images signed with the new key will be refused, with an error such as
`Source image rejected: ... signature is not valid`. That is the policy
working, not a bug. Do **not** fix it by switching to an unverified origin.

1. Publish the new `cosign.pub` and build an image signed with the new key.
2. On each machine, get the new public key through a channel you trust (for
   example compare the file in the GitHub commit with a copy you made when
   generating it) and install it:

   ```bash
   cd atomic-hat && git pull
   sudo bash build_files/install-signature-policy.sh host cosign.pub
   sudo rpm-ostree cleanup -p
   sudo bootc upgrade
   ```

   The `/etc` policy written by `host` mode takes precedence over the old
   image's `/usr/share` policy, and trusts only the new key. Once you have
   booted the new image (which ships the new key), run
   `sudo bash build_files/install-signature-policy.sh host-cleanup`.
3. If the old key **leaked**, assume anything signed after the leak may be
   hostile. Check `rpm-ostree status` and compare the booted digest with the
   digests CI built (the Actions log prints them). If in doubt, roll back
   (`sudo bootc rollback`) or reinstall.

If a machine cannot boot into a working deployment at all, pick the previous
deployment from the GRUB menu.

### Is anything in `/etc` overriding the image?

`/etc/containers/policy.json` should not exist on a running Atomic Hat system,
except temporarily during the steps above. If it does, it replaces the
image's policy entirely (including future key changes). Check with:

```bash
ls -l /etc/containers/policy.json /etc/containers/registries.d/ /etc/pki/containers/ 2>&1
jq '.transports.docker["ghcr.io/nickmusselwhite/atomic-hat"]' /usr/share/containers/policy.json
```
