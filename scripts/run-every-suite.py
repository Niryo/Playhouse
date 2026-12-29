#!/usr/bin/env python3
"""Run every test suite in the Electron parity inventory and record each run in the ledger.

The suites are the ones electron/parity/matrix.json lists. For each it runs the suite's real
runners on every platform the suite covers, then records in electron/parity/suite-runs.json the
exact commands, the revision, whether the tree had local changes and a fingerprint of the files
the suite tests (scripts/suite_inputs.py), start and finish times,
the expected, executed, passed, failed, skipped and unavailable counts, per-case results for the
case-based suites, and where the logs and artifacts are. scripts/check-electron-parity.py
--ledger (and CI) fails unless every suite has a passing record that ran everything it should.

    scripts/run-every-suite.py                                # every suite, in inventory order
    scripts/run-every-suite.py --suite playwright --platform macOS
    scripts/run-every-suite.py --suite ui-linux --batch 3/40  # the third of 40 case batches
    scripts/run-every-suite.py --suite playwright --case test_x   # focused rerun, merged per case
    scripts/run-every-suite.py --suite live --step "Live UI"      # some steps of a suite without cases
    scripts/run-every-suite.py --list                         # the commands each suite runs

Case results merge into the suite's record, so a suite whose run must be split (the remote
Linux runner stops a run after 45 minutes) is recorded from several invocations; the ledger is
locked while a record is merged. A run never counts as passed when it skipped a case, ran fewer
cases than it should, or could not run: Linux suites record `unavailable` unless
PLAYHOUSE_ALLOW_LINUX_TESTS=1, which only the user's explicit request authorizes (AGENTS.md).
"""

import argparse
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from contextlib import contextmanager
from pathlib import Path

from suite_inputs import SuiteInputs

ROOT = Path(__file__).resolve().parent.parent
MATRIX = ROOT / "electron/parity/matrix.json"
CONTRACT = ROOT / "Playhouse/BridgeTests/BridgeTestContracts.json"
LINUX_PORT = ROOT / "Playhouse/BridgeTests/LinuxPortCases.json"
DEFAULT_LEDGER = ROOT / "electron/parity/suite-runs.json"
LOGS = Path(os.environ.get("PLAYHOUSE_SUITE_LOGS", "/tmp/playhouse-suite-runs"))
TART = {"PLAYHOUSE_UI_LOCK_TIMEOUT_SECONDS": os.environ.get("PLAYHOUSE_UI_LOCK_TIMEOUT_SECONDS", "7200"),
        "PLAYHOUSE_UI_SCREEN_WIDTH": "1920", "PLAYHOUSE_UI_SCREEN_HEIGHT": "1200"}
LINUX = {"PLAYHOUSE_ALLOW_LINUX_TESTS": "1"}
# The live suite's real provider turns are opt-in (they use the signed-in accounts and tokens).
LIVE = {"PLAYHOUSE_RUN_LIVE_INTEGRATION": "1"}
LINUX_PAUSED = ("Linux testing is paused (AGENTS.md, \"Linux tests are paused\"); set PLAYHOUSE_ALLOW_LINUX_TESTS=1 "
                "only on the user's explicit request.")


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True).stdout.strip()


def contract_ids():
    return [case["id"] for case in json.loads(CONTRACT.read_text(encoding="utf-8"))]


def linux_port():
    return json.loads(LINUX_PORT.read_text(encoding="utf-8"))


def check_scripts():
    # check-transcript-performance.py times the original app in the VM, so it runs with `perf`.
    return sorted(str(path.relative_to(ROOT)) for path in ROOT.glob("scripts/check-*.py")
                  if path.name != "check-transcript-performance.py")


def unit_files():
    return sorted(ROOT.glob("scripts/unit/*.swift"))


def wire_tests():
    count = 0
    for name in ("bridge.test.mjs", "window.test.mjs", "profile.test.mjs"):
        source = (ROOT / "electron" / name).read_text(encoding="utf-8")
        # The bridge's rejection tables register one test per row. Count the
        # declarations independently of TAP so a missing run cannot certify itself.
        count += len(re.findall(r"^test\(", source, re.M))
        for table in re.findall(r"^for \(const \[name,[^\n]+ of \[\n(.*?)^\]\) \{\n  test\(", source, re.M | re.S):
            count += len(re.findall(r"^  \[", table, re.M))
    return count


