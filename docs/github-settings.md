# GitHub settings this repository relies on

Some of Atomic Hat's security lives in the repository's GitHub settings, not
in files. Code cannot change these, so this page lists what they should be,
why, and how to set them. Check them again after any change to the workflow.

| Setting | Why |
| --- | --- |
| [`release` environment](#1-release-environment-for-the-signing-keys), limited to `main`, holding both signing keys | No other branch can ever read the keys |
| [Ruleset on `main`](#2-ruleset-protecting-main) | Every change to `main` goes through a pull request with passing checks |
| [Dependabot alerts and security updates](#3-dependabot-alerts-and-security-updates) | Warns about pinned dependencies with known vulnerabilities |

## 1. `release` environment for the signing keys

Two secrets can make an image that an Atomic Hat PC trusts:

- `MODULE_SIGNING_KEY` signs the NVIDIA kernel module; Secure Boot loads
  it because `atomic-hat.der` is enrolled as a MOK.
- `SIGNING_SECRET` is the Cosign key; `bootc upgrade` accepts only images
  signed by it ([image-signatures.md](image-signatures.md)).

**The problem with repository secrets.** A repository secret is available
to every workflow run in the repository, on any branch. `build.yml` used
them only on `main` because of `if:` lines, but a branch can edit
`build.yml`. A pull request from a branch of this repository (not a fork),
or a manual run on another branch, runs that branch's copy of the
workflow, so changing those lines would expose both keys.

**The fix.** The keys are stored as secrets of an *environment* named
`release`, whose "deployment branches" setting allows only `main`. GitHub
checks that setting itself before a job starts: a job on any other branch
that asks for `release` is refused, and its secrets are never sent to the
runner. In `build.yml`, the `build_push` job asks for `release` only on
`main` (pushes, the daily schedule and manual runs there), and asks for no
environment in pull requests, which sign with throwaway keys instead.

No required reviewers are set on the environment: every daily build would
otherwise wait for a click. The branch limit is the protection.

### Setting it up (once)

The secret values cannot be read back out of GitHub, so you need the
original private key files: the PEM file behind `MODULE_SIGNING_KEY`
(its certificate is `atomic-hat.der`) and `cosign.key`. If you do not have
them, stop here and keep the repository secrets; see "If you lost the key
files" below.

Do the steps in this order, so no build is left without its keys.

1. **Create the environment.** Settings → Environments → New environment.
   Name: `release` → Configure environment.
2. **Limit it to `main`.** Under "Deployment branches and tags", choose
   "Selected branches and tags" → Add deployment branch or tag rule →
   Ref type: Branch, Name pattern: `main` → Add rule. Leave "Required
   reviewers" and "Wait timer" off.
3. **Add both secrets** on the same page, under "Environment secrets" →
   Add environment secret:
   - Name `MODULE_SIGNING_KEY`, value: the whole PEM private key file,
     including the `-----BEGIN` and `-----END` lines.
   - Name `SIGNING_SECRET`, value: the whole `cosign.key` file.
4. **Merge the pull request** that adds `environment:` to `build.yml`.
5. **Check a real build.** The push to `main` starts one (or Actions →
   Build container image → Run workflow, branch `main`). On the run's
   page, the "Build and push image" job should show `release` next to its
   name, and "Sign container image" and "Verify published signature" should
   pass.
6. **Delete the old repository secrets.** Settings → Secrets and variables
   → Actions → "Repository secrets" → delete `MODULE_SIGNING_KEY` and
   `SIGNING_SECRET`. Until you do this, the old copies are still readable
   from any branch. (Where both exist, the environment's copy wins, so the
   build in step 5 already used the new ones.)
7. **Delete the key files from your computer**, or keep them only where you
   keep other offline secrets (a password manager or an encrypted drive).

### If you lost the key files

Do not delete the repository secrets: that would end signed releases until
the keys are rotated. Rotating the Cosign key is described in
[image-signatures.md](image-signatures.md); a new module key also means
enrolling a new MOK on the PC. Copying a secret from one place to another
with a workflow is possible but needs a personal access token with
repository administration rights, which is a bigger risk than the one this
page removes.

## 2. Ruleset protecting `main`

Everything pushed to `main` is built, signed and shipped to the PC. The
ruleset makes sure that happens only after the pull request build, the
signing rehearsal and the linters have passed, and that history cannot be
rewritten.

Its rules, also saved as [`.github/rulesets/protect-main.json`](../.github/rulesets/protect-main.json):

| Rule | Effect |
| --- | --- |
| Restrict deletions | `main` cannot be deleted |
| Block force pushes | `main`'s history cannot be rewritten |
| Require a pull request, 0 approvals | No direct pushes; with one maintainer, nobody else could approve, so 0 |
| Require status checks: `Build and push image` and `shellcheck, actionlint, zizmor`, from GitHub Actions only | A pull request cannot be merged until the build (including the signing test) and the linters pass. "From GitHub Actions only" stops another app from posting a fake passing check with the same name |
| No bypass list | Applies to admins too |

The checks are not required to run against the very latest `main`
("strict"), because with one maintainer that only adds rebuilds.

### Setting it up

Either import the file: Settings → Rules → Rulesets → New ruleset ▾ →
Import a ruleset → choose `.github/rulesets/protect-main.json` (download
it from GitHub first) → Create.

Or click it in by hand: Settings → Rules → Rulesets → New ruleset → New
branch ruleset, then:

1. Ruleset name: `Protect main`. Enforcement status: Active.
2. Target branches → Add target → Include default branch.
3. Leave "Restrict deletions" and "Block force pushes" ticked.
4. Tick "Require a pull request before merging". Required approvals: 0.
5. Tick "Require status checks to pass" → Add checks → type
   `Build and push image` and pick the one from GitHub Actions; do the same
   for `shellcheck, actionlint, zizmor`.
6. Create.

If you ever need to push to `main` directly (for example, CI itself is
broken and cannot be fixed in a pull request), set the ruleset's
enforcement to Disabled, push, and set it back to Active.

## 3. Dependabot alerts and security updates

Version updates (`.github/dependabot.yml`) propose new versions after a
seven-day cooldown. Alerts are separate: they tell you when something you
pin (an Action, a container image) has a published vulnerability, and
security updates open a fix pull request for it right away, without the
cooldown.

Settings → Advanced Security (called "Code security" on older pages):

1. Dependency graph: Enable (needed by the next two, usually already on).
2. Dependabot alerts: Enable.
3. Dependabot security updates: Enable.

Alerts then appear under the Security tab → Dependabot.
