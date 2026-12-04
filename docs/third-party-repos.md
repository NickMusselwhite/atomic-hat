# Third-party RPM repositories: 1Password and Sunshine

Two applications come from their vendors' own RPM repositories rather than
from Fedora or RPM Fusion:

| Application | Repository | Signing key (full fingerprint) |
| --- | --- | --- |
| 1Password | `downloads.1password.com/linux/rpm/stable` | `3FEF 9748 469A DBE1 5DA7 CA80 AC2D 6274 2012 EA22` |
| Sunshine | LizardByte's Cloudsmith `beta` repository | `32AF 011D 35AB 38BA 5793 DB9C AD21 5768 C64C 6220` |

The repository definitions are in `system_files/etc/yum.repos.d/` and the
public keys in `system_files/etc/pki/rpm-gpg/`. The fingerprints are pinned in
[`build_files/applications.sh`](../build_files/applications.sh), and the
checks live in [`build_files/repo-keys.sh`](../build_files/repo-keys.sh).

## What the build checks

For each of the two repositories, the build stops unless all of these hold:

1. **The committed key is the pinned key.** The key file is loaded into an
   empty, throwaway RPM database. Exactly one key must come out, and its full
   40-digit fingerprint must equal the pin. Only then is it imported into the
   image's RPM database.
2. **The `.repo` file cannot bypass the key.** Every section must set
   `gpgcheck=1` (packages are signed), `repo_gpgcheck=1` (the package list
   itself is signed) and `gpgkey=` pointing at exactly the pinned file. Any
   other `gpgkey` value, `sslverify=0`, or a missing setting fails the build.
3. **DNF verifies every package and the repository metadata** with that key,
   because of the settings in step 2.
