"""What each suite of the Electron parity inventory tests, as fingerprints of the tree's files.

scripts/run-every-suite.py stores the fingerprints with every result, and
`scripts/check-electron-parity.py --ledger --fresh` reports results recorded before their inputs
last changed. A result has two: `inputs`, the product and shared test files the suite runs, and
`source`, the file its case is written in, so editing one spec only outdates that spec's cases.
"""

import hashlib
import subprocess
from fnmatch import fnmatch
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRIDGE = ["Playhouse/Core/*", "Playhouse/CLI/*", "Playhouse/Bridge/*", "Playhouse/Platform/*", "Playhouse/Package.swift",
          "scripts/fixtures/*", "scripts/build-bridge.sh", "scripts/write-scheduler-agent.py"]
NATIVE = BRIDGE + ["Playhouse/App/*", "Playhouse/Views/*", "Playhouse/Atoms/*", "Playhouse/UI/*", "Playhouse/Resources/*",
                   "Playhouse/Assets.xcassets/*", "Playhouse.xcodeproj/*", "Vendor/*"]
LINUX = ["Playhouse/LinuxApp/*", "Playhouse/LinuxNativeViews/*", "Vendor/*", "scripts/linux/*", "scripts/build-linux*"]
TART = ["scripts/test-ui-tart.sh", "scripts/test-ui.sh"]
ELECTRON = BRIDGE + ["electron/src/*", "electron/*.mjs", "electron/*.ts", "electron/*.mts", "electron/*.cjs", "electron/package.json",
                     "electron/pnpm-lock.yaml", "electron/tests/*"]
PRODUCT = {
    "ui-macos": NATIVE, "perf": NATIVE + LINUX + ELECTRON + TART, "ui-linux": NATIVE + LINUX, "installed-linux": NATIVE + LINUX,
    "screen-snapshots": NATIVE + LINUX, "atom-snapshots": NATIVE + LINUX, "linux-update-native": NATIVE + LINUX,
    "live": ELECTRON, "playwright": ELECTRON + TART,
    "electron-visual": ELECTRON + TART,
    "electron-wire": ELECTRON, "linux-update-electron": ELECTRON, "static-checks": NATIVE + LINUX + ELECTRON + TART + ["electron/parity/matrix.json", "electron/tests/*.spec.ts"], "swift-nav": [],
}
# The files whose text names the cases they hold; each case's own is its `source`.
CASE_FILES = ["scripts/bridge_test_cases/cases_*.py", "Playhouse/PlayhouseUITests/PlayhouseUITests+Cases*.swift",
              "Playhouse/LinuxUITests/Cases*.swift", "scripts/linux/installed-cases/test_*.sh", "electron/tests/*.spec.ts"]
# Suites recorded as whole steps have no case results to carry a `source`, so the case files they
# run count among their inputs.
STEP_CASE_FILES = {
    "live": ["electron/tests/live-providers.spec.ts"], "perf": ["electron/tests/conversation-benchmark.spec.ts"],
    "electron-visual": ["electron/tests/whole-screen-appearance.spec.ts"],
    "static-checks": CASE_FILES,
}
IGNORED = ["electron/node_modules/*", "electron/out/*", "*/__pycache__/*", "*.md"]


def matches(path, patterns):
    return any(fnmatch(path, pattern) for pattern in patterns)


def tree():
    listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT,
                            check=True, capture_output=True, text=True).stdout.split("\0")
    return sorted({path for path in listed if path and not matches(path, IGNORED) and (ROOT / path).is_file()})


def digest(paths):
    value = hashlib.sha256()
    for path in paths:
        value.update(path.encode() + b"\0" + hashlib.sha256((ROOT / path).read_bytes()).digest())
    return value.hexdigest()[:16]


class SuiteInputs:
    def __init__(self, matrix):
        self.suites = {suite["id"]: suite for suite in matrix["suites"]}
        self.files = tree()
        self.sources = {}

    def fingerprint(self, suite_id):
        """The product and shared test files the suite runs; case files with their own results count per case."""
        suite = self.suites[suite_id]
        patterns = PRODUCT.get(suite_id, BRIDGE) + suite.get("sources", []) + suite.get("entryPoints", [])
        own = STEP_CASE_FILES.get(suite_id, [])
        return digest(path for path in self.files
                      if matches(path, own) or matches(path, patterns) and not matches(path, CASE_FILES))

    def case_sources(self, suite_id):
        """Each case's file fingerprint, for a suite whose cases have files."""
        if suite_id not in self.sources:
            suite = self.suites[suite_id]
            patterns = suite.get("sources", []) + suite.get("entryPoints", [])
            if suite_id == "cli-linux":  # The same Python cases, run on Linux.
                patterns = self.suites["cli-macos"]["sources"]
            if suite_id == "linux-update-electron":
                patterns = []
            found = {}
            for path in self.files:
                if not matches(path, CASE_FILES) or not matches(path.replace("electron/tests/", "electron/tests//"), patterns) \
                        and not matches(path, patterns):
                    continue
                text, value = (ROOT / path).read_text(encoding="utf-8"), digest([path])
                for line in text.splitlines():
                    if "case-contract: " in line:
                        found[line.split("case-contract: ", 1)[1].split(" |", 1)[0].strip()] = value
                if path.endswith(".sh"):
                    found[Path(path).stem] = value
            self.sources[suite_id] = found
        return self.sources[suite_id]


def stale(record, suite_id, inputs):
    """The results of one suite's platform record that no longer describe this tree."""
    current = inputs.fingerprint(suite_id)
    cases = record.get("cases", {})
    if any("runAt" in case for case in cases.values()):
        sources = inputs.case_sources(suite_id)
        return sorted(name for name, case in cases.items()
                      if case.get("inputs") != current or case.get("source") != sources.get(name))
    return sorted(run["label"] for run in record.get("runs", []) if run.get("inputs") != current)
