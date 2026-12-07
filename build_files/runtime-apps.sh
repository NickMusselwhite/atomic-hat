#!/usr/bin/env bash
set -euo pipefail

# Install the desktop software into the clean runtime.
# NVIDIA modules were signed in nvidia-builder and installed from a temporary
# read-only mount; do not install akmods or compilation dependencies here.

# applications.sh depends on the signed third-party repository definitions,
# 1Password group reservations, and other system customizations.
cp -avf /ctx/system_files/. /

# Swap Fedora's restricted FFmpeg and Mesa builds for RPM Fusion's full ones.
# Do this before applications.sh so its packages resolve against them.
if rpm -q ffmpeg-free >/dev/null 2>&1; then
    dnf5 swap -y --allowerasing ffmpeg-free ffmpeg
else
    dnf5 install -y --allowerasing ffmpeg
fi

dnf5 install -y mesa-va-drivers-freeworld
if rpm -q mesa-vulkan-drivers >/dev/null 2>&1; then
    dnf5 swap -y --allowerasing mesa-vulkan-drivers mesa-vulkan-drivers-freeworld
else
    dnf5 install -y mesa-vulkan-drivers-freeworld
fi

dnf5 install -y --setopt=install_weak_deps=False tmux

# Desktop applications: Steam, 32-bit NVIDIA libraries, 1Password, Sunshine,
# virtualization tools and shell utilities, with their security checks.
# (Zoom is a Flatpak installed on the PC; see docs/zoom-flatpak.md.)
bash /ctx/applications.sh

# Firewall default: refuse incoming connections except Sunshine and Steam
# streaming (docs/network-defaults.md). Root Podman's API socket is no longer
# enabled here; system_files/usr/lib/systemd/system-preset/40-atomic-hat.preset
# keeps it off by default.
bash /ctx/network-defaults.sh

# Functional codec checks; package and toolchain checks run in validate-final.sh.
# Capture the full listing first so grep -q cannot SIGPIPE ffmpeg.
ffmpeg -hide_banner -encoders > /tmp/atomic-hat-encoders.txt
grep -q 'libx264' /tmp/atomic-hat-encoders.txt
grep -q 'h264_nvenc' /tmp/atomic-hat-encoders.txt
rm -f /tmp/atomic-hat-encoders.txt
echo 'PASS: required FFmpeg encoders are available'

# Avoid leaving DNF transient files and logs in the runtime image.
dnf5 clean all
rm -rf -- /run/dnf /run/akmods /run/gluster /run/selinux-policy
rm -f -- /var/log/dnf5.log
