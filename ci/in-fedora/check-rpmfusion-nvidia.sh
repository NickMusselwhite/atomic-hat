#!/usr/bin/env bash
# Runs inside a disposable Fedora container (see ci/run-in-fedora.sh), with
# the repository mounted read-only at /src.
#
# Checks that RPM Fusion can supply the NVIDIA driver before the expensive
# module compilation starts:
#   1. both NVIDIA packages exist;
#   2. they offer at least one identical version-release (a mirror that is
#      half-way through an update would otherwise break the build);
#   3. DNF can resolve the same package set the image build installs.

set -euo pipefail

# Stock Fedora does not enable RPM Fusion. This is the same script the image
# build uses: it verifies the release packages against the pinned key
# fingerprints, then installs them.
bash /src/build_files/enable-rpmfusion.sh

# --- 1. Package presence -----------------------------------------------------
# A successful repoquery alone does not prove a package exists: it can exit
# successfully with zero matching packages, so compare its output.
for pkg in akmod-nvidia xorg-x11-drv-nvidia; do
    echo "Checking RPM Fusion package: ${pkg}"
    available="$(dnf5 repoquery --available --queryformat '%{name}' "${pkg}")"

    if ! grep -Fxq "${pkg}" <<< "${available}"; then
        echo "::error title=RPM Fusion package unavailable::Missing ${pkg}"
        exit 1
    fi

    echo "AVAILABLE: ${pkg}"
done

# --- 2. Matching versions ----------------------------------------------------
# Compare the full RPM version-release, not just the driver number.
akmod_versions="$(dnf5 repoquery --available \
    --queryformat '%{version}-%{release}' akmod-nvidia | sort -u)"
driver_versions="$(dnf5 repoquery --available \
    --queryformat '%{version}-%{release}' xorg-x11-drv-nvidia | sort -u)"

# comm -12 prints only the lines present in both sorted lists.
matching_versions="$(comm -12 \
    <(printf '%s\n' "${akmod_versions}") \
    <(printf '%s\n' "${driver_versions}"))"

if [[ -z "${matching_versions}" ]]; then
    echo "::error title=NVIDIA version mismatch::akmod-nvidia and xorg-x11-drv-nvidia have no matching version-release"
    echo "akmod-nvidia: ${akmod_versions}"
    echo "xorg-x11-drv-nvidia: ${driver_versions}"
    exit 1
fi

echo "MATCHING NVIDIA VERSION(S): ${matching_versions}"

# --- 3. Dependency resolution ------------------------------------------------
# Ask DNF to resolve the same NVIDIA package set as the image build, without
# downloading or installing anything: --assumeno shows the transaction, then
# declines it.
#
# DNF returns status 1 for that expected refusal. Accept only a displayed
# transaction summary plus the explicit cancellation message; any real solver
# error must fail the preflight.
if transaction="$(LC_ALL=C dnf5 --assumeno \
    --setopt=install_weak_deps=False install \
    akmod-nvidia \
    xorg-x11-drv-nvidia \
    xorg-x11-drv-nvidia-cuda \
    xorg-x11-drv-nvidia-power 2>&1)"; then
    status=0
else
    status=$?
fi

echo "${transaction}"
if [[ ${status} -eq 1 ]] &&
    grep -Fq 'Transaction Summary:' <<< "${transaction}" &&
    grep -Eq '^Operation aborted( by the user)?\.$' <<< "${transaction}"; then
    echo "PASS: DNF resolved the NVIDIA dependencies (installation declined)"
else
    echo "::error title=NVIDIA dependency resolution::Unexpected DNF result (exit ${status})"
    exit 1
fi
