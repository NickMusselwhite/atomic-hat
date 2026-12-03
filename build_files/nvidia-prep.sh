#!/bin/bash

set -euo pipefail

test -s /run/secrets/module_signing_cert

# Select the open NVIDIA module independently of the CI runner's hardware.
# Only the RPM macro is needed here. Desktop repositories and runtime
# configuration are installed independently by runtime-apps.sh.
install -D -m 0644 \
    /ctx/system_files/etc/rpm/macros.nvidia-open \
    /etc/rpm/macros.nvidia-open

fedora_version="$(rpm -E %fedora)"
architecture="$(rpm -E '%{_arch}')"
if [[ "${fedora_version}" != 45 || "${architecture}" != x86_64 ]]; then
    echo 'This package selection targets Fedora 45 on x86_64.' >&2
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

# Record the cache inputs from the actual resolved builder. The complete
# installed RPM inventory conservatively includes indirect build inputs.
identity_dir=/usr/share/atomic-hat/build-artifacts/nvidia-identity
install -d -m 0755 "${identity_dir}"
# Keep explicit presence checks for tools that may not be direct RPM
# dependencies. Their versions are covered by the full installed inventory.
required_build_packages=(
    kernel-devel kernel-devel-matched gcc make elfutils-libelf-devel
    rpm-build redhat-rpm-config akmods kmodtool pciutils dwarves
    util-linux openssl mokutil akmod-nvidia
    xorg-x11-drv-nvidia-kmodsrc binutils rpm bash perl-interpreter
)

for pkg in "${required_build_packages[@]}"; do
    if ! rpm -q "${pkg}" >/dev/null; then
        echo "ERROR: required NVIDIA build package not installed: ${pkg}" >&2
        exit 1
    fi
done

# The complete installed RPM inventory below includes the versions of all
# explicitly required packages and their installed recursive dependencies.
# Do not separately hash these overlapping package-version inventories.
{
    printf 'schema=7\nfedora=%s\narchitecture=%s\nkernel=%s\n' \
        "${fedora_version}" "${architecture}" "${kernel}"
    printf 'base-image=%s\n' "${KINOITE_BASE:?}"
    printf 'certificate-sha256='
    sha256sum /run/secrets/module_signing_cert | cut -d ' ' -f 1
    printf 'nvidia-source-sha256='
    sha256sum /usr/src/akmods/nvidia-kmod.latest | cut -d ' ' -f 1
    (
        cd /ctx
        sha256sum nvidia-prep.sh build.sh enable-rpmfusion.sh
        sha256sum keys/RPM-GPG-KEY-rpmfusion-free-fedora-2020
        sha256sum keys/RPM-GPG-KEY-rpmfusion-nonfree-fedora-2020
        sha256sum system_files/etc/rpm/macros.nvidia-open
    )
} > "${identity_dir}/candidate.txt"
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | LC_ALL=C sort > "${identity_dir}/installed-rpms.txt"
test -s "${identity_dir}/installed-rpms.txt"
echo "Recorded $(wc -l < "${identity_dir}/installed-rpms.txt") installed builder RPMs"

# Record the effective RPM configuration under the same user as akmodsbuild.
# Do not print the configuration itself; only its digest enters the identity.
# The signing macros are supplied later by build.sh, whose digest is already
# covered by candidate.txt.
runuser -u akmods -- env LC_ALL=C rpm --showrc > "${identity_dir}/rpm-config.txt"
test -s "${identity_dir}/rpm-config.txt"
(
    cd "${identity_dir}"
    printf 'cache-schema=1\n'
    sha256sum candidate.txt installed-rpms.txt rpm-config.txt
) > "${identity_dir}/cache-identity.txt"
sha256sum "${identity_dir}/cache-identity.txt" | cut -d ' ' -f 1 > "${identity_dir}/cache-key.txt"
echo 'NVIDIA conservative cache identity:'
cat "${identity_dir}/cache-identity.txt"
echo "NVIDIA conservative cache key: $(cat "${identity_dir}/cache-key.txt")"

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
