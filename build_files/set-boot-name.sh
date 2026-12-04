#!/usr/bin/env bash
# Give this image's boot menu entry a readable name, for example:
#
#   Atomic Hat 45 (2026-12-03, build 123) (ostree:0)
#
# Why this works: when bootc/ostree writes a boot entry, it uses PRETTY_NAME
# from the image's /usr/lib/os-release as the title and adds "(ostree:N)",
# where 0 is the newest deployment and 1 the previous one (rollback).
# Fedora's own PRETTY_NAME is "Fedora Linux 45.<Fedora compose date>.0
# (Kinoite)": the date of Fedora's base image, not of this build, so two
# Atomic Hat builds on the same base would look identical in the menu.
#
# Only PRETTY_NAME changes. ID=fedora, VERSION_ID and every other key stay
# Fedora's, because dnf, flatpak, toolbox and others read those. Fedora's
# base compose stays visible in VERSION and OSTREE_VERSION.
#
# Usage: set-boot-name.sh <YYYY-MM-DD> <build number, or "local">
set -euo pipefail

build_date="${1:?build date (YYYY-MM-DD) required}"
build_id="${2:?build number required}"

# Strict formats: these values end up in a file that is parsed at boot, so
# refuse anything else rather than escape it.
if [[ ! "${build_date}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "Bad build date: ${build_date}" >&2
    exit 1
fi
if [[ ! "${build_id}" =~ ^([0-9]{1,9}|local)$ ]]; then
    echo "Bad build number: ${build_id}" >&2
    exit 1
fi

os_release=/usr/lib/os-release
# /etc/os-release must stay a link to this file, so both always agree.
test "$(readlink -f /etc/os-release)" = "${os_release}"

# Read Fedora's values without sourcing the file (sourcing runs it as code).
get() { sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "${os_release}"; }
fedora_id="$(get ID)"
fedora_version_id="$(get VERSION_ID)"
test "${fedora_id}" = fedora
[[ "${fedora_version_id}" =~ ^[0-9]+$ ]]

if [[ "${build_id}" = local ]]; then
    pretty_name="Atomic Hat ${fedora_version_id} (${build_date}, local build)"
else
    pretty_name="Atomic Hat ${fedora_version_id} (${build_date}, build ${build_id})"
fi

# Replace exactly one PRETTY_NAME line.
test "$(grep -c '^PRETTY_NAME=' "${os_release}")" = 1
sed -i "s/^PRETTY_NAME=.*/PRETTY_NAME=\"${pretty_name}\"/" "${os_release}"

# Check the result: new title present, Fedora identity untouched.
test "$(get PRETTY_NAME)" = "${pretty_name}"
test "$(get ID)" = fedora
test "$(get VERSION_ID)" = "${fedora_version_id}"
echo "Boot menu name: ${pretty_name}"
