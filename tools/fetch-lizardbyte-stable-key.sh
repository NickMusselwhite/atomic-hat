#!/usr/bin/env bash
# TEMPORARY (removed before merge). Prints LizardByte's Cloudsmith "stable"
# repository key and what Cloudsmith serves for Fedora, so the key can be
# committed and pinned. The build environment for this PR cannot reach
# Cloudsmith, so CI fetches it instead.
set -euo pipefail
work="$(mktemp -d)"; trap 'rm -rf -- "${work}"' EXIT
export GNUPGHOME="${work}/gnupg"; install -d -m 0700 "${GNUPGHOME}"
fetch() { curl --fail --silent --show-error --location --proto '=https' --retry 3 --output "$2" "$1"; }
base=https://dl.cloudsmith.io/public/lizardbyte/stable
source build_files/fedora-version.sh

fetch "${base}/gpg.key" "${work}/gpg.key"
echo "== ${base}/gpg.key"
gpg --show-keys --with-fingerprint --with-colons "${work}/gpg.key" | grep -E '^(pub|fpr|uid)'
gpg --show-keys --with-fingerprint "${work}/gpg.key"
echo "== armored key (sha256 $(sha256sum < "${work}/gpg.key" | cut -c1-64))"
cat "${work}/gpg.key"

echo "== generated .repo for fedora ${FEDORA_VERSION}"
fetch "${base}/config.rpm.txt?distro=fedora&codename=${FEDORA_VERSION}" "${work}/repo.txt"
cat "${work}/repo.txt"

echo "== repomd.xml signature with gpg.key only"
r="${base}/rpm/fedora/${FEDORA_VERSION}/x86_64"
fetch "${r}/repodata/repomd.xml" "${work}/repomd.xml"
fetch "${r}/repodata/repomd.xml.asc" "${work}/repomd.xml.asc"
gpg --quiet --import "${work}/gpg.key"
gpg --status-fd 1 --verify "${work}/repomd.xml.asc" "${work}/repomd.xml" 2>/dev/null | grep -E 'VALIDSIG|BADSIG|ERRSIG' || true

list_packages() {
    local channel="$1" r m p primary
    r="https://dl.cloudsmith.io/public/lizardbyte/${channel}/rpm/fedora/${FEDORA_VERSION}/x86_64"
    m="${work}/repomd-${channel}.xml"; p="${work}/primary-${channel}"
    fetch "${r}/repodata/repomd.xml" "${m}"
    primary="$(grep -o 'href="[^"]*primary.xml[^"]*"' "${m}" | head -1 | sed 's/href="//;s/"$//')"
    fetch "${r}/${primary}" "${p}"
    echo "== ${channel}: Sunshine in fedora/${FEDORA_VERSION}/x86_64 (version-release, build time, file)"
    case "${primary}" in *.gz) zcat "${p}";; *.zst) zstd -dc "${p}";; *.xz) xzcat "${p}";; *) cat "${p}";; esac |
        python3 -c '
import sys, re, datetime
x = sys.stdin.read()
for pkg in re.findall(r"<package .*?</package>", x, re.S):
    name = re.search(r"<name>(.*?)</name>", pkg).group(1)
    if name.lower() != "sunshine": continue
    v = re.search(r"<version [^>]*ver=\"([^\"]*)\" rel=\"([^\"]*)\"", pkg)
    t = re.search(r"<time file=\"(\d+)\" build=\"(\d+)\"", pkg)
    loc = re.search(r"<location href=\"([^\"]*)\"", pkg).group(1)
    print(v.group(1) + "-" + v.group(2), datetime.datetime.utcfromtimestamp(int(t.group(2))).date(), loc)
' | sort -k2
}
list_packages stable
list_packages beta
