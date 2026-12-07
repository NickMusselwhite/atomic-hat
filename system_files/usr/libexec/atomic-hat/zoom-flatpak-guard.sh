#!/usr/bin/env bash
# Install and update the Zoom Flatpak (us.zoom.Zoom from Flathub), but only
# when the Zoom program it downloads comes from Zoom's own server.
# Explained in docs/zoom-flatpak.md.
#
# Why this is needed
# ------------------
# Flathub's Zoom package is maintained by volunteers, not by Zoom. It does not
# contain Zoom itself: at install time Flatpak downloads Zoom's own tarball
# ("extra data") from the URL the package names, checks its sha256 and unpacks
# it. Flathub signs the package, so nobody can change that URL in transit, but
# a package maintainer could change it in a new release. This script refuses
# any release whose download URL is not on cdn.zoom.us.
#
# How it works (run as root by atomic-hat-zoom-guard.service, daily)
# -------------------------------------------------------------------
# 1. Zoom is always "masked" in the system Flatpak installation. A masked app
#    is skipped by `flatpak update` and by KDE Discover, so the only thing
#    that updates Zoom is this script.
# 2. Look up the newest Flathub commit (release) of Zoom, and read that exact
#    commit's metadata. Flathub signs it, and Flatpak checks the signature.
# 3. Every download URL in it must match OFFICIAL_URL_RE below. If one does
#    not, Zoom stays on the version it has, the status file says "held", and
#    a desktop notification tells you (atomic-hat-zoom-guard-notify.sh).
# 4. Otherwise install (first run) or update to that same commit: unmask,
#    update, mask again.
# 5. Check the installed commit once more, this time the URL list Flatpak
#    really downloaded from. If it is not Zoom's, uninstall Zoom and refuse
#    that commit from then on.
#
# Where this can be bypassed (also in docs/zoom-flatpak.md)
# ---------------------------------------------------------
# - Anyone with root (or sudo) can run `flatpak mask --remove us.zoom.Zoom`.
# - A per-user install (`flatpak install --user us.zoom.Zoom`) is a separate
#   copy that this script does not manage.
# - First install uses `flatpak install`, which has no option to pick a
#   commit. If Flathub published a new release in the few seconds between
#   step 2 and step 4, that release is installed, and step 5 checks it.
#
# Usage: zoom-flatpak-guard.sh            (what the service runs)
#        sudo systemctl start atomic-hat-zoom-guard.service   (run it now)
#
# The functions below are also used by ci/test-zoom-guard.sh and
# ci/check-zoom-flathub.sh, which `source` this file without running main.

set -euo pipefail

readonly APP=us.zoom.Zoom
readonly REF=app/us.zoom.Zoom/x86_64/stable
readonly REMOTE=flathub
readonly REMOTE_URL=https://dl.flathub.org/repo/
readonly SYSTEM_REPO=/var/lib/flatpak/repo

# The only download URL accepted, as a whole-string pattern: HTTPS, exactly the
# host cdn.zoom.us (no user name, no port, no look-alike such as
# cdn.zoom.us.example.com), Zoom's "/prod/<version>/" path and the x86_64 tarball.
readonly OFFICIAL_URL_RE='^https://cdn\.zoom\.us/prod/[0-9][0-9.]*/zoom_x86_64\.tar\.xz$'

# Read by atomic-hat-zoom-guard-notify.sh. Holds only fixed words and numbers,
# never text from Flathub: the URLs themselves go to the journal only.
readonly STATE_DIR=/var/lib/atomic-hat/zoom-guard
readonly STATUS_FILE=${STATE_DIR}/status
# Present once Zoom has been installed. If you uninstall Zoom later, it is not
# installed again.
readonly INSTALLED_MARKER=${STATE_DIR}/installed-once
# The commit step 5 refused, so it is not installed again the next day.
readonly REFUSED_COMMIT=${STATE_DIR}/refused-commit

