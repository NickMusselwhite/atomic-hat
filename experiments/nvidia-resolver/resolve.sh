#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
out=/experiment-output
inventory() {
    rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort
}

# Match the preparation stage's build macro before loading repository metadata.
install -D -m 0644 /experiment-inputs/macros.nvidia-open /etc/rpm/macros.nvidia-open

# Install only the repository definitions, as production preparation does.
dnf5 install -y \
    https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm \
    https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm
inventory > "${out}/before-instrumentation.txt"
# The bindings may not be present in Kinoite. If needed, install them only
# in this disposable experiment, and report every instrumentation change.
if ! python3 -c 'import libdnf5; import libdnf5.transaction' 2>/dev/null; then
    dnf5 install -y --setopt=install_weak_deps=False python3-libdnf5
fi
inventory > "${out}/after-instrumentation.txt"
if diff -u "${out}/before-instrumentation.txt" "${out}/after-instrumentation.txt"; then
    echo 'PASS: solver instrumentation did not change the RPM inventory'
else
    status=$?
    [[ "${status}" == 1 ]] || exit "${status}"
    echo 'NOTE: instrumentation changed the baseline; exact comparison may be affected'
fi
# Capture the baseline once for each independent solve, without running any
# transaction between them. The second solve may reuse cached metadata.
time python3 /experiment/resolve-nvidia.py "${out}"
python3 /experiment/snapshot.py "${out}" resolver
mkdir "${out}/repeat"
inventory > "${out}/repeat/after-instrumentation.txt"
time python3 /experiment/resolve-nvidia.py "${out}/repeat"
python3 /experiment/snapshot.py "${out}/repeat" resolver
