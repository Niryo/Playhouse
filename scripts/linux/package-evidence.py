#!/usr/bin/env python3
"""Collect native integration evidence separately from ARM64 release certification."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
ledger = root / "electron/parity/linux-amd64-runs.json"
modes = ("installed", "electron-installed", "update", "electron-update")


def require(condition, message):
    if not condition:
        sys.exit(message)


def contracts(directory):
    result = {}
    for path in (root / "scripts/linux" / directory).glob("test_*.sh"):
        markers = re.findall(r"^# case-contract: (.+)$", path.read_text(), re.M)
        require(len(markers) == 1 and markers[0].startswith(path.stem + " | "), str(path))
        result[path.stem] = markers[0]
    return result


def command(mode, output):
    return f"PLAYHOUSE_ALLOW_LINUX_TESTS=1 scripts/test-linux-remote.sh {mode} {output}"


def assertions(mode, source=root):
    directory = source / "scripts/linux"
    prefix = "electron-" if mode.startswith("electron-") else ""
    paths = [directory / f"test-{prefix}update-installation.sh"]
    if mode.endswith("installed"):
        paths.extend(sorted((directory / f"{prefix}installed-cases").glob("*.sh")))
    return hashlib.sha256(b"".join(p.read_bytes() for p in paths)).hexdigest()


def collect(mode, output, expected):
    digest = assertions(mode)
    require((output / "assertions").read_text().strip() == digest, f"Stale assertions in {output}")
    name, arch, revision, snapshot = (output / "revision").read_text().split()
    require((name, arch) == (mode, "amd64"), f"Wrong target in {output}")
    prefix = "Electron " if mode.startswith("electron-") else ""
    if mode.endswith("installed"):
        require(sorted(p.name for p in output.glob("test_*")) == expected, f"Incomplete {output}")
        for case in expected:
            directory = output / case
            require((directory / "result").read_text() == case + " passed\n", case)
            marker = f"{prefix}Linux installed 1/1: {case} passed."
            require((directory / "docker.log").read_text().splitlines().count(marker) == 1, case)
    else:
        require((output / "result").read_text() == mode + " passed\n", mode)
        log = (output / "docker.log").read_text()
        steps = re.findall("^" + prefix + r"Linux updater (\d)/4:", log, re.M)
        if prefix:
            require(log.splitlines().count("Electron Linux updater: 4/4 steps passed") == 1, mode)
        require(steps == expected, f"Incomplete {output}")
    return dict(command=command(mode, output), architecture=arch, revision=revision,
                assertionsSHA256=digest, snapshotSHA256=snapshot, artifacts=str(output), passed=expected, count=len(expected))


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--collect", type=Path, metavar="DIRECTORY", help="read fresh DIRECTORY/<mode> results")
parser.add_argument("--verify", nargs=2, metavar=("MODE", "OUTPUT"))
parser.add_argument("--digest", choices=modes)
args = parser.parse_args()
if args.digest:
    print(assertions(args.digest))
    sys.exit(0)
cases = sorted(contracts("installed-cases"))
require(contracts("installed-cases") == contracts("electron-installed-cases"), "Installed contracts differ")
registry = subprocess.check_output([sys.executable, root / "scripts/check-test-parity.py",
                                    "--list-linux-installed"], text=True).splitlines()
require(len(cases) >= 10 and cases == sorted(registry), "Missing installed contracts")
if args.verify:
    mode, output = args.verify
    selected = sys.stdin.read().splitlines() if mode.endswith("installed") else list("1234")
    require(mode in modes and selected, "Missing cases")
    print(collect(mode, Path(output), sorted(selected)))
    sys.exit(0)
runs = {} if args.collect else json.loads(ledger.read_text())
for mode in modes:
    expected = cases if mode.endswith("installed") else list("1234")
    if args.collect:
        runs[mode] = collect(mode, (args.collect / mode).resolve(), expected)
    row = runs.get(mode, {})
    output = row.get("artifacts")
    require(output and row == dict(command=command(mode, output), architecture="amd64",
            assertionsSHA256=assertions(mode), artifacts=output, revision=row.get("revision"), snapshotSHA256=row.get("snapshotSHA256"),
            passed=expected, count=len(expected)) and re.fullmatch("[0-9a-f]{40}", row["revision"])
            and re.fullmatch("[0-9a-f]{64}", row["snapshotSHA256"]), f"Invalid or missing {mode} evidence")
    print(f"{mode} amd64 {row['revision']} {len(expected)}/{len(expected)} {row['command']} {row['snapshotSHA256']}")
require(set(runs) == set(modes) and len({r["artifacts"] for r in runs.values()}) == 4, "Unexpected or reused results")
if args.collect:
    ledger.write_text(json.dumps(runs, indent=2) + "\n")
