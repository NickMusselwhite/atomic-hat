#!/usr/bin/env bash
# Run every linter on the repository, the same way in CI and locally.
#
# Usage: ci/lint.sh            (from anywhere inside the repository)
#        just lint             (the same thing)
#
# What runs, each from a container image pinned by digest under tools/:
#   - ShellCheck: every tracked *.sh file     (tools/shellcheck/Containerfile)
#   - actionlint: .github/workflows/*.yml      (tools/actionlint/Containerfile)
#   - zizmor: .github/ (workflows, dependabot) (tools/zizmor/Containerfile)
#
# The repository is mounted read-only, so no linter can change a file.
# All three always run, so one run shows every problem; the script then exits
# non-zero if any of them failed.
#
# zizmor's online checks (for example, known-vulnerable action versions) need
# a GitHub token. CI passes its read-only token as GH_TOKEN; without one, as
# in a local run, zizmor runs its offline checks only.
#
# Requires podman.

set -euo pipefail

repo_root="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd "${repo_root}"

# Print the image named on the single FROM line of tools/NAME/Containerfile,
# and refuse anything that is not pinned to a sha256 digest.
pinned_image() {
    local file="tools/$1/Containerfile" image
    image="$(sed -n 's/^FROM[[:space:]]\{1,\}\([^[:space:]]*\)[[:space:]]*$/\1/p' "${file}")"
    if [[ ! "${image}" =~ ^[a-z0-9.-]+/[a-z0-9./_-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$ ]]; then
        echo "${file} must contain one FROM image[:tag]@sha256:<digest>, got: ${image}" >&2
        exit 1
    fi
    printf '%s\n' "${image}"
}

shellcheck_image="$(pinned_image shellcheck)"
actionlint_image="$(pinned_image actionlint)"
zizmor_image="$(pinned_image zizmor)"

# --network=none: shellcheck and actionlint need no network at all.
# :ro          : the linters can read the repository but not change it.
run_tool() {
    podman run --rm --network=none -v "${repo_root}:/repo:ro" -w /repo "$@"
}

failed=()

# --- shellcheck --------------------------------------------------------------
# -x follows `source` lines so variables defined in sourced files (such as
# FEDORA_VERSION) are known. Every finding fails the check; a script that
# must break a rule says why on a `# shellcheck disable=` line next to it.
mapfile -t scripts < <(git ls-files '*.sh')
echo "== shellcheck (${#scripts[@]} scripts) ${shellcheck_image}"
if run_tool "${shellcheck_image}" -x "${scripts[@]}"; then
    echo "PASS: shellcheck"
else
    failed+=(shellcheck)
fi

# --- actionlint --------------------------------------------------------------
# Reads .github/actionlint.yaml for repository settings.
echo "== actionlint ${actionlint_image}"
if run_tool "${actionlint_image}" -color; then
    echo "PASS: actionlint"
else
    failed+=(actionlint)
fi

# --- zizmor ------------------------------------------------------------------
# Online mode needs network access to the GitHub API, so it is the one linter
# not started with --network=none. The token is passed by name (-e GH_TOKEN),
# so it never appears on a command line.
echo "== zizmor ${zizmor_image}"
if [[ -n "${GH_TOKEN:-}" ]]; then
    zizmor_run=(podman run --rm -e GH_TOKEN -v "${repo_root}:/repo:ro" -w /repo "${zizmor_image}")
else
    echo "GH_TOKEN not set: running zizmor's offline audits only."
    zizmor_run=(run_tool "${zizmor_image}" --offline)
fi
if "${zizmor_run[@]}" --no-progress .github; then
    echo "PASS: zizmor"
else
    failed+=(zizmor)
fi

if (( ${#failed[@]} > 0 )); then
    echo "::error title=Lint::Failed: ${failed[*]}"
    exit 1
fi
echo "PASS: all linters"
