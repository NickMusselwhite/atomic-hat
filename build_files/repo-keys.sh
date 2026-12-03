# shellcheck shell=bash
# Helpers for third-party RPM repositories whose signing key is committed to
# this repo (1Password, LizardByte/Sunshine). Sourced by applications.sh; the
# pinned fingerprints live there, next to each install, so a reviewer sees the
# key, the repository and the package together.
#
# Why pin a key that is already committed?
# ----------------------------------------
# The .asc files in system_files/etc/pki/rpm-gpg/ are what DNF trusts for these
# repositories. Committing them already avoids downloading a key at build time
# (which would trust whatever the server returns that day). Pinning the full
# fingerprint in a script adds one more property: replacing a key file is no
# longer enough to change what the image trusts. Someone also has to change a
# 40-hex-digit value in applications.sh, which is easy to spot in review and
# easy to compare against the vendor's published fingerprint.
#
# The same reasoning, and the same rpm 6 technique, is used for RPM Fusion in
# enable-rpmfusion.sh. See docs/third-party-repos.md for the full explanation.

# trust_pinned_repo_key KEY_FILE FINGERPRINT REPO_FILE
#
# Fail the build unless:
#   1. KEY_FILE holds exactly one OpenPGP key and its full fingerprint is
#      FINGERPRINT (checked in an empty, throwaway RPM database, so no other
#      key on the system can affect the result);
#   2. every repository in REPO_FILE checks package signatures (gpgcheck=1)
#      and repository metadata signatures (repo_gpgcheck=1), verifies TLS,
#      and names KEY_FILE as its only gpgkey.
# Then import KEY_FILE into the image's RPM database so DNF can use it.
#
# Check 2 matters because DNF imports whatever key a .repo file's gpgkey= line
# points at. A pinned key file is only useful if the .repo file cannot quietly
# point somewhere else (another file, or an https:// URL) or turn checks off.
trust_pinned_repo_key() {
    local key_file="$1" expected="$2" repo_file="$3"
    local expected_lower="${expected,,}"
    local keyring imported

    # Full fingerprints only: short (8-hex) and long (16-hex) key IDs can be
    # forged by generating keys until one collides.
    if [[ ! "${expected}" =~ ^[0-9A-F]{40}$ ]]; then
        echo "Pinned fingerprint must be 40 upper-case hex digits: ${expected}" >&2
        return 1
    fi
    test -s "${key_file}"
    test -s "${repo_file}"

    # 1. On Fedora 45 (rpm 6) an imported key appears as a gpg-pubkey package
    #    whose VERSION is the full fingerprint in lower case. Exactly one key
    #    must come out of the file.
    keyring="$(mktemp -d)"
    rpmkeys --dbpath "${keyring}" --import "${key_file}"
    imported="$(rpm --dbpath "${keyring}" -q gpg-pubkey --qf '%{VERSION}\n')"
    rm -rf -- "${keyring}"
    if [[ "${imported}" != "${expected_lower}" ]]; then
        echo "Key fingerprint mismatch for ${key_file}." >&2
        echo "  expected: ${expected_lower}" >&2
        echo "  found:    ${imported//$'\n'/ }" >&2
        return 1
    fi

    # 2. Read every key=value line of the .repo file (ignoring comments and
    #    [section] headers) and require the safe settings in every section.
    #    A setting that is missing counts as unsafe, because DNF's defaults
    #    for repo_gpgcheck are off.
    if ! awk -v key="file://${key_file}" '
        function finish_section() {
            if (section != "" && !(gpg[section] && repo_gpg[section] && keys[section])) {
                printf "%s: [%s] must set gpgcheck=1, repo_gpgcheck=1 and gpgkey\n",
                    FILENAME, section > "/dev/stderr"
                bad = 1
            }
        }
        /^[[:space:]]*(#|;|$)/ { next }
        /^[[:space:]]*\[/ {
            finish_section()
            section = $0; gsub(/[][[:space:]]/, "", section)
            next
        }
        {
            line = $0; gsub(/[[:space:]]/, "", line)
            split(line, kv, "=")
            name = kv[1]; value = substr(line, length(name) + 2)
            unsafe = 0
            if (name == "gpgcheck")      { if (value == "1") gpg[section] = 1; else unsafe = 1 }
            if (name == "repo_gpgcheck") { if (value == "1") repo_gpg[section] = 1; else unsafe = 1 }
            if (name == "sslverify" && value != "1") unsafe = 1
            if (name == "gpgkey") {
                # Exactly the pinned file, nothing else (no URL, no 2nd key).
                if (value == key) keys[section] = 1; else unsafe = 1
            }
            if (unsafe) {
                printf "%s: unsafe or unexpected setting: %s\n", FILENAME, $0 > "/dev/stderr"
                bad = 1
            }
        }
        END { finish_section(); exit bad }
    ' "${repo_file}"; then
        echo "${repo_file} does not enforce the pinned key ${expected}." >&2
        return 1
    fi

    rpmkeys --import "${key_file}"
    echo "Pinned repository key ${expected} (${key_file})"
}

# require_package_signed_by PACKAGE FINGERPRINT
#
# After DNF has installed PACKAGE (with gpgcheck=1, so its signature was
# already verified cryptographically), confirm that the key that verified it
# was the pinned vendor key, and not some other key in the image's RPM
# database such as Fedora's or RPM Fusion's. An unsigned package shows
# "(none)" here and fails.
#
# rpm prints either the full fingerprint or the 16-hex key ID depending on the
# signature format. Matching the key ID is safe at this point: the signature
# has already been verified against a real key in the RPM database, and that
# database holds only one key with this ID (the one checked above).
require_package_signed_by() {
    local package="$1" expected="$2"
    local key_id="${expected: -16}" signatures

    signatures="$(rpm -q --qf '%{RSAHEADER:pgpsig}\n%{SIGPGP:pgpsig}\n' "${package}")"
    echo "${package} signature: ${signatures//$'\n'/ | }"
    if ! grep -Fqi -- "${key_id}" <<< "${signatures}"; then
        echo "${package} is not signed by the pinned key ${expected}." >&2
        return 1
    fi
}
