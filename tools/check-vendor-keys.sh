#!/usr/bin/env bash
# Compare the pinned 1Password and LizardByte (Sunshine) repository keys with
# what the vendors publish right now, from several places.
#
# The image build never downloads these keys: it trusts only the committed
# files in system_files/etc/pki/rpm-gpg/, checked against the fingerprints
# pinned in build_files/applications.sh. This script is the other half of
# that arrangement. It is how a pin is checked before it is committed, and how
# a vendor key rotation is noticed. It runs in CI (.github/workflows/
# vendor-keys.yml) whenever a key or pin changes, and by hand at any time:
#
#   bash tools/check-vendor-keys.sh
#
# It needs curl and gpg and changes nothing outside a temporary directory.
# Exit status is non-zero if any source disagrees with a pin.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "${work}"' EXIT
export GNUPGHOME="${work}/gnupg"
install -d -m 0700 "${GNUPGHOME}"

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
pass() { echo "PASS: $*"; }

# Read a pin from applications.sh, so this script cannot drift from the build.
pin() {
    sed -n "s/^$1=\([0-9A-F]\{40\}\)$/\1/p" "${repo_root}/build_files/applications.sh"
}

# Print the fingerprint of every primary key in an OpenPGP file.
fingerprints() {
    gpg --show-keys --with-colons "$1" 2>/dev/null |
        awk -F: '$1 == "pub" {want = 1} $1 == "fpr" && want {print $10; want = 0}'
}

fetch() {
    curl --fail --silent --show-error --location --proto '=https' --retry 3 \
        --output "$2" "$1"
}

# A downloaded key must contain exactly one primary key: the pinned one.
check_key_source() {
    local name="$1" expected="$2" url="$3" file found
    file="${work}/$(echo "${url}" | sha256sum | cut -c1-12)"
    if ! fetch "${url}" "${file}"; then
        fail "${name}: could not download ${url}"
        return
    fi
    found="$(fingerprints "${file}")"
    if [[ "${found}" == "${expected}" ]]; then
        pass "${name}: ${url} has ${expected}"
    else
        fail "${name}: ${url} has '${found//$'\n'/ }', pinned ${expected}"
    fi
}

# Verify a repository's live repomd.xml signature with ONLY the committed key.
# This proves the committed key is the one the vendor signs with today.
check_repo_metadata() {
    local name="$1" key_file="$2" base="$3" home
    home="${work}/repomd-$(echo "${base}" | sha256sum | cut -c1-12)"
    install -d -m 0700 "${home}"
    if ! fetch "${base}/repodata/repomd.xml" "${home}/repomd.xml" ||
       ! fetch "${base}/repodata/repomd.xml.asc" "${home}/repomd.xml.asc"; then
        fail "${name}: could not download repository metadata from ${base}"
        return
    fi
    gpg --homedir "${home}" --quiet --import "${key_file}" 2>/dev/null
    if gpg --homedir "${home}" --status-fd 1 --verify \
            "${home}/repomd.xml.asc" "${home}/repomd.xml" 2>/dev/null |
            grep -q '^\[GNUPG:\] VALIDSIG '; then
        pass "${name}: live repomd.xml is signed by the committed key"
    else
        fail "${name}: live repomd.xml is NOT signed by the committed key"
    fi
}

# A web page must state the pinned fingerprint (in any spacing or case).
check_page_mentions() {
    local name="$1" expected="$2" url="$3" file="${work}/page"
    if ! fetch "${url}" "${file}"; then
        fail "${name}: could not download ${url}"
        return
    fi
    if tr -d ' \n' < "${file}" | grep -qi -- "${expected}"; then
        pass "${name}: ${url} states ${expected}"
    else
        fail "${name}: ${url} does not state ${expected}"
    fi
}

check_committed_key() {
    local name="$1" expected="$2" file="$3" found
    found="$(fingerprints "${file}")"
    if [[ "${found}" == "${expected}" ]]; then
        pass "${name}: committed ${file#"${repo_root}"/} has ${expected}"
    else
        fail "${name}: committed key has '${found//$'\n'/ }', pinned ${expected}"
    fi
}

keys="${repo_root}/system_files/etc/pki/rpm-gpg"

# --- 1Password ---------------------------------------------------------------
op="$(pin onepassword_fingerprint)"
echo "== 1Password (pinned ${op})"
check_committed_key 1Password "${op}" "${keys}/1password.asc"
# 1Password's install guide states the fingerprint in its own words.
check_page_mentions 1Password "${op}" https://support.1password.com/install-linux/
# The key file that guide tells users to import.
check_key_source 1Password "${op}" https://downloads.1password.com/linux/keys/1password.asc
# A public keyserver, operated independently of 1Password.
check_key_source 1Password "${op}" \
    "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x${op}"
check_repo_metadata 1Password "${keys}/1password.asc" \
    https://downloads.1password.com/linux/rpm/stable/x86_64

# --- LizardByte (Sunshine), Cloudsmith "beta" repository ---------------------
lb="$(pin lizardbyte_beta_fingerprint)"
echo "== LizardByte beta (pinned ${lb})"
check_committed_key LizardByte "${lb}" "${keys}/lizardbyte-beta.asc"
# Cloudsmith generates and holds this key; Sunshine's install docs send users
# to Cloudsmith's setup script. The repository's generic key URL, and the URL
# that names the key's short ID, must both serve the pinned key.
check_key_source LizardByte "${lb}" https://dl.cloudsmith.io/public/lizardbyte/beta/gpg.key
check_key_source LizardByte "${lb}" \
    "https://dl.cloudsmith.io/public/lizardbyte/beta/gpg.${lb: -8}.key"
# The .repo file Cloudsmith generates for Fedora 45 (what its setup script
# installs) must point only at keys with the pinned fingerprint.
if fetch "https://dl.cloudsmith.io/public/lizardbyte/beta/config.rpm.txt?distro=fedora&codename=45" \
        "${work}/config.rpm.txt"; then
    mapfile -t key_urls < <(tr -d '\r' < "${work}/config.rpm.txt" |
        sed -n 's/^[[:space:]]*gpgkey[[:space:]]*=[[:space:]]*//p' | tr ' ,' '\n\n' |
        grep -E '^https://' | sort -u)
    if (( ${#key_urls[@]} == 0 )); then
        fail "LizardByte: Cloudsmith's generated .repo file names no https key URL"
        sed -n '1,40p' "${work}/config.rpm.txt" >&2
    fi
    for url in "${key_urls[@]}"; do
        check_key_source LizardByte "${lb}" "${url}"
    done
else
    fail "LizardByte: could not download Cloudsmith's .repo configuration"
fi
check_repo_metadata LizardByte "${keys}/lizardbyte-beta.asc" \
    https://dl.cloudsmith.io/public/lizardbyte/beta/rpm/fedora/45/x86_64

if (( failures > 0 )); then
    echo "${failures} check(s) failed." >&2
    exit 1
fi
echo "All vendor key checks passed."
