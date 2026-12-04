# Software inventory (SBOM)

Every image published from `main` comes with an SBOM (software bill of
materials): a list of every package in that exact image, with versions. It
is signed with the same Cosign key as the image (`cosign.pub`) and attached
to the image in the registry. With it you can check an image for known
vulnerabilities without downloading the image, and see exactly what changed
between two builds.

## What it contains

[SPDX 2.3](https://spdx.github.io/spdx-spec/v2.3/) JSON, made by
[syft](https://github.com/anchore/syft) from the finished (rechunked) image.
For a Kinoite 45 base that is about 8 MB and lists:

- every installed RPM (about 1,700 in stock Kinoite, more here), with
  epoch, version, release and architecture, and a package URL such as
  `pkg:rpm/fedora/bash@5.3.15-2.fc45?arch=x86_64&distro=fedora-45` that
  scanners use to look up Fedora advisories;
- Go modules compiled into binaries, and Python packages.

Left out on purpose, to keep it readable: the list of files each RPM owns
and the individual kernel module files (the kernel and the NVIDIA kmod are
listed as RPMs). The details and the exact syft settings are in
[`ci/sbom.sh`](../ci/sbom.sh).

## How CI makes and checks it

| Step (`.github/workflows/build.yml`) | Script | Runs on |
| --- | --- | --- |
| Generate SBOM | [`ci/sbom.sh`](../ci/sbom.sh) | every build, pull requests included |
| Test image signing against the image's policy | [`build_files/test-image-signing.sh`](../build_files/test-image-signing.sh) | pull requests |
| Attach signed SBOM | [`ci/attest-sbom.sh`](../ci/attest-sbom.sh) | `main` only |
| Verify published SBOM | [`build_files/fetch-verified-sbom.sh`](../build_files/fetch-verified-sbom.sh) | `main` only |

1. **Generate.** syft (pinned by digest in
   [`tools/syft/Containerfile`](../tools/syft/Containerfile), updated by
   Dependabot) reads the image through a read-only mount, with no network.
   The build fails unless the SBOM's RPM list is identical to `rpm -qa` in
   the image.
2. **Rehearse (pull requests).** A pull request has no signing key and
   publishes nothing, so the signing test attaches the SBOM to a probe image
   in a throwaway local registry with a throwaway key, using the release
   flags, then fetches it back with the same script you use. It must verify
   with that key and be refused with another.
3. **Attach (main).** After the image signature is verified, `cosign attest`
   wraps the SBOM in an [in-toto](https://in-toto.io/) statement whose
   subject is the image digest, signs it, and uploads it next to the image as
   the tag `sha256-<digest>.att`.
4. **Verify (main).** CI downloads it again, checks the signature against
   `cosign.pub`, checks it names this repository and digest, and that it is
   byte-for-byte the SBOM from step 1. Only then are the tags (`latest` last)
   moved, so a tagged image always has its SBOM.

### Not in Sigstore's public log

The image signature is recorded in Sigstore's public transparency log
(Rekor); the SBOM attestation is not (`--tlog-upload=false`), because the
public Rekor refuses attestations this large
([sigstore/cosign#3599](https://github.com/sigstore/cosign/issues/3599)).
Verifying it therefore needs `--insecure-ignore-tlog=true`, and Cosign prints
a warning. The check that matters still happens: the attestation must be
signed by the key in `cosign.pub`. What is lost is a public, timestamped
record that would show if the key had been used to sign an SBOM you did not
expect. If the key ever leaks, treat SBOMs, like images, as untrusted (see
[image signatures](image-signatures.md#unplanned-rotation-old-key-lost-or-leaked)).

### What it does not change

Machines do not download the SBOM, and `bootc upgrade` does not check it:
the image's `policy.json` only requires the image signature (`.sig`), which
is unchanged. The SBOM describes the image; it does not make it safer to
install.

## Get and verify the SBOM

You need [cosign](https://docs.sigstore.dev/cosign/system_config/installation/)
(version 2 or 3), `skopeo` and `jq`, and a checkout of this repository you
have reviewed (for `cosign.pub` and the script).

```bash
git clone https://github.com/NickMusselwhite/atomic-hat && cd atomic-hat

# The image you care about, by digest. For the image a machine is running,
# take the digest from `sudo bootc status` instead.
digest=$(skopeo inspect --format '{{.Digest}}' docker://ghcr.io/nickmusselwhite/atomic-hat:latest)

bash build_files/fetch-verified-sbom.sh \
    ghcr.io/nickmusselwhite/atomic-hat "$digest" cosign.pub atomic-hat.spdx.json
```

The script writes `atomic-hat.spdx.json` only if the attestation is signed by
`cosign.pub` and names exactly that repository and digest. Expect the
`--insecure-ignore-tlog` warning explained above.

Without the script, the same thing by hand (this skips the subject check;
cosign still checks the key and that the attestation is attached to that
digest):

```bash
cosign verify-attestation --key cosign.pub --type spdxjson --insecure-ignore-tlog=true \
    "ghcr.io/nickmusselwhite/atomic-hat@$digest" |
    tail -n 1 | jq -r .payload | base64 -d | jq .predicate > atomic-hat.spdx.json
```

## Scan it for known vulnerabilities

[grype](https://github.com/anchore/grype) reads the SBOM directly:

```bash
grype sbom:atomic-hat.spdx.json --only-fixed
```

`--only-fixed` hides vulnerabilities that have no fixed package yet; leave it
out for the full list. Grype downloads its vulnerability database on first
run. The scan uses the Fedora and RPM Fusion package versions in the SBOM,
so a vulnerability fixed by a newer Fedora update shows up until a rebuild
picks that update up (the image is rebuilt daily). Other scanners that read
SPDX, such as Trivy (`trivy sbom atomic-hat.spdx.json`), work too.

## Compare two builds

```bash
jq -r '.packages[] | "\(.name) \(.versionInfo)"' old.spdx.json | sort > old.txt
jq -r '.packages[] | "\(.name) \(.versionInfo)"' new.spdx.json | sort > new.txt
diff old.txt new.txt
```
