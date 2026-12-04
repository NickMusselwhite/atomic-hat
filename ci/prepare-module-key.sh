#!/usr/bin/env bash
# CI step "Prepare module signing key" (build_push job).
#
# Usage: ci/prepare-module-key.sh test|release
#
# The NVIDIA kernel module must be signed so it loads with Secure Boot on.
#   test     pull requests and other branches: make a throwaway key and
#            certificate that expire in two days. They never leave the
#            runner, and a module signed with them only loads on a machine
#            that has enrolled that certificate (none has).
#   release  the default branch: write the real private key from the
#            MODULE_SIGNING_KEY secret (release environment); its certificate is atomic-hat.der in
#            the repository, which users enroll as a Secure Boot MOK.
#
# The key is written under $RUNNER_TEMP with owner-only permissions; the
# workflow deletes it right after the build (step "Remove module signing
# files"). `just build` reads the two paths written to $GITHUB_ENV:
#   MODULE_SIGNING_KEY_FILE, MODULE_SIGNING_CERT_FILE

set -euo pipefail

mode="$1"
umask 077  # files created below are readable by this user only
signing_dir="${RUNNER_TEMP}/atomic-hat-signing"
mkdir -p "${signing_dir}"

case "${mode}" in
    test)
        # Extended key usage 1.3.6.1.4.1.2312.16.1.2 marks a kernel module
        # signing key; codeSigning is the generic equivalent.
        openssl req -new -x509 -newkey rsa:2048 -sha256 -days 2 -noenc \
            -subj '/CN=Atomic Hat CI test only/' \
            -addext 'basicConstraints=critical,CA:FALSE' \
            -addext 'keyUsage=critical,digitalSignature' \
            -addext 'extendedKeyUsage=codeSigning,1.3.6.1.4.1.2312.16.1.2' \
            -keyout "${signing_dir}/module.key" \
            -outform DER -out "${signing_dir}/module.der"
        cert_file="${signing_dir}/module.der"
        ;;
    release)
        if [[ -z "${MODULE_SIGNING_KEY:-}" ]]; then
            echo '::error::MODULE_SIGNING_KEY is empty. It must be a secret of the release environment, and this job must run on main (docs/github-settings.md).'
            exit 1
        fi
        printf '%s\n' "${MODULE_SIGNING_KEY}" > "${signing_dir}/module.key"
        cert_file="${GITHUB_WORKSPACE}/atomic-hat.der"
        ;;
    *)
        echo "Usage: $0 test|release" >&2
        exit 1
        ;;
esac

{
    echo "MODULE_SIGNING_KEY_FILE=${signing_dir}/module.key"
    echo "MODULE_SIGNING_CERT_FILE=${cert_file}"
} >> "${GITHUB_ENV}"