def installed_cases():
    return sorted(path.stem for path in ROOT.glob("scripts/linux/installed-cases/test_*.sh"))


def linux_counterparts():
    matrix = json.loads(MATRIX.read_text(encoding="utf-8"))
    return sorted(case for case, entry in matrix["cases"].items() if entry.get("linuxCounterpart"))


def electron_linux_cases():
    """Every shared case the Electron suite runs on Linux. The update cases install macOS
    bundles; on Linux the installed .deb's update is the linux-update-electron suite."""
    matrix = json.loads(MATRIX.read_text(encoding="utf-8"))
    return [case for case in contract_ids() if not matrix["cases"].get(case, {}).get("linuxCounterpart")]


# ---------------------------------------------------------------------------------------------
# Result parsers: each returns {case: {"status": passed|failed|skipped}} from a run.


def tart_artifacts(log):
    match = re.findall(r"Tart UI run artifacts: (\S.*)$", log, re.M)
    return match[-1].strip() if match else None


def parse_unittest(log):
    cases = {}
    for name, outcome in re.findall(r"^(test_\w+) \([^)]*\)[^\n]*?\.\.\. (ok|FAIL|ERROR|skipped[^\n]*)$", log, re.M):
        cases[name] = {"status": {"ok": "passed", "FAIL": "failed", "ERROR": "failed"}.get(outcome, "skipped")}
    return cases


def parse_xcresult(artifacts):
    cases = {}
    for bundle in sorted(Path(artifacts).rglob("*.xcresult")) if artifacts else []:
        result = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle)],
                                capture_output=True, text=True)
        if result.returncode:
            continue

        def walk(node):
            if node.get("nodeType") == "Test Case":
                name = re.sub(r"\(\)$", "", node.get("name", ""))
                cases[name] = {"status": {"Passed": "passed", "Skipped": "skipped"}.get(node.get("result"), "failed")}
            for child in node.get("children", []):
                walk(child)
        for node in json.loads(result.stdout).get("testNodes", []):
            walk(node)
    return cases


def parse_playwright(results):
    cases = {}
    if not results or not Path(results).is_file():
        return cases

    def walk(suite):
        for spec in suite.get("specs", []):
            for test in spec.get("tests", []):
                outcome = {"expected": "passed", "skipped": "skipped"}.get(test.get("status"), "failed")
                cases[spec["title"]] = {"status": outcome, "file": spec.get("file"),
                                        "durationMs": sum(result.get("duration", 0) for result in test.get("results", []))}
        for child in suite.get("suites", []):
            walk(child)
    for suite in json.loads(Path(results).read_text(encoding="utf-8")).get("suites", []):
        walk(suite)
    return cases


def parse_linux_ui(log):
    """test-visible.sh prints `Linux UI N/M: case` before each case and `Linux UI FAILED …: case`."""
    cases = {}
    for name in re.findall(r"^Linux UI \d+/\d+: (test_\w+)$", log, re.M):
        cases[name] = {"status": "passed"}
    for name in re.findall(r"^Linux UI FAILED[^:]*: (test_\w+)$", log, re.M):
        cases[name] = {"status": "failed"}
    if not re.search(r"^Linux UI suite: total=", log, re.M):
        # A run cut short (the runner's 45-minute limit) leaves its last case unfinished.
        started = re.findall(r"^Linux UI \d+/\d+: (test_\w+)$", log, re.M)
        if started:
            cases[started[-1]] = {"status": "failed", "reason": "the run ended before the case finished"}
    return cases


def parse_installed(log, exit_status):
    """test-linux-installed.sh runs its cases in order and stops at the first failure; each prints
    `Linux installed 1/1: <case>` as it starts."""
    started = re.findall(r"^Linux installed \d+/\d+: (test_\w+)$", log, re.M)
    cases = {name: {"status": "passed"} for name in started}
    if started and exit_status != 0:
        cases[started[-1]] = {"status": "failed"}
    return cases


def parse_electron_installed(log):
    cases = {}
    for outcome, name in re.findall(r"^Electron installed case (passed|FAILED): (test_\w+)$", log, re.M):
        cases[name] = {"status": "passed" if outcome == "passed" else "failed"}
    return cases


