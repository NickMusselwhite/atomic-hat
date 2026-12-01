#!/usr/bin/env bash
set -euo pipefail
umask 077

# Exercise the production verifier with disposable keys and dummy RPM bytes.
# No Fedora image, actual NVIDIA RPM, or release secret is required.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
verifier=build_files/nvidia-artifact.sh
work_dir="$(mktemp -d)"
trap 'rm -rf -- "${work_dir}"' EXIT
artifact_dir="${work_dir}/artifact"
trusted_cert="${work_dir}/test.der"
mkdir -p "${artifact_dir}/rpms"
openssl req -new -x509 -newkey rsa:2048 -sha256 -days 2 -noenc \
    -subj '/CN=Atomic Hat artifact test only/' \
    -keyout "${work_dir}/test.key" -outform DER -out "${trusted_cert}"
cp "${trusted_cert}" "${artifact_dir}/public_key.der"
expected_key="$(printf 'atomic-hat-test-inputs' | sha256sum | cut -d ' ' -f 1)"
printf '%s\n' "${expected_key}" > "${artifact_dir}/cache-key.txt"
rpm_name=kmod-nvidia-test.rpm
printf 'dummy RPM bytes\n' > "${artifact_dir}/rpms/${rpm_name}"
bash "${verifier}" manifest "${artifact_dir}" > "${artifact_dir}/manifest.txt"
openssl dgst -sha256 -sign "${work_dir}/test.key" -passin pass: \
    -out "${artifact_dir}/manifest.sig" "${artifact_dir}/manifest.txt"

verify() {
    bash "${verifier}" verify "$1" "${trusted_cert}" "$2"
}
expect_rejection() {
    if verify "$1" "$2"; then
        echo "ERROR: accepted invalid NVIDIA artifact: $3" >&2
        exit 1
    fi
    echo "PASS: rejected $3"
}

verify "${artifact_dir}" "${expected_key}"
wrong_key="$(printf '%064d' 0)"
[[ "${wrong_key}" != "${expected_key}" ]]
expect_rejection "${artifact_dir}" "${wrong_key}" "incorrect expected key"

# Modify a disposable copy, restoring the original RPM before the next test.
test_dir="${work_dir}/tampered"
cp -a "${artifact_dir}" "${test_dir}"
printf 'tampered' >> "${test_dir}/rpms/${rpm_name}"
expect_rejection "${test_dir}" "${expected_key}" "modified RPM"
cp "${artifact_dir}/rpms/${rpm_name}" "${test_dir}/rpms/${rpm_name}"
cp "${test_dir}/rpms/${rpm_name}" "${test_dir}/rpms/kmod-nvidia-unlisted.rpm"
expect_rejection "${test_dir}" "${expected_key}" "unlisted RPM"
rm "${test_dir}/rpms/kmod-nvidia-unlisted.rpm"
printf 'tampered\n' >> "${test_dir}/manifest.txt"
expect_rejection "${test_dir}" "${expected_key}" "modified manifest"

verify "${artifact_dir}" "${expected_key}"
echo 'PASS: NVIDIA artifact authentication regression tests'
