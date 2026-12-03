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

The build tools are pinned too. The rechunker (`CHUNKAH_IMAGE`) and the
disk-image builder (`BIB_IMAGE`) are set to exact digests in
[`image-template.env`](./image-template.env), which both CI and the
Justfile read; recipes refuse to run them without a digest. Renovate
proposes digest updates as pull requests.

The Containerfile builds the NVIDIA kernel module in two separate stages
so that nothing used to build it ships in the image:

1. **`nvidia-prep` and `nvidia-builder`** start from the pinned Kinoite
   base, add RPM Fusion, the matching `kernel-devel` and the akmods
   toolchain, then compile the open NVIDIA module as an unprivileged user and
   sign it with the module signing key. The key is mounted only for that one
   step, as a Podman build secret. `build_files/build.sh` then checks that
   every module is signed by the expected certificate, matches the kernel
   and driver version, and needs no build tools at runtime.
2. **`runtime-test` (the published image)** starts again from a fresh copy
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
`45.YYYYMMDD.<GitHub-run-number>-<short-Git-SHA>`; the full commit ID is
stored in `org.opencontainers.image.revision`. The GitHub workflow checks
that these labels survive rechunking, so `bootc status --verbose` can show
the image version. The OCI digest remains the definitive image identifier.

## Known boot-time warnings and expected failures

The following messages have been observed on atomic-hat systems. They can be
benign **in the circumstances described below**; do not assume every future
occurrence is harmless without checking its details.

- **`akmods-keygen@akmods-keygen.service` fails:** NVIDIA kernel modules are
  signed during the image build. The deployed public certificate is enrolled in
  MOK, while the private signing key is deliberately **not** shipped to the
  installed system. Fedora's key-generation service may therefore report
  `BROKEN SYMLINK(S) TO THE DEFAULT KEY PAIR` with
  `/etc/pki/akmods/private/private_key.priv: BROKEN`. This is expected
  **when the prebuilt NVIDIA module is signed, its certificate is enrolled, and
  the driver loads**. Check with `modinfo -F signer nvidia`, `nvidia-smi`, and
  `sudo mokutil --test-key /etc/pki/akmods/certs/public_key.der`.
  Never distribute the private signing key just to silence this service.
  Local kernel-module builds/signing may require additional setup.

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
failures rather than treating every degraded boot as expected. Neither
service is masked or otherwise modified by this documentation.

## ToDo
- [ ] Sunshine?
- [ ] VM Software?
- [ ] Dev Stack?

## Original template documentation

