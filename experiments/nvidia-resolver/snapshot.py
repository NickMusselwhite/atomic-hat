"""Compare observable build inputs; not a cache fingerprint or trust decision."""
import hashlib
import pathlib
import shutil
import subprocess
import sys
import tempfile

out = pathlib.Path(sys.argv[1])
prefix = sys.argv[2]

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def files_under(path):
    root = pathlib.Path(path)
    if root.is_file():
        return [root]
    if root.is_dir():
        return sorted(p for p in root.rglob("*") if p.is_file())
    return []

def write(name, lines):
    (out / f"{prefix}-{name}").write_text("".join(f"{line}\n" for line in sorted(set(lines))))

# Repository key bytes are distinct from RPM's imported gpg-pubkey records.
# Only inventory public keys; never inspect the signing private key.
keys = sorted(set(files_under("/etc/pki/rpm-gpg") +
                  files_under("/usr/share/pki/rpm-gpg")))
if not keys:
    raise RuntimeError("No repository public-key files discovered")
write("repo-key-files.tsv", [f"{p}\t{sha(p)}" for p in keys])
fingerprints = []
gpg = shutil.which("gpg")
if gpg:
    with tempfile.TemporaryDirectory() as home:
        for path in keys:
            result = subprocess.run(
                [gpg, "--no-options", "--batch", "--homedir", home,
                 "--with-colons", "--show-keys", str(path)],
                text=True, capture_output=True,
            )
            if result.returncode:
                print(f"NOTE: could not parse public key file {path}")
                continue
            primary = False
            for line in result.stdout.splitlines():
                fields = line.split(":")
                if fields[0] == "pub":
                    primary = True
                elif fields[0] == "sub":
                    primary = False
                elif fields[0] == "fpr" and primary:
                    fingerprints.append(f"{fields[9].lower()}\t{path}")
                    primary = False
else:
    print("NOTE: gpg unavailable; public key fingerprint mapping not measured")
write("repo-key-fingerprints.tsv", fingerprints)
if not fingerprints:
    raise RuntimeError("No repository key fingerprints discovered")

# Record repository definitions and solver configuration without including
# ephemeral metadata cache paths or timestamps.
repo_config = set()
for root in ["/etc/dnf", "/etc/yum.repos.d", "/usr/share/dnf5"]:
    repo_config.update(files_under(root))
write("repo-config-files.tsv", [f"{p}\t{sha(p)}" for p in repo_config])

# Cover common RPM configuration locations. A file inventory is evidence,
# not proof of all effective configuration inputs (macros can execute code).
paths = set()
for root in [
    "/etc/rpm", "/usr/lib/rpm/macros", "/usr/lib/rpm/rpmrc",
    "/usr/lib/rpm/macros.d", "/usr/lib/rpm/platform",
    "/usr/lib/rpm/fileattrs", "/usr/lib/rpm/redhat",
]:
    paths.update(files_under(root))
macro_rows = {str(p): sha(p) for p in paths}
write("rpm-config-files.tsv", [f"{p}\t{digest}" for p, digest in macro_rows.items()])
# Root is comparable before and after; production's akmods-user showrc is
# collected independently from its real prepared identity.
with (out / f"{prefix}-root-showrc.txt").open("w") as f:
    subprocess.run(["rpm", "--showrc"], stdout=f, check=True)

if prefix == "actual":
    before = dict(line.split("\t", 1) for line in
                  (out / "resolver-rpm-config-files.tsv").read_text().splitlines())
    changed = []
    for path in sorted(before.keys() | macro_rows.keys()):
        if before.get(path) == macro_rows.get(path):
            continue
        kind = "added" if path not in before else "removed" if path not in macro_rows else "changed"
        owner = "not-present"
        if path in macro_rows:
            result = subprocess.run(
                ["rpm", "-qf", "--qf", "%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\\n", path],
                text=True, capture_output=True,
            )
            owner = result.stdout.strip().replace("\n", ",") if result.returncode == 0 else "unowned"
        changed.append(f"{kind}\t{path}\t{owner}")
    write("rpm-config-changes.tsv", changed)
print(f"{prefix}: {len(keys)} public key files, {len(fingerprints)} key fingerprint mappings, "
      f"{len(macro_rows)} RPM configuration files")
