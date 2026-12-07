#!/usr/bin/env bash
set -euo pipefail

# Validate the assembled runtime at the end of the Containerfile build and
# again after rechunking. The builder separately verifies module signatures
# cryptographically; here we verify installed runtime module metadata.
kernel="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n')"
driver_version="$(rpm -q xorg-x11-drv-nvidia --qf '%{VERSION}')"
if [[ -z "$kernel" || "$kernel" == *$'\n'* || -z "$driver_version" ]]; then
    echo 'Expected exactly one installed kernel and NVIDIA driver version.' >&2
    exit 1
fi
rpm -q "kmod-nvidia-$kernel" >/dev/null
echo "Checking NVIDIA $driver_version for $kernel"

expected_signer="$(modinfo -k "$kernel" -F signer nvidia)"
if [[ -z "$expected_signer" ]]; then
    echo 'The installed NVIDIA module has no signing identity.' >&2
    exit 1
fi
# The runtime must contain the *same* public certificate that the builder
# used to verify the module signatures cryptographically. We copy it from
# the NVIDIA artifact and check its identity against the installed modules.
# Full PKCS#7/CMS signature verification remains in build_files/nvidia-build.sh.
certificate=/usr/share/atomic-hat/certs/nvidia-module-signing.der
if [[ ! -s "$certificate" ]]; then
    echo "Missing NVIDIA module public certificate: $certificate" >&2
    exit 1
fi
openssl x509 -inform DER -in "$certificate" -noout -checkend 0
subject="$(openssl x509 -inform DER -in "$certificate" -noout -subject -nameopt RFC2253)"
# Both release and CI certificates have a single, simple CN; refuse anything
# unexpected rather than accepting a mismatch in the certificate identity.
if [[ "$subject" != "subject=CN=$expected_signer" ]]; then
    echo "NVIDIA module signer differs from embedded certificate ($subject vs $expected_signer)" >&2
    exit 1
fi
if [[ -e /etc/pki/akmods/private/private_key.priv ]]; then
    echo 'Unexpected NVIDIA private signing key in runtime image' >&2
    exit 1
fi
echo "PASS: embedded NVIDIA public certificate matches module signer $expected_signer"

for module in nvidia nvidia_modeset nvidia_drm nvidia_uvm; do
    filename="$(modinfo -k "$kernel" -F filename "$module")"
    [[ -f "$filename" ]] || { echo "Missing module file: $module ($filename)" >&2; exit 1; }
    owner="$(rpm -qf --qf '%{NAME}' "$(readlink -f "$filename")")"
    [[ "$owner" == "kmod-nvidia-$kernel" ]] || {
        echo "Module $module is owned by unexpected RPM: $owner" >&2
        exit 1
    }
    [[ "$(modinfo -k "$kernel" -F version "$module")" == "$driver_version" ]] || {
        echo "Module $module does not match NVIDIA userspace $driver_version" >&2
        exit 1
    }
    [[ "$(modinfo -k "$kernel" -F vermagic "$module")" == "$kernel "* ]] || {
        echo "Module $module has unexpected vermagic" >&2
        exit 1
    }
    [[ "$(modinfo -k "$kernel" -F signer "$module")" == "$expected_signer" ]] || {
        echo "Module $module has a different signer" >&2
        exit 1
    }
    [[ -n "$(modinfo -k "$kernel" -F sig_key "$module")" ]] || {
        echo "Module $module has no signature key ID" >&2
        exit 1
    }
    [[ -n "$(modinfo -k "$kernel" -F sig_id "$module")" ]] || {
        echo "Module $module has no signature type" >&2
        exit 1
    }
    echo "PASS: $module matches kernel, driver and signer $expected_signer"
done

