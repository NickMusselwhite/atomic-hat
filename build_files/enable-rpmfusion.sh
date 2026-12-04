#!/bin/bash
# Enable the RPM Fusion Free and Nonfree repositories, but only after proving
# that the two repository-release packages were signed by RPM Fusion's keys.
#
# Why this script exists
# ----------------------
# RPM Fusion is enabled by installing two small "release" packages that
# contain the .repo files and the public keys DNF later uses to check every
# RPM Fusion package (the NVIDIA driver, Mesa Freeworld, FFmpeg, ...). These
# two packages are therefore the root of trust for everything from RPM Fusion.
#
# They are fetched by URL. DNF treats a URL or file argument as a "local"
# package, and Fedora's default is localpkg_gpgcheck=0, so a plain
# `dnf5 install https://.../rpmfusion-free-release-45.noarch.rpm` installs it
# WITHOUT checking any signature. The only protection would be HTTPS to the
# mirror network. This script adds a check that does not depend on the mirror.
#
# What it does, in order
# ----------------------
# 1. The two public keys are committed in build_files/keys/. Their full
#    fingerprints must equal the values pinned below. Changing a key therefore
#    needs a visible change to this file, not only to a key file.
# 2. Each release package is downloaded to a temporary directory.
# 3. Each package must carry a valid signature made by its own repository's
#    pinned key. The check uses a temporary RPM database that holds only that
#    one key, so no other trusted key (e.g. Fedora's) can satisfy it.
# 4. The package name and version must be the expected release package.
# 5. Only then are the keys imported and the verified files installed, with
#    DNF's own local-package signature check switched on as a second check.
#
# Where the pinned fingerprints come from
# ---------------------------------------
# The committed key files are byte-identical in three places, checked when the
# pin was added:
#   - RPM Fusion's release-package sources (branch f45):
#       https://github.com/rpmfusion/rpmfusion-free-release
#       https://github.com/rpmfusion/rpmfusion-nonfree-release
#   - Fedora's distribution-gpg-keys project (keys/rpmfusion/):
#       https://github.com/rpm-software-management/distribution-gpg-keys
#   - RPM Fusion's published key list: https://rpmfusion.org/keys
# To review by hand:  gpg --show-keys build_files/keys/*
#
# These "2020" keys have signed RPM Fusion for Fedora since Fedora 33. If RPM
# Fusion rotates keys, this script fails closed; update the key files and the
# pins together, after checking the new fingerprints against the sources above.

set -euo pipefail

# Full 40-hex-digit OpenPGP fingerprints (never short key IDs, which can be
# forged). Upper case, as printed by `gpg --show-keys`.
declare -A pinned_fingerprint=(
    [free]=E9A491A3DE247814E7E067EAE06F8ECDD651FF2E
    [nonfree]=79BDB88F9BBF73910FD4095B6A2AF96194843C65
)

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
key_dir="${script_dir}/keys"

# The system must be the Fedora release named in fedora-version.sh. The key
# pins and the rpm 6 behaviour relied on below were checked for that release
# (see "Upgrading Fedora" in README.md before changing it).
# shellcheck source=build_files/fedora-version.sh
source "${script_dir}/fedora-version.sh"
fedora_version="$(rpm -E %fedora)"
if [[ "${fedora_version}" != "${FEDORA_VERSION}" ]]; then
    echo "enable-rpmfusion.sh expects Fedora ${FEDORA_VERSION} (fedora-version.sh), not ${fedora_version}." >&2
    exit 1
fi

work_dir="$(mktemp -d)"
trap 'rm -rf -- "${work_dir}"' EXIT

verified_packages=()
for repo in free nonfree; do
    expected="${pinned_fingerprint[${repo}]}"
    expected_lower="${expected,,}"
    key_file="${key_dir}/RPM-GPG-KEY-rpmfusion-${repo}-fedora-2020"
    keyring="${work_dir}/keyring-${repo}"
    package_name="rpmfusion-${repo}-release"
    package="${work_dir}/${package_name}-${fedora_version}.noarch.rpm"

    # Step 1: load the committed key into an empty, throwaway RPM database and
    # read back its fingerprint. On Fedora 45 (rpm 6) the gpg-pubkey VERSION
    # is the full fingerprint in lower case. Exactly one key must be present.
    test -s "${key_file}"
    mkdir -p "${keyring}"
    rpmkeys --dbpath "${keyring}" --import "${key_file}"
    imported="$(rpm --dbpath "${keyring}" -q gpg-pubkey --qf '%{VERSION}\n')"
    if [[ "${imported}" != "${expected_lower}" ]]; then
        echo "RPM Fusion ${repo} key fingerprint mismatch." >&2
        echo "  expected: ${expected_lower}" >&2
        echo "  found:    ${imported//$'\n'/ }" >&2
        exit 1
    fi
    echo "Pinned RPM Fusion ${repo} key: ${expected}"

    # Step 2: download over HTTPS only (--proto refuses a redirect to http).
    curl --fail --location --proto '=https' --retry 3 --output "${package}" \
        "https://mirrors.rpmfusion.org/${repo}/fedora/${package_name}-${fedora_version}.noarch.rpm"

    # Step 3: verify the signature against the one-key database. Fedora 45's
    # rpm exits non-zero for a bad, unknown-key or missing signature, but older
    # rpm releases accept an unsigned package on digests alone. Do not rely on
    # the exit code only: also require an explicit "OK" signature line naming
    # the pinned fingerprint.
    if ! rpmkeys --dbpath "${keyring}" --checksig --verbose "${package}" \
            | tee "${work_dir}/checksig-${repo}.txt" ||
       grep -Eq 'NOT OK|NOKEY|NOTTRUSTED' "${work_dir}/checksig-${repo}.txt" ||
       ! grep -Eiq "signature, key fingerprint: ${expected_lower}: OK" \
            "${work_dir}/checksig-${repo}.txt"; then
        echo "${package_name} is not signed by the pinned RPM Fusion ${repo} key." >&2
        exit 1
    fi

    # Step 4: make sure the mirror served the package we asked for.
    # (--nosignature only silences a duplicate NOKEY warning from the system
    # keyring; the signature was already enforced in step 3.)
    identity="$(rpm -qp --nosignature --qf '%{NAME} %{VERSION} %{ARCH}' "${package}")"
    if [[ "${identity}" != "${package_name} ${fedora_version} noarch" ]]; then
        echo "Unexpected package from mirror: ${identity}" >&2
        exit 1
    fi

    verified_packages+=("${package}")
done

# Step 5: trust the pinned keys system-wide (the release packages install the
# same keys for their .repo files), then install the verified local files.
# localpkg_gpgcheck=1 makes DNF re-check them against the system keyring.
for repo in free nonfree; do
    rpmkeys --import "${key_dir}/RPM-GPG-KEY-rpmfusion-${repo}-fedora-2020"
done
dnf5 install -y --setopt=localpkg_gpgcheck=1 "${verified_packages[@]}"

rpm -q rpmfusion-free-release rpmfusion-nonfree-release
