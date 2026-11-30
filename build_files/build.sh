#!/bin/bash

set -euo pipefail

test -s /run/secrets/module_signing_key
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
    akmod-nvidia \
    xorg-x11-drv-nvidia \
    xorg-x11-drv-nvidia-cuda \
    xorg-x11-drv-nvidia-power
restore_akmods_hook
trap - EXIT

# Record candidate cache inputs from the actual resolved builder, not from
# repository availability alone. This is diagnostic only: do not use this
# fingerprint to restore an RPM until the dependency closure is established.
# Keep the full installed-package inventory hash as a conservative comparison
# when evaluating which unrelated base-image updates can safely be ignored.
identity_dir=/usr/share/atomic-hat/build-artifacts/nvidia-identity
install -d -m 0755 "${identity_dir}"
{
    printf 'schema=1\nfedora=%s\narchitecture=%s\nkernel=%s\n' \
        "${fedora_version}" "${architecture}" "${kernel}"
    printf 'certificate-sha256='
    sha256sum /run/secrets/module_signing_cert | cut -d ' ' -f 1
    printf 'nvidia-source-sha256='
    sha256sum /usr/src/akmods/nvidia-kmod.latest | cut -d ' ' -f 1
    rpm -q --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
        kernel-devel kernel-devel-matched gcc make elfutils-libelf-devel \
        rpm-build redhat-rpm-config akmods kmodtool pciutils dwarves \
        util-linux openssl mokutil akmod-nvidia xorg-x11-drv-nvidia \
        xorg-x11-drv-nvidia-kmodsrc xorg-x11-drv-nvidia-cuda \
        xorg-x11-drv-nvidia-power | LC_ALL=C sort
    (
        cd /ctx
        sha256sum build.sh
        sha256sum system_files/etc/rpm/macros.nvidia-open
    )
} > "${identity_dir}/candidate.txt"
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | LC_ALL=C sort > "${identity_dir}/installed-rpms.txt"
echo 'NVIDIA candidate build identity (diagnostic only):'
cat "${identity_dir}/candidate.txt"
sha256sum "${identity_dir}/candidate.txt" "${identity_dir}/installed-rpms.txt"

# RPM scriptlets alone do not reliably build akmods in an OCI build. Build
# as an unprivileged user, then install the generated kmod RPM as root.
test "$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n')" = "${kernel}"
test -f "/usr/src/kernels/${kernel}/Makefile"
test -r /usr/src/akmods/nvidia-kmod.latest
getent passwd akmods >/dev/null
build_dir="$(mktemp -d /tmp/atomic-hat-nvidia.XXXXXXXX)"
trap 'rm -f /etc/rpm/macros.atomic-hat-signing; rm -rf "${build_dir}"' EXIT
chown akmods:akmods "${build_dir}"

# Keep the private key on the Containerfile's /tmp tmpfs. RPM's existing
# signing hook signs the modules before compression and RPM packaging.
certificate=/etc/pki/akmods/certs/public_key.der
install -D -m 0644 /run/secrets/module_signing_cert "${certificate}"
openssl x509 -inform DER -in "${certificate}" -noout -checkend 0
openssl x509 -inform DER -in "${certificate}" -pubkey -noout > "${build_dir}/cert.pub"
openssl pkey -in /run/secrets/module_signing_key -passin pass: \
    -pubout -out "${build_dir}/key.pub"
cmp "${build_dir}/cert.pub" "${build_dir}/key.pub"
install -o akmods -g akmods -m 0400 /run/secrets/module_signing_key "${build_dir}/module.key"
printf '%%_kmodtool_signmodules 1\n%%_kmodtool_signmodules_privkey %s\n%%_kmodtool_signmodules_pubkey %s\n' \
    "${build_dir}/module.key" "${certificate}" > /etc/rpm/macros.atomic-hat-signing

runuser -u akmods -- akmodsbuild \
    --kernels "${kernel}" \
    --outputdir "${build_dir}" \
    /usr/src/akmods/nvidia-kmod.latest
rm -f "${build_dir}/module.key" /etc/rpm/macros.atomic-hat-signing

