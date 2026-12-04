# shellcheck shell=bash
# The Fedora release this image is built on. This is the only place it is
# written down: everything that needs the number reads it from here.
#
# Read by (all with `source`):
#   - resolve-kinoite-base.sh   which Kinoite tag (":45") to pin to a digest
#   - nvidia-prep.sh            refuses a base image of any other release
#   - enable-rpmfusion.sh       refuses a base image of any other release
#   - Justfile (just build)     the "45.YYYYMMDD..." image version label
#   - .github/workflows/build.yml  the disposable Fedora container used for
#                                  the kernel and RPM Fusion preflight checks
#
# Upgrading to a new Fedora release is a change to the line below. Before
# merging that change, re-check the items listed under "Upgrading Fedora" in
# README.md; the build checks fail closed if one of them no longer holds.

FEDORA_VERSION=45

# Refuse anything that is not a plain number, so a typo cannot end up in an
# image tag, a URL or a label.
if [[ ! "${FEDORA_VERSION}" =~ ^[0-9]+$ ]]; then
    echo "fedora-version.sh: FEDORA_VERSION must be a number, got: ${FEDORA_VERSION}" >&2
    exit 1
fi
readonly FEDORA_VERSION