This repository is meant to be a template for building your own custom [bootc](https://github.com/bootc-dev/bootc) image. This template is the recommended way to make customizations to any image published by the Universal Blue Project.

# Community

If you have questions about this template after following the instructions, try the following spaces:
- [Universal Blue Forums](https://universal-blue.discourse.group/)
- [Universal Blue Discord](https://discord.gg/8RZGC3uFzA)
- [bootc discussion forums](https://github.com/bootc-dev/bootc/discussions) - This is not an Universal Blue managed space, but is an excellent resource if you run into issues with building bootc images.

# How to Use

To get started on your first bootc image, simply read and follow the steps in the next few headings.
If you prefer instructions in video form, TesterTech created an excellent tutorial, embedded below.

[![Video Tutorial](https://img.youtube.com/vi/IxBl11Zmq5w/0.jpg)](https://www.youtube.com/watch?v=IxBl11Zmq5wE)

## Step 0: Prerequisites

These steps assume you have the following:
- A Github Account
- A machine running a bootc image (e.g. Bazzite, Bluefin, Aurora, or Fedora Atomic)
- Experience installing and using CLI programs

## Step 1: Preparing the Template

### Step 1a: Copying the Template

Select `Use this Template` on this page. You can set the name and description of your repository to whatever you would like, but all other settings should be left untouched.

Once you have finished copying the template, you need to enable the Github Actions workflows for your new repository.
To enable the workflows, go to the `Actions` tab of the new repository and click the button to enable workflows.

### Step 1b: Cloning the New Repository

Here I will defer to the much superior GitHub documentation on the matter. You can use whichever method is easiest.
[GitHub Documentation](https://docs.github.com/en/repositories/creating-and-managing-repositories/cloning-a-repository)

Once you have the repository on your local drive, proceed to the next step.

## Step 2: Initial Setup

### Step 2a: Creating a Cosign Key

Container signing is important for end-user security and is enabled on all Universal Blue images. By default the image builds *will fail* if you don't.

First, install the [cosign CLI tool](https://edu.chainguard.dev/open-source/sigstore/cosign/how-to-install-cosign/#installing-cosign-with-the-cosign-binary)
With the cosign tool installed, run inside your repo folder:

```bash
COSIGN_PASSWORD="" cosign generate-key-pair
```

The signing key will be used in GitHub Actions and will not work if it is password protected.

> [!WARNING]
> Be careful to *never* accidentally commit `cosign.key` into your git repo. If this key goes out to the public, the security of your repository is compromised.

Next, you need to add the key to GitHub. This makes use of GitHub's secret signing system.

<details>
    <summary>Using the Github Web Interface (preferred)</summary>

Go to your repository settings, under `Secrets and Variables` -> `Actions`
![image](https://user-images.githubusercontent.com/1264109/216735595-0ecf1b66-b9ee-439e-87d7-c8cc43c2110a.png)
Add a new secret and name it `SIGNING_SECRET`, then paste the contents of `cosign.key` into the secret and save it. Make sure it's the .key file and not the .pub file. Once done, it should look like this:
![image](https://user-images.githubusercontent.com/1264109/216735690-2d19271f-cee2-45ac-a039-23e6a4c16b34.png)
</details>
<details>
<summary>Using the Github CLI</summary>

If you have the `github-cli` installed, run:

```bash
gh secret set SIGNING_SECRET < cosign.key
```
</details>

### Step 2b: Choosing Your Base Image

To choose a base image, simply modify the line in the container file starting with `FROM`. This will be the image your image derives from, and is your starting point for modifications.
For a base image, you can choose any of the Universal Blue images or start from a Fedora Atomic system. Below this paragraph is a dropdown with a non-exhaustive list of potential base images.

<details>
    <summary>Base Images</summary>

- Bazzite: `ghcr.io/ublue-os/bazzite:stable`
- Aurora: `ghcr.io/ublue-os/aurora:stable`
- Bluefin: `ghcr.io/ublue-os/bluefin:stable`
- Universal Blue Base: `ghcr.io/ublue-os/base-main:latest`
- Fedora: `quay.io/fedora/fedora-bootc:44`

You can find more Universal Blue images on the [packages page](https://github.com/orgs/ublue-os/packages).
</details>

If you don't know which image to pick, choosing the one your system is currently on is the best bet for a smooth transition. To find out what image your system currently uses, run the following command:
```bash
sudo bootc status
```
This will show you all the info you need to know about your current image. The image you are currently on is displayed after `Booted image:`. Paste that information after the `FROM` statement in the Containerfile to set it as your base image.

### Step 2c: Changing Names

Change the `IMAGE_NAME` and `REPO_ORGANIZATION` variable inside the `image-template.env`

To commit and push all the files changed and added in step 2 into your Github repository:
```bash
git add Containerfile image-template.env cosign.pub
git commit -m "Initial Setup"
git push
```
Once pushed, go look at the Actions tab on your Github repository's page.  The green checkmark should be showing on the top commit, which means your new image is ready!

## Step 3: Switch to Your Image

From your bootc system, run the following command substituting in your Github username and image name where noted.
```bash
sudo bootc switch ghcr.io/<username>/<image_name>
```
This should queue your image for the next reboot, which you can do immediately after the command finishes. You have officially set up your custom image! See the following section for an explanation of the important parts of the template for customization.

# Repository Contents

## Containerfile

The [Containerfile](./Containerfile) defines the operations used to customize the selected image.This file is the entrypoint for your image build, and works exactly like a regular podman Containerfile. For reference, please see the [Podman Documentation](https://docs.podman.io/en/latest/Introduction.html).

## build.sh

The [build.sh](./build_files/build.sh) script compiles and signs the NVIDIA
kernel modules using the environment created by
[nvidia-prep.sh](./build_files/nvidia-prep.sh). Desktop package changes belong
in [runtime-apps.sh](./build_files/runtime-apps.sh) and its application
installer, not the NVIDIA builder. The shared
[validate-final.sh](./build_files/validate-final.sh) checks the runtime.

## build.yml

The [build.yml](./.github/workflows/build.yml) Github Actions workflow creates your custom OCI image and publishes it to the Github Container Registry (GHCR). By default, the image name will match the Github repository name.

# Building Disk Images

This template provides an out of the box workflow for creating disk images (ISO, qcow, raw) for your custom OCI image which can be used to directly install onto your machines.

This template provides a way to upload the disk images that is generated from the workflow to a S3 bucket. The disk images will also be available as an artifact from the job, if you wish to use an alternate provider. To upload to S3 we use [rclone](https://rclone.org/) which is able to use [many S3 providers](https://rclone.org/s3/).

## Setting Up ISO Builds

The [build-disk.yml](./.github/workflows/build-disk.yml) Github Actions workflow creates a disk image from your OCI image by utilizing the [bootc-image-builder](https://osbuild.org/docs/bootc/). In order to use this workflow you must complete the following steps:

1. Modify `disk_config/iso.toml` to point to your custom container image before generating an ISO image.
2. If you changed your image name from the default in `build.yml` then in the `build-disk.yml` file edit the `IMAGE_REGISTRY`, `IMAGE_NAME` and `DEFAULT_TAG` environment variables with the correct values. If you did not make changes, skip this step.
3. Finally, if you want to upload your disk images to S3 then you will need to add your S3 configuration to the repository's Action secrets. This can be found by going to your repository settings, under `Secrets and Variables` -> `Actions`. You will need to add the following
  - `S3_PROVIDER` - Must match one of the values from the [supported list](https://rclone.org/s3/)
  - `S3_BUCKET_NAME` - Your unique bucket name
  - `S3_ACCESS_KEY_ID` - It is recommended that you make a separate key just for this workflow
  - `S3_SECRET_ACCESS_KEY` - See above.
  - `S3_REGION` - The region your bucket lives in. If you do not know then set this value to `auto`.
  - `S3_ENDPOINT` - This value will be specific to the bucket as well.

Once the workflow is done, you'll find the disk images either in your S3 bucket or as part of the summary under `Artifacts` after the workflow is completed.

# Artifacthub

This template comes with the necessary tooling to index your image on [artifacthub.io](https://artifacthub.io). Use the `artifacthub-repo.yml` file at the root to verify yourself as the publisher. This is important to you for a few reasons:

- The value of artifacthub is it's one place for people to index their custom images, and since we depend on each other to learn, it helps grow the community. 
- You get to see your pet project listed with the other cool projects in Cloud Native.
- Since the site puts your README front and center, it's a good way to learn how to write a good README, learn some marketing, finding your audience, etc. 

[Discussion Thread](https://universal-blue.discourse.group/t/listing-your-custom-image-on-artifacthub/6446)

# Justfile Documentation

The `Justfile` contains various commands and configurations for building and managing container images and virtual machine images using Podman and other utilities. It is also used inside Github Actions.

## Required Utilities

Container build:
- [just](https://just.systems/man/en/introduction.html)
- [podman](https://docs.podman.io/en/latest)
- [jq](https://jqlang.org)

These are usually preinstalled on Universal Blue's Bootc Images.

Linting:
- shfmt
- shellcheck

## Environment Variables

These are all sourced from the `image-template.env` file.

- `image_name`: The name of the image (default: "image-template").
- `default_tag`: The default tag for the image (default: "latest").
- `bib_image`: The Bootc Image Builder (BIB) image, pinned to an exact `@sha256:` digest.
- `chunkah_image`: The chunkah rechunker image used by `just rechunk`, pinned to an exact `@sha256:` digest.

## Building The Image

All these recipes will work (with default values) without supplying any arguments to them, e.g. `just build`

### `just build`

Builds a container image using Podman.

```bash
just build $target_image $tag
```

Arguments:
- `$target_image`: The tag you want to apply to the image (default: `$image_name`).
- `$tag`: The tag for the image (default: `$default_tag`).

### Rechunking
We can flatten the layers of container images to make sure there isn't a single huge layer when your image gets published.
This does not make your image faster to download, just provides better resumability.

#### `just ostree-rechunk`
Rechunks the existing Image with [rpm-ostree](https://coreos.github.io/rpm-ostree/build-chunked-oci/)

```bash
just ostree-rechunk $target_image $tag
```

#### `just rechunk`
Rechunks the existing Image with [chunkah](https://github.com/coreos/chunkah), this is probably gonna be the default here at some point, try it out, it's cool.

```bash
just rechunk $target_image $tag
```

### Switching to the locally built image for testing

The image has to be in the containers-storage owned by root, to be able to rebase to it, see the `_rootful_load_image` recipe.

`sudo just build` and `sudo just ostree-rechunk` builds directly as root and allows you to skip the transfer to the root containers-storage.

You can rebase to all the images that are in your containers-storage:

```
sudo podman image list --filter=label=containers.bootc=1
```

See [man bootc switch](https://bootc.dev/bootc/man/bootc-switch.8.html) for more info.

```
sudo bootc switch --transport containers-storage localhost/myimage:latest
```

and reboot your system!

## Building and Running Virtual Machines and ISOs

The below commands all build QCOW2 images. To produce or use a different type of image, substitute in the command with that type in the place of `qcow2`. The available types are `qcow2`, `iso`, and `raw`.

### `just build-qcow2`

Builds a QCOW2 virtual machine image.

```bash
just build-qcow2 $target_image $tag
```

### `just rebuild-qcow2`

Rebuilds a QCOW2 virtual machine image.

```bash
just rebuild-vm $target_image $tag
```

### `just run-vm-qcow2`

Runs a virtual machine from a QCOW2 image.

```bash
just run-vm-qcow2 $target_image $tag
```

### `just spawn-vm`

Runs a virtual machine using systemd-vmspawn.

```bash
just spawn-vm rebuild="0" type="qcow2" ram="6G"
```

## File Management

### `just check`

Checks the syntax of all `.just` files and the `Justfile`.

### `just fix`

Fixes the syntax of all `.just` files and the `Justfile`.

### `just clean`

Cleans the repository by removing build artifacts.

### `just lint`

Runs shell check on all Bash scripts.

### `just format`

Runs shfmt on all Bash scripts.

## Additional resources

For additional driver support, ublue maintains a set of scripts and container images available at [ublue-akmod](https://github.com/ublue-os/akmods). These images include the necessary scripts to install multiple kernel drivers within the container (Nvidia, OpenRazer, Framework...). The documentation provides guidance on how to properly integrate these drivers into your container image.

## Community Examples

These are images derived from this template (or similar enough to this template). Reference them when building your image!

- [m2Giles' OS](https://github.com/m2giles/m2os)
- [bOS](https://github.com/bsherman/bos)
- [Homer](https://github.com/bketelsen/homer/)
- [Amy OS](https://github.com/astrovm/amyos)
- [VeneOS](https://github.com/Venefilyn/veneos)