4. **The installed package was signed by the pinned key**, and not by some
   other key the image trusts (Fedora's, RPM Fusion's, Zoom's). An unsigned
   package also fails here.

### Why each step

- **Why commit the key instead of downloading it?** The usual instructions
  (`rpm --import https://...`) trust whatever the server returns on the day
  of the build. If that server, its CDN or the TLS connection is compromised,
  an attacker's key is imported and then used to "verify" the attacker's
  packages. A committed key changes only through a reviewed commit.
- **Why also pin the fingerprint?** A key file is an opaque blob in a diff.
  A 40-digit fingerprint in a script is easy to read, easy to compare with
  the vendor's published value, and has to change visibly whenever the key
  changes. The build compares the two, so neither can change alone.
- **Why full fingerprints?** Short (8-digit) and long (16-digit) key IDs can
  be matched by generating keys until one collides. A full fingerprint
  cannot be forged that way.
- **Why check the `.repo` file?** DNF imports whatever key a repository's
  `gpgkey=` names. Pinning a file is pointless if the `.repo` file can point
  at a URL instead, or turn checking off.
- **Why `repo_gpgcheck=1`?** Package signatures alone do not stop a mirror
  from serving an *old* signed package with a known vulnerability, or hiding
  an update. A signed package list does.
- **Why check the signer after installing?** Step 4 confirms the package
  came from the vendor and was not satisfied by an unrelated trusted key.
  Matching the 16-digit key ID there is safe: DNF already checked the
  signature cryptographically against a real key, and the only key with
  that ID in the image is the one pinned in step 1.

## Where the fingerprints were checked

Checked on 2026-12-03, when the pins were added. The automated checks ran in
CI on [PR 53](https://github.com/NickMusselwhite/atomic-hat/pull/53); the
Cloudsmith key page was checked by hand.

**1Password** (`Code signing for 1Password <codesign@1password.com>`,
RSA 4096, created 2017-05-18, expires 2032-05-16):

- 1Password's install guide, which states the fingerprint in text:
  <https://support.1password.com/install-linux/>
- The key file that guide imports:
  <https://downloads.1password.com/linux/keys/1password.asc>
- A public keyserver run independently of 1Password: `keyserver.ubuntu.com`
- 1Password's live repository metadata (`repomd.xml.asc`) verifies with the
  committed key.

**LizardByte / Sunshine** (`Cloudsmith Package (lizardbyte/beta)
<support@cloudsmith.io>`, RSA 3072, created 2024-07-08):

- Cloudsmith's public key page for the repository, checked by hand:
  <https://cloudsmith.io/~lizardbyte/repos/beta/pub-keys/>
- Sunshine's install documentation sends users to LizardByte's Cloudsmith
  repository and Cloudsmith's setup script:
  <https://github.com/LizardByte/Sunshine/blob/master/docs/getting_started.md>
- Cloudsmith's repository key URLs, both the generic `gpg.key` and
  `gpg.C64C6220.key`, which names the key's short ID.
- Every key URL in the `.repo` file that Cloudsmith generates for Fedora 45
  (what its setup script installs) serves that same key.
- Cloudsmith's live repository metadata verifies with the committed key.

An honest limitation: unlike 1Password, LizardByte does not publish this
fingerprint anywhere of its own. Cloudsmith creates and holds the key for
the repository, so every LizardByte source above is ultimately Cloudsmith.
The pin therefore proves "this is the key Cloudsmith uses for
`lizardbyte/beta`", which is what a normal Sunshine install trusts too. It
also means the key cannot change without a reviewed commit, even if
Cloudsmith's key were replaced.

## Why Sunshine uses the beta repository

Sunshine is the most network-exposed application in the image, so the
stable channel would normally be preferred. On 2026-12-04 the two
LizardByte Cloudsmith repositories offered these Sunshine packages for
Fedora 45 (x86_64), listed from each repository's signed metadata by a
temporary CI job on [PR 57](https://github.com/NickMusselwhite/atomic-hat/pull/57):

| Repository | Newest Sunshine | Other versions |
| --- | --- | --- |
| `lizardbyte/stable` | `0.17.0-1` (a 2022 release, no Fedora tag) | 0.14.0 to 0.16.0, same era |
| `lizardbyte/beta` | `2026.1128.53041-1.fc45` (2026-11-28) | five other builds since 2026-10-06 |

Switching to stable today would install a Sunshine several years older than
the current one. For a program that accepts connections from the network,
missing years of fixes is the larger risk than running a prerelease, so the
image stays on beta.

Sunshine's own install guide says why: "Stable builds are only available if
the Sunshine release was made after the Fedora version release", and
recommends the beta repository for that reason
(<https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2getting__started.html>).
The latest stable release on GitHub (v2026.914.233613) predates Fedora 45's
release and was not published to the stable repository for Fedora 45.

**When to revisit:** after LizardByte publishes a stable release newer than
the last beta build in use. Check that the stable repository lists a
`.fc45` (or later) Sunshine package, then switch. The stable repository's
key was fetched in the same CI job, so the pin is ready:

- `Cloudsmith Package (lizardbyte/stable) <support@cloudsmith.io>`,
  RSA 3072, created 2024-07-08
- Fingerprint `10BA 2B87 6CFD EE01 245A 2F2B 04C8 71E8 D308 324E`
- It is a different key from the beta repository's: Cloudsmith creates one
  key per repository.
- Sources that agreed on 2026-12-04: the repository's `gpg.key`; the
  `.repo` file Cloudsmith generates for Fedora 45, which names
  `gpg.04C871E8D308324E.key`; and the live `repomd.xml`, whose signature
  verified with that key alone. Check the fingerprint again, on
  <https://cloudsmith.io/~lizardbyte/repos/stable/pub-keys/>, when you
  switch.

To switch: commit that key as `lizardbyte-stable.asc`, rename the `.repo`
file and its sections to `lizardbyte-stable` with `stable` in the URLs, and
replace the pin in `applications.sh`. The checks above apply unchanged.

## Checking the keys yourself

On any Linux machine with `gpg`:

```bash
gpg --show-keys system_files/etc/pki/rpm-gpg/1password.asc \
                system_files/etc/pki/rpm-gpg/lizardbyte-beta.asc
```

Compare the printed fingerprints with the table at the top of this page
and with the vendor pages listed above.

## When a vendor rotates its key

The image build fails closed: DNF refuses packages signed by a new key, so
no image is published with a 1Password or Sunshine package that the pinned
key did not sign. To move to a new key:

1. Get the new fingerprint from the sources above (for 1Password, the
   install guide's text is the most important one).
2. Replace the key file and the pin in `applications.sh` in one commit.

Nothing updates these keys automatically. A new key only arrives through a
commit you review and merge.

## Comparison with Zoom

Zoom's RPM is installed by URL in `applications.sh`. Its key is downloaded at
build time and its fingerprint is pinned (`84C3 65D6 CC9A 4886 CA92 6BCC 4F21
9739 9706 AC24`), so a substituted key fails the build. It differs from the
pattern above in two ways: the key is not committed, and `rpm -K` checks the
package against every key in the image rather than the Zoom key alone.
