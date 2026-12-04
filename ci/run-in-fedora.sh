#!/usr/bin/env bash
# Run a check script inside a disposable Fedora container.
#
# Usage: ci/run-in-fedora.sh SCRIPT [VARIABLE...]
#   SCRIPT    path inside the repository, e.g. ci/in-fedora/check-kernel-devel.sh
#   VARIABLE  names of environment variables to pass into the container
#
# Why a container: the preflight checks query Fedora and RPM Fusion
# repositories. Running them in a throwaway container of the same Fedora
# release as the image means they cannot change the CI runner or the image.
# The release comes from build_files/fedora-version.sh.
#
# The repository is mounted read-only at /src, so the check runs the same
# scripts as the image build (for example build_files/enable-rpmfusion.sh)
# and cannot modify them.
#
# Requires podman.

set -euo pipefail

script="$1"
shift

repo_root="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# shellcheck source=build_files/fedora-version.sh
source "${repo_root}/build_files/fedora-version.sh"

env_args=()
for name in "$@"; do
    env_args+=(-e "${name}")
done

podman run --rm \
    "${env_args[@]}" \
    -v "${repo_root}:/src:ro" \
    "registry.fedoraproject.org/fedora:${FEDORA_VERSION}" \
    bash -euo pipefail "/src/${script}"
