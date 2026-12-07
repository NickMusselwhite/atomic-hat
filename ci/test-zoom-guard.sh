#!/usr/bin/env bash
# Test the Zoom guard's URL checks (docs/zoom-flatpak.md) without Flatpak:
# feed its functions sample metadata in the exact formats Flatpak prints, and
# check which download URLs are accepted.
#
# Usage: bash ci/test-zoom-guard.sh     (run by .github/workflows/lint.yml)
#
# The sample formats were taken from flatpak 1.14's `remote-info --show-metadata`
# and `ostree show --print-metadata-key=xa.extra-data-sources` on a test package
# built with `flatpak build-finish --extra-data=...`.

set -euo pipefail

repo_root="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# shellcheck source=system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh
source "${repo_root}/system_files/usr/libexec/atomic-hat/zoom-flatpak-guard.sh"

failures=0
official=https://cdn.zoom.us/prod/7.2.5.6661/zoom_x86_64.tar.xz

# expect accept|refuse DESCRIPTION URL...
expect() {
    local want="$1" what="$2" got
    shift 2
    if urls_are_official "$@"; then got=accept; else got=refuse; fi
    if [[ "${got}" == "${want}" ]]; then
        echo "PASS: ${want}s ${what}"
    else
        echo "FAIL: expected to ${want} ${what}, but it would ${got}: $*" >&2
        failures=$((failures + 1))
    fi
}

expect accept 'the current official URL'  "${official}"
expect refuse 'no URL at all'
expect refuse 'plain HTTP'                 http://cdn.zoom.us/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'another host'               https://example.com/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'zoom.us without cdn.'       https://zoom.us/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'a look-alike host'          https://cdn.zoom.us.example.com/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'a user name before the host' https://cdn.zoom.us@example.com/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'a port'                     https://cdn.zoom.us:8443/prod/7.2.5.6661/zoom_x86_64.tar.xz
expect refuse 'another file'               https://cdn.zoom.us/prod/7.2.5.6661/other.tar.xz
expect refuse 'a path escape'              https://cdn.zoom.us/prod/../../evil/zoom_x86_64.tar.xz
expect refuse 'a query string'             "${official}?x=1"
expect refuse 'a trailing newline'         "${official}"$'\n'
expect refuse 'one good and one bad URL'   "${official}" https://example.com/zoom_x86_64.tar.xz

# Metadata as `flatpak remote-info --show-metadata` prints it.
metadata="$(cat <<EOF
[Application]
name=us.zoom.Zoom

[Context]
shared=network;ipc;

[Extra Data]
name=zoom.tar.xz
checksum=257ba8c65a92b12fd82a90a73da7859e48c3365ef71f74abb84361f087525f30
size=304603312
installed-size=0
uri=${official}
EOF
)"
mapfile -t urls < <(metadata_extra_data_urls <<< "${metadata}")
expect accept 'URLs read from metadata' "${urls[@]}"

# A second download (uri1=) elsewhere must be found and refused.
mapfile -t urls < <(metadata_extra_data_urls <<< "${metadata}"$'\nname1=x\nuri1=https://example.com/x')
expect refuse 'a second download in metadata' "${urls[@]}"

# A uri= line in another group is not a download and must be ignored.
mapfile -t urls < <(metadata_extra_data_urls <<< $'[Application]\nuri=https://example.com/x\n')
expect refuse 'metadata with no [Extra Data] group' "${urls[@]}"

# The commit's xa.extra-data-sources, as `ostree show` prints it.
sources="[(b'zoom.tar.xz', uint64 304603312, uint64 0, [byte 0x25, 0x7b], '${official}')]"
mapfile -t urls < <(commit_extra_data_urls <<< "${sources}")
expect accept 'URLs read from the commit' "${urls[@]}"

sources="[(b'zoom.tar.xz', uint64 1, uint64 0, [byte 0x25], '${official}'), (b'x', uint64 1, uint64 0, [byte 0x25], 'https://example.com/x')]"
mapfile -t urls < <(commit_extra_data_urls <<< "${sources}")
expect refuse 'a second download in the commit' "${urls[@]}"

# GVariant prints a string containing ' in double quotes; that must not be skipped.
sources="[(b'zoom.tar.xz', uint64 1, uint64 0, [byte 0x25], '${official}'), (b'x', uint64 1, uint64 0, [byte 0x25], \"https://example.com/it's\")]"
mapfile -t urls < <(commit_extra_data_urls <<< "${sources}")
expect refuse 'a double-quoted URL in the commit' "${urls[@]}"

mapfile -t urls < <(commit_extra_data_urls <<< '')
expect refuse 'an empty commit value' "${urls[@]}"

if (( failures > 0 )); then
    echo "::error title=Zoom guard::${failures} check(s) failed"
    exit 1
fi
echo 'PASS: all Zoom guard URL checks'
