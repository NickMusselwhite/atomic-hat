#!/usr/bin/env bash
# Early warning: check Flathub's Zoom package recipe (the manifest on GitHub)
# for changes that the Zoom guard on the PC would refuse, or that need a look.
# Explained in docs/zoom-flatpak.md.
#
# Usage: bash ci/check-zoom-flathub.sh   (run daily by .github/workflows/zoom-flathub.yml)
# Requires curl and jq.
#
# Fails if:
#   1. any download in the manifest ("extra-data" source, anywhere in it) is
#      not an official Zoom URL, using the same test as the guard on the PC;
#   2. the URL Flathub's update bot follows for new Zoom versions changes; or
#   3. Zoom's sandbox permissions ("finish-args") differ from the list below.
#
# This is a warning, not the protection itself: the manifest is the recipe,
# not the published package. The guard on the PC checks the signed package
# Flathub actually publishes, before every install or update.

set -euo pipefail

repo_root="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# For urls_are_official, the same check the PC runs.
# shellcheck source=system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh
source "${repo_root}/system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh"

manifest_url=https://raw.githubusercontent.com/flathub/us.zoom.Zoom/master/us.zoom.Zoom.json
expected_checker_url=https://zoom.us/client/latest/zoom_x86_64.tar.xz

# Zoom's sandbox permissions as of December 2026, in manifest order. If
# Flathub changes them, read the change (github.com/flathub/us.zoom.Zoom),
# then update this list in a reviewed commit.
expected_finish_args='[
  "--share=ipc",
  "--socket=x11",
  "--socket=wayland",
  "--socket=pulseaudio",
  "--share=network",
  "--device=all",
  "--filesystem=xdg-documents/Zoom:create",
  "--persist=.zoom",
  "--env=QT_QPA_PLATFORM=",
  "--own-name=org.kde.*",
  "--talk-name=org.freedesktop.ScreenSaver"
]'

work="$(mktemp -d)"
trap 'rm -rf -- "${work}"' EXIT
curl --fail --silent --show-error --location --proto '=https' --retry 3 \
    --output "${work}/manifest.json" "${manifest_url}"

failed=0

# 1. Every extra-data download, wherever it is in the manifest.
mapfile -t urls < <(jq -r '.. | objects | select(.type? == "extra-data") | .url' "${work}/manifest.json")
echo "Zoom downloads named in the manifest:"
log_urls "${urls[@]}" 2>&1
if ! urls_are_official "${urls[@]}"; then
    echo "::error title=Zoom on Flathub::A download is not an official Zoom URL (${OFFICIAL_URL_RE}). The PC will hold Zoom back if this is published."
    failed=1
fi

# 2. Where Flathub's bot looks for new versions.
mapfile -t checkers < <(jq -r '.. | objects | select(.type? == "extra-data") | ."x-checker-data".url // "none"' "${work}/manifest.json")
for checker in "${checkers[@]}"; do
    if [[ "${checker}" != "${expected_checker_url}" ]]; then
        echo "::error title=Zoom on Flathub::The update checker now follows $(printf '%q' "${checker}"), not ${expected_checker_url}"
        failed=1
    fi
done

# 3. Sandbox permissions, compared as normalized JSON.
if ! diff <(jq '."finish-args"' "${work}/manifest.json") <(jq . <<< "${expected_finish_args}"); then
    echo "::error title=Zoom on Flathub::Zoom's sandbox permissions changed (diff above: < Flathub now, > expected)"
    failed=1
fi

if (( failed )); then
    echo "See docs/zoom-flatpak.md, \"When the Flathub check fails\"."
    exit 1
fi
echo 'PASS: Flathub Zoom manifest downloads from cdn.zoom.us with the expected permissions'