# Explicit runtime packages from applications.sh, codecs, and the desktop.
# DNF installs additional dependencies that are inventoried by CI.
required_packages=(
    bootc kernel-core plasma-workspace mesa-dri-drivers
    xorg-x11-drv-nvidia xorg-x11-drv-nvidia-cuda
    xorg-x11-drv-nvidia-power xorg-x11-drv-nvidia-libs.i686
    ffmpeg ffmpeg-libs mesa-va-drivers-freeworld mesa-vulkan-drivers-freeworld
    steam steam-devices gamemode mangohud chromium 1password
    distrobox libva-nvidia-driver libva-utils fuse fuse-libs
    fish fastfetch btop inxi meld ripgrep micro gamescope tmux
    flatpak ostree libnotify
    qemu-kvm libvirt-daemon-kvm libvirt-client
    virt-manager virt-viewer virt-install edk2-ovmf swtpm
    passt virtiofsd freerdp Sunshine
)
for package in "${required_packages[@]}"; do
    if ! rpm -q "$package" >/dev/null 2>&1; then
        echo "Missing expected runtime package: $package" >&2
        exit 1
    fi
done
command -v nvidia-smi
echo 'PASS: expected Atomic Hat applications and codecs are installed'

# Never ship the NVIDIA compilation toolchain in the clean final runtime.
for package in akmods akmod-nvidia kernel-devel kernel-devel-matched \
               gcc make rpm-build dwarves kmodtool xorg-x11-drv-nvidia-kmodsrc; do
    if rpm -q "$package" >/dev/null 2>&1; then
        echo "Unexpected NVIDIA build dependency in final image: $package" >&2
        exit 1
    fi
done
echo 'PASS: NVIDIA build dependencies are absent from final image'

# Verify that the signed RPM was installed, not retained as an archive.
# The temporary build mount and the builder's export must not be present in
# either the final runtime or its rechunked representation.
for archive_dir in \
    /usr/share/atomic-hat/build-artifacts/nvidia \
    /run/atomic-hat-nvidia-rpms; do
    if [[ -e "$archive_dir" ]]; then
        echo "Unexpected NVIDIA build artifact location in final image: $archive_dir" >&2
        exit 1
    fi
done
echo 'PASS: signed NVIDIA RPM archive and temporary build mount are absent'

# The image must enforce its own Cosign signature (install-signature-policy.sh,
# docs/image-signatures.md). Check the policy entry's exact shape, that every
# key it names is a real public key, and that signatures will be looked up.
# The policy lives in /usr/share (image-managed). An /etc/containers/policy.json
# would take precedence over it, so the image must not ship one.
if [[ -e /etc/containers/policy.json ]]; then
    echo 'Unexpected /etc/containers/policy.json would shadow the image policy' >&2
    exit 1
fi
policy_keys="$(python3 -I - <<'PY'
import json, sys
repo = "ghcr.io/nickmusselwhite/atomic-hat"
policy = json.load(open("/usr/share/containers/policy.json"))
entry = policy.get("transports", {}).get("docker", {}).get(repo)
if not entry or len(entry) != 1:
    sys.exit(f"policy.json: expected exactly one requirement for {repo}, got {entry!r}")
req = entry[0]
keys = [req["keyPath"]] if "keyPath" in req else req.get("keyPaths", [])
expected = {"type", "signedIdentity", "keyPath" if "keyPath" in req else "keyPaths"}
if (req.get("type") != "sigstoreSigned"
        or req.get("signedIdentity") != {"type": "matchRepository"}
        or set(req) != expected
        or not keys
        or not all(k.startswith("/usr/share/pki/containers/atomic-hat") for k in keys)):
    sys.exit(f"policy.json: unexpected requirement for {repo}: {req!r}")
print("\n".join(keys))
PY
)"
while IFS= read -r key; do
    openssl pkey -pubin -in "$key" -noout || {
        echo "Signature policy key is missing or invalid: $key" >&2
        exit 1
    }
done <<< "$policy_keys"
# When run inside the Containerfile build, the shipped primary key must be
# byte-identical to the repository's cosign.pub.
if [[ -f /ctx/signing-keys/cosign.pub ]]; then
    cmp /ctx/signing-keys/cosign.pub /usr/share/pki/containers/atomic-hat.pub
