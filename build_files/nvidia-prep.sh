#!/bin/bash

set -euo pipefail

# Install everything needed to compile the NVIDIA kernel module, but do not
# compile it yet. nvidia-build.sh compiles and signs it in the next stage, which is
# the only step that receives the private signing key.

# Select the open NVIDIA module independently of the CI runner's hardware.
# Only the RPM macro is needed here. Desktop repositories and runtime
# configuration are installed independently by runtime-apps.sh.
install -D -m 0644 \
    /ctx/system_files/etc/rpm/macros.nvidia-open \
    /etc/rpm/macros.nvidia-open

# The base image must be the Fedora release named in fedora-version.sh.
# shellcheck source=build_files/fedora-version.sh
source /ctx/fedora-version.sh
fedora_version="$(rpm -E %fedora)"
architecture="$(rpm -E '%{_arch}')"
if [[ "${fedora_version}" != "${FEDORA_VERSION}" || "${architecture}" != x86_64 ]]; then
    echo "This package selection targets Fedora ${FEDORA_VERSION} on x86_64," >&2
    echo "but the base image is Fedora ${fedora_version} on ${architecture}." >&2
    exit 1
fi

# Use the kernel IN the image, never uname -r (the builder's kernel).
kernel="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n')"
if [[ -z "${kernel}" || "${kernel}" == *$'\n'* ]]; then
    echo 'Expected exactly one kernel-core in the base image.' >&2
    exit 1
fi

# Stock Kinoite does not enable RPM Fusion. Installing its release packages
# straight from a URL would skip signature checks (DNF's localpkg_gpgcheck is
# off by default), so enable-rpmfusion.sh first verifies them against pinned
# RPM Fusion key fingerprints. See that script for the full explanation.
bash /ctx/enable-rpmfusion.sh

# Fail if matching headers are unavailable; retry with a newer base image.
dnf5 install -y --setopt=install_weak_deps=False \
    "kernel-devel-${kernel}" \
    "kernel-devel-matched-${kernel}" \
    gcc make elfutils-libelf-devel rpm-build redhat-rpm-config \
    akmods kmodtool pciutils dwarves util-linux openssl mokutil

# Fedora Atomic's automatic hook invokes akmodsbuild as root and makes the
# DNF transaction fail. Defer only that hook to the explicit unprivileged
# build below; restore the packaged script immediately after installation.
akmods_hook="$(rpm -ql akmods | grep '/akmods-ostree-post$')"
test -f "${akmods_hook}"
mv "${akmods_hook}" "${akmods_hook}.atomic-hat-original"
restore_akmods_hook() {
    mv -f "${akmods_hook}.atomic-hat-original" "${akmods_hook}"
}
trap restore_akmods_hook EXIT
printf '#!/bin/sh\nexit 0\n' > "${akmods_hook}"
chmod 0755 "${akmods_hook}"
dnf5 install -y --exclude='kernel*' --setopt=install_weak_deps=False \
    akmod-nvidia
restore_akmods_hook
trap - EXIT

# akmods may generate an unrelated key during package installation.
# Never preserve that private key in the preparation image layer.
rm -f /etc/pki/akmods/private/private_key.priv
if [[ -d /etc/pki/akmods/private ]]; then
    test -z "$(find /etc/pki/akmods/private -mindepth 1 -print)"
fi

# Avoid committing transient package-install state between stages.
rm -rf -- /run/akmods /run/dnf /run/gluster /run/selinux-policy
if [[ -d /run/setrans ]]; then
    rmdir -- /run/setrans
fi