shopt -s nullglob
module_rpms=("${build_dir}"/kmod-nvidia-*.rpm)
if (( ${#module_rpms[@]} == 0 )); then
    echo 'The NVIDIA build did not produce a kernel module RPM.' >&2
    exit 1
fi

# The signed kmod RPM is intended to work without the NVIDIA build toolchain.
# Check the freshly built RPM rather than an older package installed on a host.
# These are direct RPM requirements; full transaction dependencies are checked
# separately by DNF when the RPM is installed below.
for module_rpm in "${module_rpms[@]}"; do
    requirements="$(rpm -qp --requires "${module_rpm}")"
    if grep -Eq '^(akmods|akmod-nvidia|kernel-devel(-matched|-uname-r)?|gcc|make|rpm-build|dwarves|kmodtool|xorg-x11-drv-nvidia-kmodsrc)([[:space:]]|$)' <<< "${requirements}"; then
        echo "Unexpected build-only dependency in ${module_rpm}:" >&2
        echo "${requirements}" >&2
        exit 1
    fi
    echo "PASS: ${module_rpm} has no direct build-tool dependencies"
done

# Export the finished signed kmod RPMs at a stable builder-only path.
# The clean runtime installs them through a read-only build-stage bind mount;
# neither the archive nor the NVIDIA compilation toolchain is shipped in
# the final image.
artifact_dir=/usr/share/atomic-hat/build-artifacts/nvidia
install -d -m 0755 "${artifact_dir}"
install -m 0644 "${module_rpms[@]}" "${artifact_dir}/"
echo "Preserved signed NVIDIA RPMs in ${artifact_dir}"

dnf5 install -y "${module_rpms[@]}"
depmod -a "${kernel}"

# Verify every runtime module matches the kernel and user-space driver.
driver_version="$(rpm -q xorg-x11-drv-nvidia --qf '%{VERSION}')"
for module in nvidia nvidia_modeset nvidia_drm nvidia_uvm; do
    test "$(modinfo -k "${kernel}" -F version "${module}")" = "${driver_version}"
    [[ "$(modinfo -k "${kernel}" -F vermagic "${module}")" == "${kernel} "* ]]
done
[[ "$(modinfo -k "${kernel}" -F license nvidia)" == *MIT* ]]

# Verify the actual signature, including any additional NVIDIA modules.
# -noverify skips CA-chain validation for our self-signed certificate;
# -nointern restricts signature verification to that exact certificate.
openssl x509 -inform DER -in "${certificate}" -out "${build_dir}/certificate.pem"
rpm -qlp "${module_rpms[@]}" > "${build_dir}/module-files.txt"
signed_modules=0
while IFS= read -r module; do
    case "${module}" in
        *.ko.xz) xz -dc "${module}" > "${build_dir}/module.ko" ;;
        *.ko.zst) zstd -dc "${module}" > "${build_dir}/module.ko" ;;
        *.ko.gz) gzip -dc "${module}" > "${build_dir}/module.ko" ;;
        *.ko) cp "${module}" "${build_dir}/module.ko" ;;
        *) continue ;;
    esac
    /usr/src/kernels/"${kernel}"/scripts/extract-module-sig.pl -s \
        "${build_dir}/module.ko" > "${build_dir}/module.p7s"
    /usr/src/kernels/"${kernel}"/scripts/extract-module-sig.pl -0 \
        "${build_dir}/module.ko" > "${build_dir}/module.data"
    openssl cms -verify -binary -inform DER -in "${build_dir}/module.p7s" \
        -content "${build_dir}/module.data" -certfile "${build_dir}/certificate.pem" \
        -nointern -noverify -out /dev/null
    signed_modules=$((signed_modules + 1))
done < "${build_dir}/module-files.txt"
test "${signed_modules}" -ge 4
openssl x509 -inform DER -in "${certificate}" -noout -subject -fingerprint -sha256

# Verify the builder's NVIDIA userspace components and core OS. Codec,
# desktop application, and service tests now run in the clean runtime.
rpm -q bootc kernel-core plasma-workspace mesa-dri-drivers \
    xorg-x11-drv-nvidia-cuda
command -v nvidia-smi

# Remove any unrelated private key generated when akmods was installed.
rm -f /etc/pki/akmods/private/private_key.priv
dnf5 clean all

# Clean transient state created by RPM scriptlets and build tools before the
# current Containerfile RUN layer is committed. Never remove /run/secrets:
# Podman mounts NVIDIA signing secrets there for the duration of this RUN.
rm -rf -- /run/akmods /run/dnf /run/gluster /run/selinux-policy

# libselinux packages an empty /run/setrans directory, which is runtime-only
# and can be recreated through its tmpfiles.d configuration on boot.
# Use rmdir so a nonempty directory fails instead of silently losing data.
if [[ -d /run/setrans ]]; then
    rmdir -- /run/setrans
fi

# Report anything remaining so additional cleanup can be reviewed separately.
# These paths are printed, not their contents; exclude the secrets mount.
echo 'Remaining /run paths after build cleanup:'
find /run -mindepth 1 -maxdepth 2 \
    ! -path /run/secrets ! -path '/run/secrets/*' -print | sort

