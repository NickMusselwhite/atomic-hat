#!/usr/bin/env bash
# Runs inside a disposable Fedora container (see ci/run-in-fedora.sh).
#
# The NVIDIA module is compiled against kernel-devel for the exact kernel in
# the Kinoite base. Fedora sometimes ships a kernel in Kinoite before the
# matching kernel-devel reaches the repositories; fail early, with a clear
# message, instead of after a long build.
#
# Input: KERNEL_VERSION, the kernel in the pinned Kinoite base
#        (from ci/resolve-base.sh).

set -euo pipefail

: "${KERNEL_VERSION:?KERNEL_VERSION must be set}"

format='%{name}-%{version}-%{release}.%{arch}\n'

for pkg in kernel-devel kernel-devel-matched; do
    expected="${pkg}-${KERNEL_VERSION}"
    echo "Checking ${expected}"

    available="$(dnf5 repoquery --available --queryformat "${format}" "${pkg}")"

    # -x: the whole line must match, so a similar version cannot pass.
    if ! grep -Fxq "${expected}" <<< "${available}"; then
        echo "::error title=Kernel mismatch::Missing ${expected}"
        exit 1
    fi

    echo "MATCH: ${expected}"
done