def parse_compare(log):
    fixtures = {}
    for name, status in re.findall(r"^([\w:.-]+): (passed|failed|advisory|pass|fail)\b", log, re.M):
        fixtures[name] = {"status": "passed" if status in ("passed", "pass", "advisory") else "failed"}
    return fixtures


def run_detail(log):
    """A runner's own summary line, kept with the record."""
    patterns = [r"^Bridge suite: .*$", r"^\s*Executed \d+ tests?, with \d+ failures?.*$", r"^# (?:tests|pass|fail) \d+$",
                r"^Linux UI suite: .*$", r"^Live integration passed .*$", r"^Scripted OpenCode suite passed .*$",
                r"^Electron fixtures compared: .*$", r"^\s*\d+ (?:passed|failed|skipped|flaky)\b.*$", r"^Ran \d+ tests? in .*$"]
    found = []
    for pattern in patterns:
        found += [line.strip() for line in re.findall(pattern, log, re.M)]
    return found[-6:]


# ---------------------------------------------------------------------------------------------
# Suite runners.


class Step:
    def __init__(self, label, argv, platform="macOS", env=None, cwd=ROOT, linux=False, output=None, parse=None,
                 shell=False, proof=None):
        """proof is a line (a regular expression) the log must hold for a run to count as passed,
        for suites judged by their exit status: a run that found no tests can exit 0 too."""
        self.label, self.argv, self.platform, self.env, self.cwd = label, argv, platform, env or {}, cwd
        self.linux, self.output, self.parse, self.shell, self.proof = linux, output, parse, shell, proof

    def command(self):
        env = {key: value for key, value in self.env.items()}
        prefix = " ".join(f"{key}={value}" for key, value in env.items())
        where = "" if self.cwd == ROOT else f"cd {Path(self.cwd).relative_to(ROOT)} && "
        body = self.argv[-1] if self.shell else " ".join(self.argv)
        return (where + (prefix + " " if prefix else "") + body).strip()


def xctest_proof(count=None):
    """XCTest's summary of a run without failures or skips, of `count` tests or of any but none."""
    return rf"^\s*Executed {count or r'[1-9][0-9]*'} tests?, with 0 failures"


def cases_arguments(selected):
    return [argument for case in selected for argument in ("--case", case)]


def fresh(name):
    return LOGS / f"{name}-{stamp()}"


