#!/bin/bash

set -euo pipefail

test -s /run/secrets/module_signing_key
test -s /run/secrets/module_signing_cert

# Recover the prepared kernel and certificate identity across the stage boundary.
identity=/usr/share/atomic-hat/build-artifacts/nvidia-identity/candidate.txt
test -s "${identity}"
kernel="$(sed -n 's/^kernel=//p' "${identity}")"
test -n "${kernel}"
[[ "${kernel}" != *$'\n'* ]]
expected_certificate="$(sed -n 's/^certificate-sha256=//p' "${identity}")"
test "${expected_certificate}" = "$(sha256sum /run/secrets/module_signing_cert | cut -d ' ' -f 1)"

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
# Check whether installing the built RPM introduces userspace packages.
for pkg in xorg-x11-drv-nvidia xorg-x11-drv-nvidia-libs \
           xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-cuda-libs \
           xorg-x11-drv-nvidia-power; do
    if rpm -q "${pkg}"; then
        echo "NOTE: ${pkg} present after kmod installation"
    else
        echo "PASS: ${pkg} absent after kmod installation"
    fi
done
depmod -a "${kernel}"

# Verify every module matches the prepared source and target kernel.
# Final-image validation independently checks the actual userspace driver.
driver_version="$(rpm -q akmod-nvidia --qf '%{VERSION}')"
if rpm -q xorg-x11-drv-nvidia >/dev/null; then
    test "$(rpm -q xorg-x11-drv-nvidia --qf '%{VERSION}')" = "${driver_version}"
fi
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

# Verify the builder's core OS. CUDA and nvidia-smi are checked in the
# clean runtime, where the CUDA package is explicitly installed.
rpm -q bootc kernel-core plasma-workspace mesa-dri-drivers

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

