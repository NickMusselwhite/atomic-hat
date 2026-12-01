#!/usr/bin/env bash
set -euo pipefail

# Install the desktop software into the clean runtime.
# NVIDIA modules were signed in nvidia-builder and installed from a temporary
# read-only mount; do not install akmods or compilation dependencies here.

# applications.sh depends on the signed third-party repository definitions,
# 1Password group reservations, and other system customizations.
cp -avf /ctx/system_files/. /

# Match the codecs and Mesa replacements performed by the existing build.
# Keep these operations before applications.sh, just as in build.sh.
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

# tmux is presently installed by build.sh alongside the NVIDIA drivers.
# It is a runtime utility, not part of compiling NVIDIA.
dnf5 install -y --setopt=install_weak_deps=False tmux

# Reuse the exact application installer from the known-good image. This
# includes Steam, 32-bit NVIDIA libraries, Zoom, 1Password, Sunshine,
# virtualization tools, shell utilities, and their existing security checks.
bash /ctx/applications.sh
systemctl enable podman.socket

# Functional codec checks; package and toolchain checks run in validate-final.sh.
# Capture the full listing first so grep -q cannot SIGPIPE ffmpeg.
ffmpeg -hide_banner -encoders > /tmp/atomic-hat-encoders.txt
grep -q 'libx264' /tmp/atomic-hat-encoders.txt
grep -q 'h264_nvenc' /tmp/atomic-hat-encoders.txt
rm -f /tmp/atomic-hat-encoders.txt
echo 'PASS: required FFmpeg encoders are available'

# Avoid leaving DNF transient files and logs in the experimental runtime.
dnf5 clean all
rm -rf -- /run/dnf /run/akmods /run/gluster /run/selinux-policy
rm -f -- /var/log/dnf5.log