def runner(suite_id, selected, platforms, atoms=False):
    """(steps, {platform: expected case set or None}) for one suite."""
    contract = contract_ids()
    want = lambda platform: not platforms or platform in platforms  # noqa: E731
    steps, expected = [], {}

    def add(step, cases=None):
        if want(step.platform):
            steps.append(step)
            expected[step.platform] = cases

    if suite_id == "cli-macos":
        add(Step("CLI/XPC bridge suite", ["scripts/test-e2e.sh", *cases_arguments(selected)], parse="unittest"), set(contract))
    elif suite_id == "unit":
        # test-e2e.sh compiles and runs every unit check before the bridge cases.
        add(Step("Script unit checks (inside test-e2e.sh)", ["scripts/test-e2e.sh", "--case", contract[0]], parse="unit"))
    elif suite_id == "ui-macos":
        add(Step("macOS XCUITest suite in Tart", ["scripts/test-ui-tart.sh", *cases_arguments(selected)], env=TART,
                 parse="xcresult"), set(contract))
    elif suite_id == "playwright":
        add(Step("Electron Playwright suite in Tart", ["scripts/test-ui-tart.sh", "--electron", *(["--atoms"] if atoms else []), *cases_arguments(selected)],
                 env=TART, parse="playwright-tart"), set(contract))
        output = fresh("linux-electron")
        linux_cases = set(electron_linux_cases())
        linux_selected = [case for case in selected if case in linux_cases]
        if not selected or linux_selected:
            add(Step("Electron Playwright suite on the Linux runner",
                 ["scripts/test-linux-remote.sh", "electron", str(output), *cases_arguments(linux_selected)], platform="Linux",
                     env=LINUX, linux=True, output=output, parse="playwright-linux"), linux_cases)
    elif suite_id == "electron-visual":
        add(Step("Electron screen fixtures (whole-screen case) in Tart",
                 ["scripts/test-ui-tart.sh", "--electron", "--case", "test_whole_screen_appearance"], env=TART, parse="compare"))
        add(Step("Electron atom fixtures in Tart", ["scripts/test-ui-tart.sh", "--electron", "--atoms"], env=TART,
                 parse="compare"))
        output = fresh("linux-electron-visual")
        add(Step("Electron screen and atom fixtures on the Linux runner",
                 ["scripts/test-linux-remote.sh", "electron", str(output), "--atoms", "--case", "test_whole_screen_appearance"],
                 platform="Linux", env=LINUX, linux=True, output=output, parse="compare"))
    elif suite_id == "electron-wire":
        add(Step("Electron wire and unit tests", ["pnpm", "test:wire"], cwd=ROOT / "electron", parse="node"))
    elif suite_id == "static-checks":
        for path in check_scripts():
            if path == "scripts/check-app-launch-contract.py":
                # This case supplies the built app, checkout and isolated data directory.
                add(Step(path, ["scripts/test-e2e.sh", "--case", "test_app_override_rejects_incompatible_bundles"]))
            else:
                add(Step(f"Static check {path}", ["python3", path]))
    elif suite_id == "swift-nav":
        add(Step("swift-nav smoke tests", ["python3", "scripts/test-swift-nav.py"]))
    elif suite_id == "core":
        add(Step("Swift Core tests (macOS)", ["swift", "test", "--package-path", "Playhouse", "--filter", "PlayhouseCoreTests"],
                 proof=xctest_proof()))
        add(Step("Swift Core tests (Linux runner)", ["scripts/test-linux-remote.sh", "core"], platform="Linux", env=LINUX,
                 linux=True, proof=xctest_proof()))
    elif suite_id == "live":
        # The provider turns through the CLI, then the Electron window's live cases. The original
        # app's own live UI cases stay available through scripts/test-live-integration.sh.
        for provider in ("all", "opencode"):
            add(Step(f"Live provider integration ({provider})",
                     ["scripts/test-live-integration.sh", "--provider", provider, "--skip-ui"], env=LIVE,
                     proof=r"^Live integration passed for .* \([1-9][0-9]* scenarios\)"))
        for provider, count in (("claude", 2), ("codex", 3)):
            # The Electron window needs this Mac's signed-in provider, so without the user's
            # request (PLAYHOUSE_LIVE_UI_ON_HOST=1) the runner refuses and the step fails.
            add(Step(f"Live Electron UI cases with {provider}", ["scripts/test-electron-live.sh", "--provider", provider],
                     env=LIVE, proof=rf"^\s*{count} passed \("))
    elif suite_id == "opencode-scripted":
        add(Step("Scripted OpenCode suite", ["scripts/test-opencode-scripted.sh"],
                 proof=r"^Scripted OpenCode suite passed \([1-9][0-9]* scenarios\)"))
    elif suite_id == "perf":
        add(Step("Native macOS performance harness in Tart", ["scripts/perf/run-macos-tart.sh"], env=TART))
        add(Step("Native transcript benchmark", ["scripts/test-ui-tart.sh", "--transcript-benchmark"], env=TART))
        add(Step("Native transcript latency budgets", ["scripts/test-ui-tart.sh", "--transcript-check"], env=TART))
        add(Step("Electron long-conversation benchmark in Tart",
                 ["scripts/test-ui-tart.sh", "--electron", "--case", "bench_conversation_long_history"], env=TART))
        output = fresh("linux-perf")
        add(Step("Linux performance fixtures", ["scripts/test-linux-remote.sh", "perf", str(output)], platform="Linux",
                 env=LINUX, linux=True, output=output))
    elif suite_id == "cli-linux":
        cases = selected or linux_port().get("cli", [])
        add(Step("Linux bridge suite on the runner", ["scripts/test-linux-remote.sh", "bridge", *cases_arguments(cases)],
                 platform="Linux", env=LINUX, linux=True, parse="unittest"), set(linux_port().get("cli", [])))
    elif suite_id == "ui-linux":
        cases = selected or linux_port().get("ui", [])
        output = fresh("linux-ui")
        add(Step("Linux GTK UI suite on the runner", ["scripts/test-linux-remote.sh", "ui", str(output), *cases_arguments(cases)],
                 platform="Linux", env=LINUX, linux=True, output=output, parse="linux-ui"), set(linux_port().get("ui", [])))
    elif suite_id == "installed-linux":
        output = fresh("linux-installed")
        add(Step("Installed package cases in arm64 Docker", ["scripts/test-linux-installed.sh", str(output), *cases_arguments(selected)],
                 platform="Linux", env=LINUX, linux=True, output=output, parse="installed"), set(installed_cases()))
    elif suite_id == "screen-snapshots":
        output = fresh("linux-screens")
        add(Step("GTK screen comparison on the runner", ["scripts/test-linux-remote.sh", "screens", str(output)],
                 platform="Linux", env=LINUX, linux=True, output=output))
    elif suite_id == "atom-snapshots":
        output = fresh("linux-atoms")
        add(Step("GTK atom snapshots on the runner", ["scripts/test-linux-remote.sh", "atoms", str(output)],
                 platform="Linux", env=LINUX, linux=True, output=output))
    elif suite_id == "linux-update-native":
        output = fresh("linux-update-native")
        script = (f"set -euo pipefail; fixtures=$(mktemp -d /tmp/playhouse-update-fixtures.XXXXXX); "
                  f"trap 'rm -rf -- \"$fixtures\"' EXIT; bash scripts/build-linux-update-fixtures.sh \"$fixtures\"; "
                  f"bash scripts/test-linux-update-docker.sh \"$fixtures\" {output}")
        add(Step("Native package update in arm64 Docker", ["bash", "-c", script], platform="Linux", env=LINUX, linux=True,
                 output=output, shell=True))
    elif suite_id == "linux-update-electron":
        output = fresh("linux-update-electron")
        script = (f"set -euo pipefail; fixtures=$(mktemp -d /tmp/playhouse-update-fixtures.XXXXXX); "
                  f"trap 'rm -rf -- \"$fixtures\"' EXIT; bash scripts/build-linux-update-fixtures.sh --electron \"$fixtures\"; "
                  f"bash scripts/test-linux-electron-update-docker.sh \"$fixtures\" {output} {' '.join(cases_arguments(selected))}")
        add(Step("Electron package update in arm64 Docker", ["bash", "-c", script], platform="Linux", env=LINUX, linux=True,
                 output=output, shell=True, parse="electron-installed"), set(linux_counterparts()))
    else:
        raise SystemExit(f"No runner for suite {suite_id}; add one to scripts/run-every-suite.py.")
    return steps, expected


