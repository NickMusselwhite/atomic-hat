"""Experimental metadata-only solver; never installs or downloads RPM payloads."""
import collections
import pathlib
import subprocess
import sys

import libdnf5
import libdnf5.transaction as txn

out = pathlib.Path(sys.argv[1])
rpm_format = "%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\\n"

def inventory():
    return collections.Counter(subprocess.check_output(
        ["rpm", "-qa", "--qf", rpm_format], text=True
    ).splitlines())

def nevra(pkg):
    return (f"{pkg.get_name()}-{pkg.get_epoch() or '0'}:"
            f"{pkg.get_version()}-{pkg.get_release()}.{pkg.get_arch()}")

def write_inventory(name, counts):
    (out / name).write_text("".join(f"{p}\n" for p in sorted(counts.elements())))

kernel = subprocess.check_output(
    ["rpm", "-q", "kernel-core", "--qf", "%{VERSION}-%{RELEASE}.%{ARCH}\\n"],
    text=True,
).splitlines()
if len(kernel) != 1:
    raise RuntimeError("Expected one kernel-core")
before = inventory()
base = libdnf5.base.Base()
base.load_config()
base.get_config().install_weak_deps = False
base.setup()
repos = base.get_repo_sack()
repos.create_repos_from_system_configuration()
repos.load_repos()

# Hypothesis only: a single solve might match the current two transactions.
# The second production transaction excludes kernel*, unlike this combined
# solve. Do not infer equivalence until the actual inventory is compared.
goal = libdnf5.base.Goal(base)
for spec in [
    f"kernel-devel-{kernel[0]}", f"kernel-devel-matched-{kernel[0]}",
    "gcc", "make", "elfutils-libelf-devel", "rpm-build", "redhat-rpm-config",
    "akmods", "kmodtool", "pciutils", "dwarves", "util-linux", "openssl",
    "mokutil", "akmod-nvidia",
]:
    goal.add_rpm_install(spec)
transaction = goal.resolve()
if transaction.get_problems() != libdnf5.base.GoalProblem_NO_PROBLEM:
    raise RuntimeError("\n".join(transaction.get_resolve_logs_as_strings()))

incoming = collections.Counter()
outgoing = collections.Counter()
records = []
download_bytes = 0
for item in transaction.get_transaction_packages():
    pkg = item.get_package()
    action = item.get_action()
    name = nevra(pkg)
    action_name = txn.transaction_item_action_to_string(action)
    if txn.transaction_item_action_is_inbound(action):
        incoming[name] += 1
        checksum = pkg.get_checksum()
        records.append(f"{action_name}\t{name}\t{checksum.get_type_str()}:{checksum.get_checksum()}")
        download_bytes += pkg.get_download_size()
    elif txn.transaction_item_action_is_outbound(action):
        outgoing[name] += 1
        records.append(f"{action_name}\t{name}")
    elif action == txn.TransactionItemAction_REASON_CHANGE:
        records.append(f"{action_name}\t{name}")
    else:
        raise RuntimeError(f"Unhandled transaction action: {action_name}")
if outgoing - before:
    raise RuntimeError(f"Outgoing RPMs not in initial inventory: {outgoing - before}")
predicted = before - outgoing + incoming
write_inventory("predicted-rpms.txt", predicted)
(out / "transaction.tsv").write_text("\n".join(sorted(records)) + "\n")
if inventory() != before:
    raise RuntimeError("RPM inventory changed during metadata-only resolution")
print(f"Metadata-only resolve: {sum(incoming.values())} inbound, "
      f"{sum(outgoing.values())} outbound, {sum(predicted.values())} predicted RPMs")
print(f"Estimated selected RPM payload bytes (not downloaded): {download_bytes}")
print("PASS: RPM inventory unchanged during resolution")
