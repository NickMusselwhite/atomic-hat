# Atomic Hat

Fedora Kinoite 45 with RPM Fusion NVIDIA open kernel modules, CUDA driver
support, Mesa Freeworld, and full FFmpeg. See [graphics and multimedia
configuration](docs/rpmfusion.md) for package choices, build checks, and
Secure Boot module signing and certificate enrollment.

After a successful build on `main`, the published image will be
`ghcr.io/nickmusselwhite/atomic-hat:latest`. Pull requests build without
publishing.

## NVIDIA build

CI pins the Kinoite base digest during kernel preflight, and a local
`just build` pins it the same way: both run
[`build_files/resolve-kinoite-base.sh`](./build_files/resolve-kinoite-base.sh),
which turns `quay.io/fedora/fedora-kinoite:45` into one exact
`@sha256:` digest (local builds need `skopeo`, which Fedora Atomic ships).
The Containerfile has no default base, so a build cannot silently fall
back to the moving `:45` tag. To rebuild against a specific older base,
export `KINOITE_BASE=quay.io/fedora/fedora-kinoite@sha256:<digest>` first.

The release number itself (45) is written in one place,
[`build_files/fedora-version.sh`](./build_files/fedora-version.sh); see
[Upgrading Fedora](#upgrading-fedora).

The rechunker is pinned too: the single `FROM` line in
[`tools/chunkah/Containerfile`](./tools/chunkah/Containerfile) names an exact
digest, and `just rechunk` refuses to run without one. Dependabot opens a pull
request when chunkah or a GitHub Action used by the workflows has a new
release.

The Containerfile builds the NVIDIA kernel module in two separate stages
so that nothing used to build it ships in the image:

1. **`nvidia-prep` and `nvidia-builder`** start from the pinned Kinoite
   base, add RPM Fusion, the matching `kernel-devel` and the akmods
   toolchain, then compile the open NVIDIA module as an unprivileged user and
   sign it with the module signing key. The key is mounted only for that one
   step, as a Podman build secret. `build_files/nvidia-build.sh` then checks that
   every module is signed by the expected certificate, matches the kernel
   and driver version, and needs no build tools at runtime.
2. **`runtime` (the published image)** starts again from a fresh copy
   of the same base. It installs the signed module RPM through a temporary
   read-only mount and copies in the public certificate only. The compiler,
   the kernel headers and the private key never enter it, which
   `build_files/validate-final.sh` checks.

CI runs the same `just build` as a local build, every time from scratch.
Pull requests use a throwaway signing key and never publish. Compiling the
module takes about a minute and a half, so there is no cache of built
modules to trust or keep in sync.

## First switch from stock Fedora Kinoite

**NVIDIA first-boot prerequisite:** Stock Kinoite uses an OSTree deployment.
The initial `rpm-ostree rebase` into this container image does **not** apply
the image-managed `/usr/lib/bootc/kargs.d` settings. Without these kernel
arguments, nouveau may claim an NVIDIA GPU before the proprietary user-space
driver can initialize, causing a black screen at the Plasma login.

Before starting: make a backup, enroll the release NVIDIA module certificate
in MOK if Secure Boot is enabled, and pin your working Fedora deployment.

Then install this image's signature policy on the stock system, so the
rebase below is actually verified (stock Kinoite accepts unsigned images).
From a checkout of this repository you have reviewed:

```bash
sudo bash build_files/install-signature-policy.sh host cosign.pub
sudo rpm-ostree cleanup -p
```

After the first boot into atomic-hat, remove those temporary `/etc` copies so
the image's own policy applies:
`sudo bash build_files/install-signature-policy.sh host-cleanup`.

The image ships the same policy, so every later `bootc upgrade` refuses an
image not signed with `cosign.pub`. See
[docs/image-signatures.md](docs/image-signatures.md) for what the policy
contains, how to check it is enforced, and how to recover from a signing-key
change.

From stock Kinoite, stage the container image **without rebooting yet**:

```bash
sudo rpm-ostree rebase \
  ostree-image-signed:docker://ghcr.io/nickmusselwhite/atomic-hat:latest
```

Next, still **before the first boot into atomic-hat**, explicitly configure
the kernel arguments on the default (pending) deployment:

```bash
sudo rpm-ostree kargs \
  --append-if-missing=rd.driver.blacklist=nouveau,nova_core \
  --append-if-missing=modprobe.blacklist=nouveau,nova_core \
  --append-if-missing=nvidia-drm.modeset=1
rpm-ostree kargs
rpm-ostree status
```

Check that the three arguments appear, the default deployment is atomic-hat,
and the pinned stock Fedora deployment remains available. Only then reboot.
After login, check `nvidia-smi`, `mokutil --sb-state`, and `cat /proc/cmdline`.

This explicit step is for the **initial `rpm-ostree` migration**. Subsequent
image changes should be managed with `bootc upgrade` or
`bootc switch --enforce-container-sigpolicy` (without that flag, `bootc
switch` skips signature checks), which process the existing `kargs.d` file. Do not disable Secure Boot or
use an unsigned image reference to work around verification failures.

See [bootc kernel-argument documentation](https://bootc.dev/bootc/building/bootc-kernel-arguments.7.html)
and the [BlueBuild kargs notes](https://blue-build.org/reference/modules/kargs/).

## OCI image metadata

Clean-source builds already receive OCI title, creation time, description,
and other labels from `just build`. The version label now has the form
`45.YYYYMMDD.<GitHub-run-number>-<short-Git-SHA>` (the first number is
the Fedora release from `build_files/fedora-version.sh`); the full commit ID is
stored in `org.opencontainers.image.revision`. The GitHub workflow checks
that these labels survive rechunking, so `bootc status --verbose` can show
the image version. The OCI digest remains the definitive image identifier.

## Software inventory (SBOM)

Every image published from `main` has a signed list of every package in it
(an SPDX SBOM), attached to the image in the registry and signed with the
same key as the image. Use it to check an image for known vulnerabilities
without downloading the image. From a checkout of this repository, with
`cosign`, `skopeo` and `jq` installed:

```bash
digest=$(skopeo inspect --format '{{.Digest}}' docker://ghcr.io/nickmusselwhite/atomic-hat:latest)
bash build_files/fetch-verified-sbom.sh \
    ghcr.io/nickmusselwhite/atomic-hat "$digest" cosign.pub atomic-hat.spdx.json
grype sbom:atomic-hat.spdx.json --only-fixed
```

The script writes the file only if it is signed by `cosign.pub` and
describes exactly that digest. Cosign warns that the transparency log is
skipped; that is expected. See [docs/sbom.md](docs/sbom.md) for what is in
it, how CI makes and checks it, and why it is not in the public log.

## Network defaults

Incoming connections are refused except for Sunshine and Steam streaming
(Fedora's default accepts every port from 1025 up). Sunshine's web UI is
reachable only from the PC itself, and root Podman's API socket is off.
All three are defaults you can change on the PC; see
[docs/network-defaults.md](docs/network-defaults.md) for what is open, why,
and the exact commands.

## Boot menu names

Each deployment's boot menu entry is titled from `PRETTY_NAME` in the image's
`/usr/lib/os-release`, followed by `(ostree:N)`, where 0 is the newest
deployment and 1 the rollback. Fedora's value names the Fedora base compose
(`Fedora Linux 45.20261204.0 (Kinoite)`), so
[`set-boot-name.sh`](./build_files/set-boot-name.sh) replaces it with the
build date and GitHub run number:

```
Atomic Hat 45 (2026-12-03, build 123) (ostree:0)
Atomic Hat 45 (2026-12-02, build 122) (ostree:1)
```

Only `PRETTY_NAME` changes; `ID=fedora`, `VERSION_ID` and the rest stay
Fedora's. The Fedora compose is still in `VERSION` and `OSTREE_VERSION`.

## Known boot-time warnings and expected failures

The following messages have been observed on atomic-hat systems. They can be
benign **in the circumstances described below**; do not assume every future
occurrence is harmless without checking its details.

- **`akmods-keygen@akmods-keygen.service` fails (older images only):**
  images built before the clean-runtime split shipped `akmods`, whose
  key-generation service reported `BROKEN SYMLINK(S) TO THE DEFAULT KEY PAIR`
  because the private signing key is deliberately not shipped. Current images
  do not contain `akmods` at all (`validate-final.sh` fails the build if they
  do), so this service should no longer exist. If it still appears, check
  `rpm -q akmods` and `systemctl status akmods-keygen@akmods-keygen`.

- **`systemd-remount-fs.service` fails:** On the ComposeFS-based immutable
  root, systemd can log
  `mount: /: fsconfig() failed: overlay: No changes allowed in reconfigure`
  and `/usr/bin/mount for / exited with exit status 32`.
  This can be a nonfatal attempt to remount the immutable root, not evidence
  of filesystem corruption. Check `findmnt -no TARGET,SOURCE,FSTYPE,OPTIONS /sysroot`
  and the relevant `/etc/fstab` entries if mount options are in question;
  do not assume requested options were applied.

- **`systemd-tmpfiles-setup.service` logs path/permission errors:** On
  the inspected Atomic installation, `/home`, `/srv`, and `/root` are
  symlinks to `/var/home`, `/var/srv`, and `/var/roothome`. Stock tmpfiles
  rules can therefore report `already exists and is not a directory`.
  The stock systemd rule `z / 555 - - -` in
  `/usr/lib/tmpfiles.d/root.conf` can also log
  `fchmod() of / failed: Read-only file system` against the immutable
  ComposeFS root. The observed service still finished as `active (exited)`,
  despite a nonzero tmpfiles process exit status. These messages are
  expected **only if the symlink targets exist, writable paths work, and
  no other tmpfiles operations are failing**. Check with
  `systemctl status systemd-tmpfiles-setup.service`,
  `ls -ld /home /srv /root /var/home /var/srv /var/roothome`, and
  `sudo systemd-tmpfiles --cat-config`. Do not change permissions on
  the immutable root just to silence the warning.

These failures can make `systemctl is-system-running` return `degraded`.
Inspect `systemctl --failed` and `journalctl -b -p err` for **additional**
failures rather than treating every degraded boot as expected. No
service is masked or otherwise modified by this documentation.

## Upgrading Fedora

The Fedora release is set once, as `FEDORA_VERSION=45` in
[`build_files/fedora-version.sh`](./build_files/fedora-version.sh). The
Kinoite base tag, the CI preflight containers, the image version label and
the release checks in `nvidia-prep.sh` and `enable-rpmfusion.sh` all read
it from there, so moving to Fedora 46 is a one-line change. Third-party
`.repo` files use DNF's `$releasever`, so they follow automatically.

Open that change as a pull request and let CI build it. Things to check
while it runs, because each was verified only for the current release:

- **Kinoite and NVIDIA:** the kernel preflight confirms the new release's
  kernel headers and RPM Fusion's NVIDIA packages exist and resolve.
- **RPM Fusion keys:** `enable-rpmfusion.sh` fails if the release packages
  are not signed by the pinned keys; see the comments there before
  changing a pin.
- **Sunshine:** comes from LizardByte's `beta` repository, which follows
  `$releasever`. If it has no package for the new release yet, the Sunshine
  step fails with "No match for argument". The note on stable vs beta in
  [third-party repositories](docs/third-party-repos.md#why-sunshine-uses-the-beta-repository)
  says when to revisit that choice.
- **rpm and Podman behaviour** that the scripts rely on (how imported keys
  appear in the RPM database, where the signature policy is read from) is
  described in comments that name Fedora 45. If the build passes, those
  still hold; update the comments when you notice them.

## Repository layout

| Path | What it does |
| --- | --- |
| [`Containerfile`](./Containerfile) | The two build stages described under "NVIDIA build" |
| [`build_files/fedora-version.sh`](./build_files/fedora-version.sh) | The Fedora release the image is built on, the only place it is set ([upgrading](#upgrading-fedora)) |
| [`build_files/nvidia-prep.sh`](./build_files/nvidia-prep.sh) | Installs the NVIDIA build toolchain (builder stage only) |
| [`build_files/nvidia-build.sh`](./build_files/nvidia-build.sh) | Compiles, signs and verifies the NVIDIA module (builder stage only) |
| [`build_files/enable-rpmfusion.sh`](./build_files/enable-rpmfusion.sh) | Enables RPM Fusion after checking pinned key fingerprints ([docs](docs/rpmfusion.md)) |
| [`build_files/runtime-apps.sh`](./build_files/runtime-apps.sh), [`applications.sh`](./build_files/applications.sh) | Codecs and desktop applications for the published image |
| [`build_files/repo-keys.sh`](./build_files/repo-keys.sh) | Pinned signing keys for the 1Password and Sunshine repositories ([docs](docs/third-party-repos.md)) |
| [`build_files/install-signature-policy.sh`](./build_files/install-signature-policy.sh) | Makes `bootc upgrade` require the Cosign signature ([docs](docs/image-signatures.md)) |
| [`build_files/test-image-signing.sh`](./build_files/test-image-signing.sh) | Pull requests: checks a CI-style Cosign signature against the built image's policy ([docs](docs/image-signatures.md)) |
| [`build_files/fetch-verified-sbom.sh`](./build_files/fetch-verified-sbom.sh) | Downloads a published image's SBOM after checking its signature ([docs](docs/sbom.md)) |
| [`build_files/network-defaults.sh`](./build_files/network-defaults.sh) | Makes the locked-down `atomic-hat` firewall zone the default ([docs](docs/network-defaults.md)) |
| [`build_files/set-boot-name.sh`](./build_files/set-boot-name.sh) | Names the boot menu entry after the build date and run number |
| [`build_files/validate-final.sh`](./build_files/validate-final.sh) | Checks the finished image, before and after rechunking |
| [`system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh`](./system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh) | Installs and updates the Zoom Flatpak only if it downloads from cdn.zoom.us; daily GitHub check in [`zoom-flathub.yml`](./.github/workflows/zoom-flathub.yml) ([docs](docs/zoom-flatpak.md)) |
| [`system_files/`](./system_files) | Files copied into the image: repo definitions, kernel arguments, tmpfiles, the firewall zone and service presets |
| [`.github/workflows/build.yml`](./.github/workflows/build.yml) | Daily and per-push build, checks, publish to GHCR and signing. Each step calls a script in `ci/` |
| [`ci/`](./ci) | The workflow's steps as short, commented scripts: preflight checks, image checks, SBOM, push, sign, tag |
| [`.github/workflows/lint.yml`](./.github/workflows/lint.yml), [`ci/lint.sh`](./ci/lint.sh) | Runs shellcheck, actionlint and zizmor on every pull request and push |
| [`docs/github-settings.md`](docs/github-settings.md), [`.github/rulesets/`](./.github/rulesets) | GitHub settings the repo relies on: the main-only `release` environment for the signing keys, the ruleset on `main`, Dependabot alerts |
| [`tools/`](./tools) | One-line Containerfiles pinning chunkah, syft and the linters by digest, so Dependabot can update them |
| [`Justfile`](./Justfile) | `just build` and `just rechunk`, used by CI |

## Building locally

CI builds and publishes the image, so this is optional. On a Linux machine
with `podman`, `skopeo` and `just`:

```bash
env MODULE_SIGNING_KEY_FILE=/path/to/module-signing.key just build
just rechunk   # optional: the same layer split CI publishes
```

Without the release key, generate a throwaway key and certificate (see
`ci/prepare-module-key.sh test`) and pass both
`MODULE_SIGNING_KEY_FILE` and `MODULE_SIGNING_CERT_FILE`; that build's
NVIDIA module will only load with Secure Boot off or that certificate
enrolled. To boot a local build, run the commands above with `sudo`
(bootc only sees root's container storage), then switch:

```bash
sudo bootc switch --transport containers-storage localhost/atomic-hat:latest
```

A local image is not covered by the signature policy, which applies only to
`ghcr.io/nickmusselwhite/atomic-hat`. Switch back with
`sudo bootc switch --enforce-container-sigpolicy ghcr.io/nickmusselwhite/atomic-hat:latest`.

`just lint` runs the same linters as CI (shellcheck on every script,
actionlint and zizmor on the workflows), from the pinned images in `tools/`.

This repository started from
[ublue-os/image-template](https://github.com/ublue-os/image-template).
