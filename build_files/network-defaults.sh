#!/usr/bin/env bash
set -euo pipefail

# Make the atomic-hat firewall zone the default. Why, and how to change it on
# the PC, is in docs/network-defaults.md. The zone itself is
# system_files/usr/lib/firewalld/zones/atomic-hat.xml, already copied into
# the image by runtime-apps.sh before this runs.

# Fedora ships /etc/firewalld/firewalld.conf as a symlink to
# firewalld-workstation.conf, which says DefaultZone=FedoraWorkstation.
# firewall-offline-cmd is firewalld's own tool for changing settings while
# the daemon is not running. It replaces the symlink with a regular file that
# keeps Fedora's other settings and changes only DefaultZone. It also refuses
# a zone that does not exist or whose XML does not parse, so a mistake in the
# zone file fails the build here instead of on the PC.
firewall-offline-cmd --set-default-zone=atomic-hat

# firewall-offline-cmd keeps a backup of the file it replaced. The image
# does not need it, and Fedora's original is still next to it anyway.
rm -f -- /etc/firewalld/firewalld.conf.old

# Show the result in the build log, for anyone reading it.
firewall-offline-cmd --zone=atomic-hat --list-all
