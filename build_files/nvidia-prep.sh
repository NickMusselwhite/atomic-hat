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

# Stock Kinoite does not enable RPM Fusion. Retain RPM signature checking.
dnf5 install -y \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${fedora_version}.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${fedora_version}.noarch.rpm"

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

# Runtime-only packages should not be explicitly installed here. Report if
# RPM Fusion still pulls them in as hard dependencies.
for pkg in xorg-x11-drv-nvidia xorg-x11-drv-nvidia-libs \
           xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-cuda-libs \
           xorg-x11-drv-nvidia-power; do
    if rpm -q "${pkg}"; then
        echo "NOTE: ${pkg} remains a resolved builder dependency"
    else
        echo "PASS: ${pkg} absent from prepared builder"
    fi
done

# Record candidate cache inputs from the actual resolved builder, not from
# repository availability alone. This is diagnostic only: do not use this
# fingerprint to restore an RPM until the dependency closure is established.
# Keep the full installed-package inventory hash as a conservative comparison
# when evaluating which unrelated base-image updates can safely be ignored.
identity_dir=/usr/share/atomic-hat/build-artifacts/nvidia-identity
install -d -m 0755 "${identity_dir}"
# Explicit roots include tools invoked by the kernel build scripts, even
# when their use is not expressed by the NVIDIA package's RPM requirements.
identity_packages=(
    kernel-devel kernel-devel-matched gcc make elfutils-libelf-devel
    rpm-build redhat-rpm-config akmods kmodtool pciutils dwarves
    util-linux openssl mokutil akmod-nvidia
    xorg-x11-drv-nvidia-kmodsrc binutils rpm bash perl-interpreter
)

# Verify roots before redirecting output so a missing package is visible.
for pkg in "${identity_packages[@]}"; do
    if ! rpm -q "${pkg}" >/dev/null; then
        echo "ERROR: NVIDIA fingerprint root not installed: ${pkg}" >&2
        exit 1
    fi
done

# Walk declared hard dependencies using only the installed RPM database.
# Include roots explicitly because providers-of can omit the original roots.
# This may overestimate dependencies and cannot discover every implicit
# build input; the resulting fingerprint remains diagnostic.
{
    rpm -q --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
        "${identity_packages[@]}"
    echo "Querying recursive installed NVIDIA build dependencies" >&2
    dnf5 repoquery --installed --providers-of=requires --recursive \
        --queryformat '%{name}-%{epoch}:%{version}-%{release}.%{arch}\n' \
        "${identity_packages[@]}"
} | LC_ALL=C sort -u > "${identity_dir}/build-dependencies.txt"
test -s "${identity_dir}/build-dependencies.txt"
echo 'NVIDIA declared build dependencies (diagnostic only):'
cat "${identity_dir}/build-dependencies.txt"
{
    printf 'schema=6\nfedora=%s\narchitecture=%s\nkernel=%s\n' \
        "${fedora_version}" "${architecture}" "${kernel}"
    printf 'base-image=%s\n' "${KINOITE_BASE:?}"
    printf 'certificate-sha256='
    sha256sum /run/secrets/module_signing_cert | cut -d ' ' -f 1
    printf 'nvidia-source-sha256='
    sha256sum /usr/src/akmods/nvidia-kmod.latest | cut -d ' ' -f 1
    rpm -q --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
        "${identity_packages[@]}" | LC_ALL=C sort -u
    printf 'dependency-inventory-sha256='
    sha256sum "${identity_dir}/build-dependencies.txt" | cut -d ' ' -f 1
    (
        cd /ctx
        sha256sum nvidia-prep.sh build.sh
        sha256sum system_files/etc/rpm/macros.nvidia-open
    )
} > "${identity_dir}/candidate.txt"
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | LC_ALL=C sort > "${identity_dir}/installed-rpms.txt"
echo 'NVIDIA candidate build identity (diagnostic only):'
cat "${identity_dir}/candidate.txt"
sha256sum "${identity_dir}/candidate.txt" "${identity_dir}/installed-rpms.txt"

# Record the effective RPM configuration under the same user as akmodsbuild.
# Do not print the configuration itself; only its digest enters the identity.
# The signing macros are supplied later by build.sh, whose digest is already
# covered by candidate.txt. This remains a diagnostic key until cache reuse
# and artifact authentication are implemented and tested.
runuser -u akmods -- env LC_ALL=C rpm --showrc > "${identity_dir}/rpm-config.txt"
test -s "${identity_dir}/rpm-config.txt"
(
    cd "${identity_dir}"
    printf 'cache-schema=1\n'
    sha256sum candidate.txt installed-rpms.txt rpm-config.txt
) > "${identity_dir}/cache-identity.txt"
sha256sum "${identity_dir}/cache-identity.txt" | cut -d ' ' -f 1 > "${identity_dir}/cache-key.txt"
echo 'NVIDIA conservative cache identity (diagnostic only):'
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
