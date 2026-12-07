#!/usr/bin/env bash
# Show a desktop notification when the Zoom guard (zoom-flatpak-guard.sh) has
# held Zoom back, or has not been able to check for updates for 3 days.
# Explained in docs/zoom-flatpak.md.
#
# Runs as you, not as root, from two systemd user units:
#   atomic-hat-zoom-guard-notify.service  at every login
#   atomic-hat-zoom-guard-notify.path     whenever the guard writes its status
#
# It only reads the status file, which holds fixed words and numbers, so
# nothing from Flathub ever reaches the notification text.

set -euo pipefail

readonly STATUS_FILE=/var/lib/atomic-hat/zoom-guard/status
readonly STALE_AFTER=$(( 3 * 24 * 60 * 60 ))   # 3 days, in seconds

# No status yet: the guard has not run since this image was installed.
[[ -r "${STATUS_FILE}" ]] || exit 0

state="$(sed -n 's/^state=\([a-z]*\)$/\1/p' "${STATUS_FILE}")"
last_ok="$(sed -n 's/^last_ok=\([0-9]*\)$/\1/p' "${STATUS_FILE}")"
details='Details: journalctl -u atomic-hat-zoom-guard'

case "${state}" in
    held)
        notify-send --urgency=critical --app-name='Atomic Hat' --icon=dialog-warning \
            'Zoom update held back' \
            "The new Zoom release on Flathub downloads Zoom from somewhere other than cdn.zoom.us, so it was not installed. Zoom stays on its current version. ${details}"
        ;;
    error)
        if (( $(date +%s) - ${last_ok:-0} > STALE_AFTER )); then
            notify-send --urgency=normal --app-name='Atomic Hat' --icon=dialog-warning \
                'Zoom has not been checked for updates' \
                "The Zoom guard has not completed a check for over 3 days, so Zoom may be out of date. ${details}"
        fi
        ;;
esac
