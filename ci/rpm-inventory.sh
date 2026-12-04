#!/usr/bin/env bash
# Prove rechunking did not add, drop or change any RPM.
#
# Usage: ci/rpm-inventory.sh record IMAGE    before rechunking
#        ci/rpm-inventory.sh compare IMAGE   after rechunking
#
# Rechunking rewrites every layer of the image. "record" saves a sorted list
# of every installed package with its exact epoch:version-release; "compare"
# makes the same list again and fails, showing the difference, if the two
# lists are not identical.

set -euo pipefail

mode="$1"
image="$2"
before="${RUNNER_TEMP}/atomic-hat-rpms-before.txt"
after="${RUNNER_TEMP}/atomic-hat-rpms-after.txt"

list_rpms() {
    podman run --rm --entrypoint rpm "${image}" \
        -qa --qf '%{NAME}.%{ARCH} %{EPOCHNUM}:%{VERSION}-%{RELEASE}\n' |
        sort
}

case "${mode}" in
    record)
        list_rpms > "${before}"
        echo "Recorded $(wc -l < "${before}") RPMs"
        ;;
    compare)
        list_rpms > "${after}"
        diff -u "${before}" "${after}"
        echo "PASS: all installed RPMs and versions survived rechunking"
        ;;
    *)
        echo "Usage: $0 record|compare IMAGE" >&2
        exit 1
        ;;
esac
