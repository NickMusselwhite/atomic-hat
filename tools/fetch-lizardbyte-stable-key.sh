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

echo "== Sunshine packages in fedora/${FEDORA_VERSION}/x86_64"
primary="$(grep -o 'href="[^"]*primary.xml[^"]*"' "${work}/repomd.xml" | head -1 | sed 's/href="//;s/"$//')"
fetch "${r}/${primary}" "${work}/primary"
case "${primary}" in *.gz) zcat "${work}/primary";; *.zst) zstd -dc "${work}/primary";; *.xz) xzcat "${work}/primary";; *) cat "${work}/primary";; esac |
    grep -o '<location href="[^"]*"' | grep -i sunshine || echo "NO SUNSHINE PACKAGES"