def run_step(suite_id, index, step):
    LOGS.mkdir(parents=True, exist_ok=True)
    log_path = LOGS / f"{suite_id}-{step.platform}-{index}-{stamp()}.log"
    record = {"label": step.label, "platform": step.platform, "command": step.command(), "log": str(log_path),
              "startedAt": now()}
    if step.linux and os.environ.get("PLAYHOUSE_ALLOW_LINUX_TESTS") != "1":
        record.update(finishedAt=now(), exitStatus=None, status="unavailable", reason=LINUX_PAUSED)
        log_path.write_text(LINUX_PAUSED + "\n", encoding="utf-8")
        return record, {}
    print(f"[{suite_id}] {step.command()}  (log {log_path})", flush=True)
    # Taken before the run, so files edited during it leave the result outdated.
    inputs = SuiteInputs(json.loads(MATRIX.read_text(encoding="utf-8")))
    record["inputs"], sources = inputs.fingerprint(suite_id), inputs.case_sources(suite_id)
    started = time.monotonic()
    with log_path.open("w", encoding="utf-8") as handle:
        process = subprocess.run(step.argv, cwd=step.cwd, env={**os.environ, **step.env}, stdout=handle,
                                 stderr=subprocess.STDOUT, text=True)
    log = log_path.read_text(encoding="utf-8", errors="replace")
    record.update(finishedAt=now(), durationSeconds=round(time.monotonic() - started), exitStatus=process.returncode,
                  status="passed" if process.returncode == 0 else "failed")
    artifacts = tart_artifacts(log) or (str(step.output) if step.output else None)
    if artifacts:
        record["artifacts"] = artifacts
    if step.proof and record["status"] == "passed":
        # A run with skipped tests fails too: its last summary says so instead.
        if not re.search(step.proof, log, re.M) or re.search(r"^\s*Executed \d+ tests?, with [1-9]\d* tests? skipped", log, re.M):
            record.update(status="failed", reason="The runner exited 0, but its log doesn't show the tests running without skips.")
    detail = run_detail(log)
    if detail:
        record["summary"] = detail
    cases = {}
    if step.parse == "unittest":
        cases = parse_unittest(log)
    elif step.parse == "xcresult":
        cases = parse_xcresult(record.get("artifacts"))
    elif step.parse == "playwright-tart":
        cases = parse_playwright(Path(record.get("artifacts") or "/nonexistent") / "electron" / "results.json")
    elif step.parse == "playwright-linux":
        found = list(Path(step.output).rglob("results.json")) if step.output and Path(step.output).exists() else []
        cases = parse_playwright(found[0] if found else None)
    elif step.parse == "linux-ui":
        cases = parse_linux_ui(log)
    elif step.parse == "installed":
        cases = parse_installed(log, process.returncode)
    elif step.parse == "electron-installed":
        cases = parse_electron_installed(log)
    elif step.parse == "compare":
        record["fixtures"] = parse_compare(log)
    elif step.parse == "node":
        values = {key: int(value) for key, value in re.findall(r"^# (tests|pass|fail|skipped|todo|cancelled) (\d+)$", log, re.M)}
        record["tests"] = values
    elif step.parse == "unit":
        # report_phase prints the phase it leaves: "phase=cases" means every unit check, run just
        # before the bridge cases, passed.
        record["unitChecksPassed"] = "E2E phase=cases" in log
    revision = git("rev-parse", "HEAD")
    for name, result in cases.items():
        result.update(revision=revision, runAt=record["finishedAt"], log=str(log_path), inputs=record["inputs"], source=sources.get(name))
    return record, cases


