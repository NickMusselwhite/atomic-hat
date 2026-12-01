#!/bin/bash

set -euo pipefail
export LC_ALL=C

regular_file() {
    [[ -f "$1" && ! -L "$1" && -s "$1" ]]
}

# Canonical, domain-separated manifest. Include every RPM that the runtime
# wildcard could install; reject unexpected files and symbolic links.
manifest() (
    # Explicit guards are necessary even when command substitution disables
    # Bash's errexit inside this function.
    cd "$1" || exit 1
    [[ -d rpms && ! -L rpms ]] || exit 1
    regular_file public_key.der || exit 1
    regular_file cache-key.txt || exit 1
    [[ "$(cat cache-key.txt)" =~ ^[0-9a-f]{64}$ ]] || exit 1
    shopt -s nullglob dotglob
    rpms=(rpms/*)
    (( ${#rpms[@]} > 0 )) || exit 1
    for package in "${rpms[@]}"; do
        [[ "${package}" =~ ^rpms/kmod-nvidia-[a-zA-Z0-9._+-]+\.rpm$ ]] || exit 1
        regular_file "${package}" || exit 1
    done
    printf 'atomic-hat-nvidia-artifact-manifest-v1\n'
    sha256sum -- cache-key.txt public_key.der "${rpms[@]}"
)

case "${1:-}" in
    manifest)
        [[ $# -eq 2 ]]
        manifest "$2"
        ;;
    verify)
        [[ $# -eq 4 ]]
        artifact_dir="$2"
        trusted_cert="$3"
        expected_key="$4"
        [[ "${expected_key}" =~ ^[0-9a-f]{64}$ ]]
        [[ -d "${artifact_dir}" && ! -L "${artifact_dir}" ]]
        regular_file "${artifact_dir}/public_key.der"
        regular_file "${artifact_dir}/cache-key.txt"
        regular_file "${artifact_dir}/manifest.txt"
        regular_file "${artifact_dir}/manifest.sig"
        # Trust the independently supplied certificate, never the bundle's
        # certificate as a source of trust. Require the expected cache key.
        cmp "${trusted_cert}" "${artifact_dir}/public_key.der"
        cmp <(printf '%s\n' "${expected_key}") "${artifact_dir}/cache-key.txt"
        openssl x509 -inform DER -in "${trusted_cert}" -noout -checkend 0
        openssl dgst -sha256 \
            -verify <(openssl x509 -inform DER -in "${trusted_cert}" -pubkey -noout) \
            -signature "${artifact_dir}/manifest.sig" "${artifact_dir}/manifest.txt"
        # Reconstruct the entire manifest instead of trusting paths from it.
        # Fail if any byte, name, or member of the RPM set differs.
        actual_manifest="$(manifest "${artifact_dir}")"
        cmp <(printf '%s\n' "${actual_manifest}") "${artifact_dir}/manifest.txt"
        echo 'PASS: authenticated NVIDIA artifact manifest and complete RPM set'
        ;;
    *)
        echo 'Usage: nvidia-artifact.sh manifest DIR | verify DIR TRUSTED_CERT EXPECTED_KEY' >&2
        exit 2
        ;;
esac
