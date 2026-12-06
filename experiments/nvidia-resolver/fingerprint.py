"""Experimental early identity; never used to authorize production cache reuse."""
import hashlib
import json
import os
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2])
base = os.environ["KINOITE_BASE"]
if not re.fullmatch(r"quay\.io/fedora/fedora-kinoite@sha256:[0-9a-f]{64}", base):
    raise RuntimeError("Expected a pinned Kinoite base")

def sha(data):
    return hashlib.sha256(data).hexdigest()

def read_nonempty(path):
    data = path.read_bytes()
    if not data.strip():
        raise RuntimeError(f"Empty input: {path}")
    return data

def encode(identity):
    return (json.dumps(identity, sort_keys=True, separators=(",", ":")) + "\n").encode()

def key(identity):
    return sha(encode(identity))

# Deliberately conservative: hash the whole Containerfile and experiment
# implementation as well as the actual NVIDIA prep/build scripts and macro.
source_paths = [
    "Containerfile",
    "build_files/nvidia-prep.sh",
    "build_files/build.sh",
    "system_files/etc/rpm/macros.nvidia-open",
    "atomic-hat.der",
    "experiments/nvidia-resolver/resolve.sh",
    "experiments/nvidia-resolver/resolve-nvidia.py",
    "experiments/nvidia-resolver/snapshot.py",
    "experiments/nvidia-resolver/fingerprint.py",
]
observations = [
    "after-instrumentation.txt",
    "predicted-rpms.txt",
    "transaction.tsv",
    "resolver-repo-key-files.tsv",
    "resolver-repo-key-fingerprints.tsv",
    "resolver-repo-config-files.tsv",
    "resolver-rpm-config-files.tsv",
    "resolver-root-showrc.txt",
]

def build_identity(directory):
    transaction = read_nonempty(directory / "transaction.tsv").decode().splitlines()
    inbound = []
    for row in transaction:
        parts = row.split("\t")
        if len(parts) == 3:
            if not re.fullmatch(r"sha256:[0-9a-f]{64}", parts[2]):
                raise RuntimeError(f"Invalid selected RPM SHA-256: {row}")
            inbound.append(parts[1])
        elif len(parts) != 2:
            raise RuntimeError(f"Unexpected transaction record: {row}")
    if not inbound:
        raise RuntimeError("No selected RPM checksums")
    identity = {
        "schema": "experimental-early-nvidia-v1",
        "base-image": base,
    }
    identity.update({f"source:{p}": sha(read_nonempty(root / p)) for p in source_paths})
    identity.update({f"observed:{p}": sha(read_nonempty(directory / p)) for p in observations})
    return identity

first = build_identity(out)
second = build_identity(out / "repeat")
(out / "early-identity.json").write_bytes(encode(first))
(out / "repeat/early-identity.json").write_bytes(encode(second))
(out / "early-key.txt").write_text(key(first) + "\n")
(out / "repeat/early-key.txt").write_text(key(second) + "\n")
print("Experimental early identity components:")
for name, value in sorted(first.items()):
    print(f"{name}: {value}")
print(f"Experimental early key: {key(first)}")
print(f"Repeated experimental early key: {key(second)}")
if first != second:
    print("Unstable components:", ", ".join(k for k in first if first[k] != second[k]))
    raise RuntimeError("Independent resolutions produced different early identities")
print("PASS: repeated resolution produced identical experimental early identities")

# Synthetic sensitivity tests exercise canonical key construction only.
# They do not prove that real upstream changes reach every observed input.
for name, value in first.items():
    changed = dict(first)
    changed[name] = value + "-synthetic-change"
    if key(changed) == key(first):
        raise RuntimeError(f"Key did not change for {name}")
print(f"PASS: synthetic changes to all {len(first)} identity components change the early key")