def platform_record(suite_id, platform, runs, cases, expected, step_count=None):
    """step_count is how many steps the suite has on this platform; a run of some of them
    (--step) leaves the others' earlier records, and a step never recorded counts as missing."""
    step_count = len(runs) if step_count is None else step_count
    counts = {"expected": 0, "executed": 0, "passed": 0, "failed": 0, "skipped": 0, "unavailable": 0}
    latest = runs[-1:] if expected is not None else runs
    counts["unavailable"] = sum(run["status"] == "unavailable" for run in latest)
    if expected is not None:
        relevant = {name: result for name, result in cases.items() if name in expected}
        counts["expected"] = len(expected)
        counts["executed"] = sum(result["status"] != "skipped" for result in relevant.values())
        counts["passed"] = sum(result["status"] == "passed" for result in relevant.values())
        counts["failed"] = sum(result["status"] == "failed" for result in relevant.values())
        counts["skipped"] = sum(result["status"] == "skipped" for result in relevant.values())
        if latest and latest[-1]["status"] == "failed" and not counts["failed"]:
            counts["failed"] += 1  # the runner itself failed
    elif suite_id == "static-checks":
        counts.update(expected=len(check_scripts()), executed=sum(run["status"] != "unavailable" for run in runs),
                      passed=sum(run["status"] == "passed" for run in runs))
        counts["failed"] = counts["executed"] - counts["passed"]
    elif suite_id == "electron-wire":
        tests = runs[-1].get("tests", {}) if runs else {}
        counts.update(expected=wire_tests(), executed=tests.get("tests", 0) - tests.get("skipped", 0) - tests.get("todo", 0),
                      passed=tests.get("pass", 0), skipped=tests.get("skipped", 0) + tests.get("todo", 0),
                      failed=tests.get("fail", 0) + tests.get("cancelled", 0) + (runs[-1]["status"] == "failed" and not tests))
    elif suite_id == "unit":
        reached = bool(runs) and runs[-1].get("unitChecksPassed")
        counts.update(expected=len(unit_files()), executed=len(unit_files()) if reached else 0,
                      passed=len(unit_files()) if reached else 0, failed=0 if reached else 1)
    elif suite_id == "electron-visual":
        fixtures = {}
        for run in runs:
            fixtures.update(run.get("fixtures", {}))
        counts.update(expected=step_count, executed=sum(run["status"] != "unavailable" for run in runs),
                      passed=sum(run["status"] == "passed" for run in runs))
        counts["failed"] = counts["executed"] - counts["passed"]
        cases = fixtures
    else:
        counts.update(expected=step_count, executed=sum(run["status"] != "unavailable" for run in runs),
                      passed=sum(run["status"] == "passed" for run in runs))
        counts["failed"] = counts["executed"] - counts["passed"]
    if counts["unavailable"]:
        status = "unavailable"
    elif counts["failed"] or counts["skipped"] or counts["executed"] != counts["expected"] or counts["executed"] == 0:
        status = "failed"
    else:
        status = "passed"
    record = {"status": status, "counts": counts, "runs": runs}
    reasons = sorted({run["reason"] for run in runs if run.get("reason")})
    if reasons:
        record["reason"] = " ".join(reasons)
    if cases:
        record["cases"] = dict(sorted(cases.items()))
    return record