fi
grep -Eq '^ +use-sigstore-attachments: true$' /usr/share/containers/registries.d/atomic-hat.yaml || {
    echo 'registries.d does not enable sigstore attachments for atomic-hat' >&2
    exit 1
}
echo 'PASS: policy.json requires a Cosign signature for ghcr.io/nickmusselwhite/atomic-hat'

# Network defaults (docs/network-defaults.md). firewall-offline-cmd reads the
# saved configuration without a running firewalld.
default_zone="$(firewall-offline-cmd --get-default-zone)"
if [[ "$default_zone" != atomic-hat ]]; then
    echo "Default firewall zone is $default_zone, expected atomic-hat" >&2
    exit 1
fi
# The exact list of what the zone lets in. If you change the zone file on
# purpose, change this line in the same commit so the review shows both.
# (firewall-offline-cmd prints the services sorted by name.)
expected_services='atomic-hat-sunshine dhcpv6-client mdns steam-lan-transfer steam-streaming'
zone_services="$(firewall-offline-cmd --zone=atomic-hat --list-services)"
if [[ "$zone_services" != "$expected_services" ]]; then
    echo "atomic-hat zone allows '$zone_services', expected '$expected_services'" >&2
    exit 1
fi
# Nothing may be opened by bare port numbers, protocols or rules either.
for listing in --list-ports --list-protocols --list-source-ports --list-rich-rules; do
    if [[ -n "$(firewall-offline-cmd --zone=atomic-hat "$listing")" ]]; then
        echo "atomic-hat zone has unexpected entries for $listing" >&2
        exit 1
    fi
done
# Sunshine's streaming ports only. Its web UI (TCP 47990) must not be here,
# so the UI is reachable only from the PC itself.
sunshine_ports="$(firewall-offline-cmd --service=atomic-hat-sunshine --get-ports | tr ' ' '\n' | sort | tr '\n' ' ')"
if [[ "$sunshine_ports" != '47984/tcp 47989/tcp 47998-48000/udp 48010/tcp ' ]]; then
    echo "atomic-hat-sunshine service has unexpected ports: $sunshine_ports" >&2
    exit 1
fi
echo 'PASS: default firewall zone is atomic-hat and allows only Sunshine, Steam, mDNS and DHCPv6'

# Root Podman's API socket must not be enabled in the image (40-atomic-hat.preset).
if [[ -e /etc/systemd/system/sockets.target.wants/podman.socket ]]; then
    echo 'podman.socket is enabled in the image' >&2
    exit 1
fi
# And a fresh install must not turn it on at first boot.
grep -qx 'disable podman.socket' /usr/lib/systemd/system-preset/40-atomic-hat.preset
echo 'PASS: root podman.socket is not enabled'

# Zoom comes from Flathub through the Zoom guard (docs/zoom-flatpak.md), not
# as an RPM. Check the guard is in place and switched on for every PC: the
# timer and the two user units are enabled by links shipped in /usr.
if rpm -q zoom >/dev/null 2>&1; then
    echo 'The Zoom RPM is installed; Zoom should come from the Zoom guard' >&2
    exit 1
fi
for script in /usr/libexec/atomic-hat/zoom-flatpak-guard.sh \
              /usr/libexec/atomic-hat/zoom-flatpak-guard-notify.sh; do
    test -f "$script" && test -x "$script"
    bash -n "$script"
done
for link in \
    /usr/lib/systemd/system/timers.target.wants/atomic-hat-zoom-guard.timer \
    /usr/lib/systemd/user/graphical-session.target.wants/atomic-hat-zoom-guard-notify.service \
    /usr/lib/systemd/user/graphical-session.target.wants/atomic-hat-zoom-guard-notify.path; do
    test -L "$link" && test -f "$link" || {
        echo "Zoom guard unit is not enabled: $link" >&2
        exit 1
    }
done
test -f /usr/lib/systemd/system/atomic-hat-zoom-guard.service
grep -qx 'Url=https://dl.flathub.org/repo/' /usr/share/flatpak/remotes.d/flathub.flatpakrepo
command -v notify-send >/dev/null
echo 'PASS: Zoom guard is installed and enabled; the Zoom RPM is absent'