# True if every URL given (one per argument) is an official Zoom URL, and at
# least one is given.
urls_are_official() {
    (( $# > 0 )) || return 1
    local url
    for url in "$@"; do
        [[ "${url}" =~ ${OFFICIAL_URL_RE} ]] || return 1
    done
}

# Print the download URLs from Flatpak metadata (a key file, read on stdin),
# one per line. They are the "uri" keys of the [Extra Data] group; a package
# with several downloads has uri, uri1, uri2, ...
metadata_extra_data_urls() {
    awk '
        /^\[/                      { in_group = ($0 == "[Extra Data]"); next }
        in_group && /^uri[0-9]*=/  { sub(/^uri[0-9]*=/, ""); print }
    '
}

# Print the download URLs Flatpak actually used for an installed commit (the
# commit's "xa.extra-data-sources" value, as printed by `ostree show`).
# Example of that output, one entry per download:
#   [(b'zoom.tar.xz', uint64 304603312, uint64 0, [byte 0x25, ...], 'https://...')]
# Each URL is the only single-quoted text containing "://". GVariant prints a
# string that itself contains a single quote in double quotes instead; refuse
# any double quote, so such a URL cannot slip past the extraction.
commit_extra_data_urls() {
    local sources
    sources="$(cat)"
    if [[ "${sources}" == *'"'* ]]; then
        echo 'unexpected-double-quote'
        return
    fi
    grep -o "'[^']*://[^']*'" <<< "${sources}" | tr -d "'" || true
}

# Write the status file atomically (write a copy, then rename it).
#   $1: ok | held | error
# last_ok is when the guard last finished without a problem, in seconds since
# 1970. The notifier uses it to stay quiet about short network outages.
write_status() {
    local state="$1" last_ok=0
    if [[ "${state}" == ok ]]; then
        last_ok="$(date +%s)"
    elif [[ -f "${STATUS_FILE}" ]]; then
        last_ok="$(sed -n 's/^last_ok=\([0-9]*\)$/\1/p' "${STATUS_FILE}")"
    fi
    printf 'state=%s\nchecked=%s\nlast_ok=%s\n' \
        "${state}" "$(date +%s)" "${last_ok:-0}" > "${STATUS_FILE}.new"
    chmod 0644 "${STATUS_FILE}.new"
    mv -f "${STATUS_FILE}.new" "${STATUS_FILE}"
}

# Log each URL safely quoted (%q), so odd characters cannot fake log lines.
log_urls() {
    local url
    for url in "$@"; do
        printf '  %q\n' "${url}" >&2
    done
}

hold() {
    echo "HELD: $1. Zoom stays on the version it has." >&2
    write_status held
    exit 1
}

fail() {
    echo "ERROR: $1" >&2
    write_status error
    exit 1
}

main() {
    install -d -m 0755 "${STATE_DIR}"

    # Step 1: keep Zoom masked. `flatpak mask` does nothing if it already is.
    flatpak mask --system "${APP}" > /dev/null

    # The Flathub remote must point at Flathub itself.
    local url
    url="$(flatpak remotes --system --columns=name,url | awk -v r="${REMOTE}" '$1 == r { print $2 }')"
    [[ "${url}" == "${REMOTE_URL}" ]] ||
        fail "The '${REMOTE}' Flatpak remote is missing or points at '${url}', not ${REMOTE_URL}"

    # Is Zoom installed, from where, and at which commit?
    local installed='' origin=''
    if flatpak info --system "${APP}" > /dev/null 2>&1; then
        installed="$(flatpak info --system --show-commit "${APP}")"
        origin="$(flatpak info --system --show-origin "${APP}")"
        [[ "${origin}" == "${REMOTE}" ]] ||
            hold "Zoom is installed from the remote '${origin}', not '${REMOTE}'"
    elif [[ -e "${INSTALLED_MARKER}" ]]; then
        echo 'Zoom was installed before and has since been removed; not installing it again.'
        write_status ok
        return
    fi

    # Step 2: the newest release on Flathub, and that exact commit's metadata.
    local latest
    latest="$(flatpak remote-info --system --show-commit "${REMOTE}" "${REF}")" ||
        fail 'Could not reach Flathub'
    [[ "${latest}" =~ ^[0-9a-f]{64}$ ]] || fail "Unexpected commit ID from Flathub: ${latest}"

    if [[ -f "${REFUSED_COMMIT}" && "$(cat "${REFUSED_COMMIT}")" == "${latest}" ]]; then
        hold "Flathub commit ${latest} was refused before (step 5)"
    fi

    if [[ "${installed}" == "${latest}" ]]; then
        echo "Zoom is up to date (commit ${latest})."
        write_status ok
        return
    fi

    # Step 3: every download URL in the new release must be Zoom's own.
    local metadata urls=()
    metadata="$(flatpak remote-info --system --show-metadata --commit="${latest}" \
                    "${REMOTE}" "${REF}")" || fail "Could not read Flathub commit ${latest}"
    mapfile -t urls < <(metadata_extra_data_urls <<< "${metadata}")
    echo "Flathub commit ${latest} downloads Zoom from:"
    log_urls "${urls[@]}"
    urls_are_official "${urls[@]}" ||
        hold "Flathub commit ${latest} downloads Zoom from a URL that is not ${OFFICIAL_URL_RE}"

    # Step 4: install or update to exactly that commit. Zoom is unmasked only
    # while this runs; the trap masks it again even if flatpak fails.
    trap 'flatpak mask --system "${APP}" > /dev/null' EXIT
    flatpak mask --system --remove "${APP}" > /dev/null
    if [[ -z "${installed}" ]]; then
        flatpak install --system --noninteractive "${REMOTE}" "${REF}"
    else
        flatpak update --system --noninteractive --commit="${latest}" "${REF}"
    fi
    flatpak mask --system "${APP}" > /dev/null
    trap - EXIT

    # Step 5: check what was really installed, from the URLs Flatpak used.
    local now sources
    now="$(flatpak info --system --show-commit "${APP}")"
    sources="$(ostree show --repo="${SYSTEM_REPO}" \
                   --print-metadata-key=xa.extra-data-sources "${now}")" || sources=''
    mapfile -t urls < <(commit_extra_data_urls <<< "${sources}")
    echo "Installed commit ${now} downloaded Zoom from:"
    log_urls "${urls[@]}"
    if ! urls_are_official "${urls[@]}"; then
        flatpak uninstall --system --noninteractive "${APP}"
        echo "${now}" > "${REFUSED_COMMIT}"
        # Not "removed by you": install again once Flathub has a good release.
        rm -f "${INSTALLED_MARKER}"
        hold "Installed commit ${now} used a download URL that is not Zoom's; Zoom was uninstalled"
    fi

    touch "${INSTALLED_MARKER}"
    echo "Zoom is now at commit ${now}."
    write_status ok
}

# Run only when executed, not when sourced by the CI checks.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