@contextmanager
def locked(path):
    lock = path.with_suffix(path.suffix + ".lock")
    with open(lock, "w") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle, fcntl.LOCK_UN)


def merge(ledger_path, suite_id, inventory, expected, new_runs, new_cases, selected, labels):
    with locked(ledger_path):
        ledger = json.loads(ledger_path.read_text(encoding="utf-8")) if ledger_path.is_file() else {"version": 1, "suites": {}}
        suite = ledger["suites"].get(suite_id, {})
        platforms = dict(suite.get("platforms", {}))
        for platform, runs in new_runs.items():
            previous = platforms.get(platform, {})
            case_based = expected.get(platform) is not None
            if case_based and selected:
                cases = {name: case for name, case in previous.get("cases", {}).items() if name not in selected}
                cases.update(new_cases.get(platform, {}))
                runs = previous.get("runs", []) + runs
            else:
                cases = new_cases.get(platform, {})
            if not case_based:
                # Steps this invocation left out (--step) keep their last record, in the suite's order.
                recorded = {run["label"]: run for run in [*previous.get("runs", []), *runs]}
                runs = [recorded[label] for label in labels[platform] if label in recorded]
            platforms[platform] = platform_record(suite_id, platform, runs, cases, expected.get(platform), len(labels[platform]))
        totals = {key: sum(record["counts"].get(key, 0) for record in platforms.values())
                  for key in ("expected", "executed", "passed", "failed", "skipped", "unavailable")}
        statuses = [record["status"] for record in platforms.values()]
        status = "failed" if "failed" in statuses else "unavailable" if "unavailable" in statuses else "passed"
        runs = [run for record in platforms.values() for run in record["runs"]]
        ledger["suites"][suite_id] = {
            "command": " ; ".join(dict.fromkeys(run["command"] for run in runs)),
            "revision": git("rev-parse", "HEAD"),
            "dirty": bool(git("status", "--porcelain")),
            "startedAt": min(run["startedAt"] for run in runs),
            "finishedAt": max(run.get("finishedAt", run["startedAt"]) for run in runs),
            "status": status,
            "counts": totals,
            "artifacts": sorted({run.get("artifacts") or run["log"] for run in runs}),
            "platforms": platforms,
        }
        ledger["updatedAt"] = now()
        ledger["suites"] = {key: ledger["suites"][key] for key in inventory if key in ledger["suites"]}
        ledger_path.write_text(json.dumps(ledger, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        return ledger["suites"][suite_id]


def chosen_steps(steps, texts):
    return [step for step in steps if not texts or any(text in step.label for text in texts)]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--suite", action="append", default=[], help="Run only this suite (repeatable).")
    parser.add_argument("--platform", action="append", default=[], choices=["macOS", "Linux"],
                        help="Run only this platform's steps (repeatable).")
    parser.add_argument("--case", action="append", default=[], help="Run only these cases of a case-based suite.")
    parser.add_argument("--step", action="append", default=[], metavar="TEXT",
                        help="Run only the steps whose label contains TEXT, of one suite without cases (repeatable).")
    parser.add_argument("--batch", help="K/N: run the K-th of N equal case batches of one case-based suite.")
    parser.add_argument("--ledger", type=Path, default=DEFAULT_LEDGER)
    parser.add_argument("--list", action="store_true", help="Print each suite's commands without running them.")
    parser.add_argument("--atoms", action="store_true", help="Also capture atom fixtures in the focused macOS Playwright run.")
    args = parser.parse_args()
    if args.atoms and (args.suite != ["playwright"] or args.platform != ["macOS"] or not args.case):
        parser.error("--atoms requires --suite playwright --platform macOS and at least one --case.")
    matrix = json.loads(MATRIX.read_text(encoding="utf-8"))
    inventory = [suite["id"] for suite in matrix["suites"]]
    unknown = sorted(set(args.suite) - set(inventory))
    if unknown:
        raise SystemExit(f"Unknown suites: {', '.join(unknown)}; the inventory has {', '.join(inventory)}.")
    if (args.case or args.batch) and len(args.suite) != 1:
        raise SystemExit("Use --case or --batch with exactly one --suite.")
    if args.step and (len(args.suite) != 1 or args.case or args.batch):
        raise SystemExit("Use --step with exactly one --suite and no --case or --batch.")
    selected = list(args.case)
    if args.batch:
        index, total = (int(value) for value in args.batch.split("/"))
        if not 1 <= index <= total:
            parser.error("Batch index must be between one and the batch count.")
        _, expected = runner(args.suite[0], [], args.platform)
        universe = sorted(set().union(*[cases for cases in expected.values() if cases]))
        if not universe:
            raise SystemExit(f"{args.suite[0]} is not case-based.")
        size = -(-len(universe) // total)
        selected = universe[(index - 1) * size:index * size]
        if not selected:
            raise SystemExit(f"Batch {args.batch} is empty.")
    # A suite the matrix marks notRequired runs only when named.
    chosen = args.suite or [suite["id"] for suite in matrix["suites"] if not suite.get("notRequired")]
    if args.case and args.batch:
        parser.error("Select individual cases or one batch.")
    if len(set(selected)) != len(selected):
        parser.error("Duplicate case selection.")
    for suite_id in args.suite:
        steps, expected = runner(suite_id, selected, args.platform, args.atoms)
        if not steps or set(args.platform) - set(expected):
            parser.error(f"{suite_id} cannot run on the requested platform.")
        universe = set().union(*(ids for ids in expected.values() if ids is not None))
        if set(selected) - universe:
            parser.error(f"Unknown cases for {suite_id}: {sorted(set(selected) - universe)}")
        if args.step:
            if any(ids is not None for ids in expected.values()):
                parser.error(f"{suite_id} is case-based; use --case.")
            missing = [text for text in args.step if not any(text in step.label for step in steps)]
            if missing:
                parser.error(f"No step of {suite_id} contains {missing}: {[step.label for step in steps]}")
    if args.list:
        for suite_id in chosen:
            steps, _ = runner(suite_id, selected, args.platform, args.atoms)
            for step in chosen_steps(steps, args.step):
                print(f"{suite_id:22} {step.platform:6} {step.command()}")
        return 0
    failed = []
    for suite_id in chosen:
        steps, expected = runner(suite_id, selected, args.platform, args.atoms)
        if not steps:
            continue
        runs, cases, labels = {}, {}, {}
        for step in steps:
            labels.setdefault(step.platform, []).append(step.label)
        for index, step in enumerate(chosen_steps(steps, args.step)):
            record, found = run_step(suite_id, index, step)
            universe = expected[step.platform]
            if universe is not None and record["status"] != "unavailable":
                required = set(selected) & universe if selected else universe
                if set(found) != required or any(case["status"] != "passed" for case in found.values()):
                    record.update(status="failed", missing=sorted(required - set(found)), extra=sorted(set(found) - required))
                # A teardown or visual gate can fail after all named cases passed.
                # Preserve the raw report but require those cases to be rerun.
                if set(found) - required or (record["status"] == "failed" and set(found) == required
                                             and all(case["status"] == "passed" for case in found.values())):
                    record["invalidated"] = sorted(found)
                    found = {}
            runs.setdefault(step.platform, []).append(record)
            cases.setdefault(step.platform, {}).update(found)
        result = merge(args.ledger, suite_id, inventory, expected, runs, cases, selected=selected, labels=labels)
        counts = result["counts"]
        print(f"[{suite_id}] {result['status']}: expected {counts['expected']}, executed {counts['executed']}, "
              f"passed {counts['passed']}, failed {counts['failed']}, skipped {counts['skipped']}, "
              f"unavailable {counts['unavailable']}", flush=True)
        this_run = [record for platform_runs in runs.values() for record in platform_runs]
        # Focused runs can pass before the cumulative platform ledger is complete.
        incomplete = not selected and not args.step and any(result["platforms"][platform]["status"] != "passed" for platform in runs)
        if incomplete or any(record["status"] != "passed" for record in this_run):
            failed.append(suite_id)
    if failed:
        print(f"Runs not passed: {', '.join(failed)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
