#!/usr/bin/env python3
"""Check the Electron parity matrix against every native suite, screen and visual fixture.

The matrix (electron/parity/matrix.json) tracks each shared case ID with the native platforms
that cover it, its Electron owner, its replacement and its port status, plus every screen,
state and pixel fixture. This script

- fails when the matrix and the repository disagree (a case, suite, screen, view or fixture
  missing from the matrix, a derived field out of date, a Playwright port whose annotation or
  expectation does not match the shared contract);
- with --base REF, fails when coverage weakened since REF: a shared case or a suite's case
  removed, fewer assertions in any suite's case, a port status or pixel gate loosened, unless
  the matrix's acceptedWeakening list names that exact change with a reason;
- with --write, refreshes the derived fields and adds new cases with a default owner, keeping
  every curated field;
- with --summary FILE, writes the outstanding ports as Markdown (CI's job summary).
"""

import argparse
import ast
import hashlib
import json
import math
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

from suite_inputs import SuiteInputs, stale

ROOT = Path(__file__).resolve().parent.parent
MATRIX = "electron/parity/matrix.json"
CONTRACT = "Playhouse/BridgeTests/BridgeTestContracts.json"
LINUX_PORT = "Playhouse/BridgeTests/LinuxPortCases.json"
SCREEN_FIXTURES = "scripts/screen-snapshots/fixtures.json"
ATOM_FIXTURES = "scripts/atom-snapshots/catalog-fixtures.json"
BOARD_FIXTURE = "scripts/screen-snapshots/board-fixture.json"
# The native captureScreenFixtures helpers that spell out the shared board fixture.
BOARD_FIXTURE_SEEDERS = ["Playhouse/PlayhouseUITests/PlayhouseUITests+Cases08.swift", "Playhouse/LinuxUITests/Cases08.swift"]

# Where each suite's case implementations live. Globs are relative to the repository root.
SUITE_SOURCES = {
    "cli-macos": ["scripts/test-bridge.py", "scripts/bridge_test_cases/cases_*.py"],
    "ui-macos": ["Playhouse/PlayhouseUITests/PlayhouseUITests*.swift"],
    "ui-linux": ["Playhouse/LinuxUITests/Cases*.swift"],
    "installed-linux": ["scripts/linux/installed-cases/test_*.sh"],
    "playwright": ["electron/tests/**/*.spec.ts"],
}
PLATFORMS = ["cli-macos", "ui-macos", "cli-linux", "ui-linux", "installed-linux"]
LEDGER = "electron/parity/suite-runs.json"
# Every file that is, defines or runs a test. Each must belong to a suite in the matrix inventory
# (its sources or entryPoints), so a suite or test runner added to the native tree after the
# baseline cannot go unmapped.
TEST_ENTRY_POINTS = [
    "scripts/test-*.sh", "scripts/test-*.py", "scripts/test_*.py", "scripts/bridge_test_cases/*.py",
    "scripts/check-*.py", "scripts/unit/*.swift", "scripts/perf/*", "scripts/benchmark-*.sh",
    "scripts/linux/test-*.sh", "scripts/linux/installed-cases/*.sh", "scripts/linux/perf/*",
    "Playhouse/CoreTests/*.swift", "Playhouse/BridgeTests/*", "Playhouse/PlayhouseUITests/*.swift",
    "Playhouse/LinuxUITests/*.swift", "electron/*.test.mjs", "electron/tests/**/*.spec.ts",
    "electron/parity/compare.py", "electron/capture-atoms.mjs",
]
# Native XCTest functions that are not shared contract cases live in these suites.
NATIVE_TEST_FUNCTION = re.compile(r"\bfunc\s+(test\w*)\s*\(")
# Playwright calls that would skip, defer or isolate a case.
PLAYWRIGHT_SKIP = re.compile(r"\btest(?:\.describe)?\.(?:skip|fixme|only)\s*\(")
# What a ported case's note or a spec's comment says when a native step is still missing.
UNPORTED_NOTE = re.compile(r"\bOUTSTANDING\b|\bis an Electron \d+ follow-up\b|\bnot (?:yet )?ported\b", re.I)
UNPORTED_COMMENT = re.compile(r"(?://|^\s*\*).*(?:\boutstanding\b|\bsent through the CLI\b|\bElectron \d+ ports\b|\buntil its \w+ is ported\b)", re.I)
STATUSES = ["pending", "partial", "ported"]
VISUAL_MODES = ["pending", "advisory", "tolerance", "exact"]
SCREEN_STATUSES = ["pending", "partial", "ported"]

SWIFT_ANNOTATION = re.compile(r"^\s*// case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")
HASH_ANNOTATION = re.compile(r"^\s*# case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")
SWIFT_ASSERTION = re.compile(r"(?<!func )\b(?:XCTAssert\w*|XCTUnwrap|XCTFail|assert[A-Z]\w*|assert|expect[A-Z]\w*|require[A-Z]\w*)\s*\(")
TS_ASSERTION = re.compile(r"\b(?:expect(?:\.soft)?|assert(?:\.\w+)?)\s*\(")
SHELL_ASSERTION = re.compile(r"^\s*(?:assert\w*|expect\w*|fail|check\w*)\b|\|\|\s*fail\b", re.M)
TS_TEST = re.compile(r"^\s*test(?:\.\w+)?\(\s*['\"](test_[A-Za-z0-9_]+)['\"]")

# Default Electron owners, first match wins. Owners are curated in the matrix once written.
OWNER_RULES = [
    ("02", r"^test_(whole_screen_appearance|worktree_app_profiles_isolate_identity_and_store)$"),
    ("15", r"^test_update_|^test_app_override_"),
    ("04", r"^test_service_reports_bridge_version$|keyboard_shortcuts|cli_help"),
    ("11", r"background_terminal"),
    ("14", r"monitor|status_sounds"),
    ("03", r"^test_markdown_atom|^test_debug_highlight"),
    ("13", r"skills|rules_|^test_mcp_|plugin|slash_commands|mentions_menu"),
    ("11", r"terminal|workspace_changes|external_git_edits|task_changes_reads"),
    ("12", r"settings|agents_info|token_usage|token_waste|cpu_usage|raw_input|provider_install|usage_limit|default_parent"),
    ("10", r"side_chat|parallel_chat|standalone_chat|annotations|comments|todos|artifact|copy_message"),
    ("07", r"repositor|worktree|branch|_pr_|pull_request|^test_review_|green_mode|renew|roots|done_archive"),
    ("06", r"epic|label|dependenc|schedul"),
    ("09", r"composer|goal|stop|steer|queued|question|plan_mode|start_implementing|prompt_suggestion|image|"
           r"conversation_mode|model|effort|provider_switch|provider_selection|background|follow_up|nudged|outcome|"
           r"prompt_submitted|task_start_sends|delete_stops"),
    ("08", r"history|transcript|resume|compaction|tool_calls|streamed|conversation_|timestamps|rows|"
           r"long_command|items_show|reply_shows|subagent|reattach|turn_|opencode|codex_|claude_"),
    ("05", r"task_|new_task|waiting_|done_task"),
]


def glob_regex(pattern):
    """Path.glob's rules for a Git ref's file list: ** spans directories, * and ? stay in one."""
    parts, index = [], 0
    while index < len(pattern):
        if pattern.startswith("**/", index):
            parts.append("(?:[^/]+/)*")
            index += 3
        elif pattern.startswith("**", index):
            parts.append(".*")
            index += 2
        elif pattern[index] == "*":
            parts.append("[^/]*")
            index += 1
        elif pattern[index] == "?":
            parts.append("[^/]")
            index += 1
        else:
            parts.append(re.escape(pattern[index]))
            index += 1
    return re.compile("".join(parts))


class Source:
    """Reads repository files from the working tree or, for a base comparison, from a Git ref."""

    def __init__(self, ref=None):
        self.ref = ref
        self.files = None
        if ref:
            listing = subprocess.run(["git", "-C", str(ROOT), "ls-tree", "-r", "--name-only", ref],
                                     check=True, capture_output=True, text=True).stdout
            self.files = listing.splitlines()

    def glob(self, pattern):
        if self.ref is None:
            return sorted(str(path.relative_to(ROOT)) for path in ROOT.glob(pattern) if path.is_file()
                          and "node_modules" not in path.parts)
        regex = glob_regex(pattern)
        return sorted(name for name in self.files if regex.fullmatch(name) and "node_modules/" not in name)

    def exists(self, path):
        return (ROOT / path).is_file() if self.ref is None else path in self.files

    def read(self, path):
        if self.ref is None:
            return (ROOT / path).read_text(encoding="utf-8")
        return subprocess.run(["git", "-C", str(ROOT), "show", f"{self.ref}:{path}"],
                              check=True, capture_output=True, text=True).stdout


def expectation_hash(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]


def python_cases(source, paths):
    cases = {}
    for path in paths:
        tree = ast.parse(source.read(path), filename=path)
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name.startswith("test_"):
                count = 0
                for inner in ast.walk(node):
                    if isinstance(inner, ast.Assert):
                        count += 1
                    elif isinstance(inner, ast.Call):
                        name = inner.func.attr if isinstance(inner.func, ast.Attribute) else getattr(inner.func, "id", "")
                        if name.startswith(("assert", "expect")) or name == "fail":
                            count += 1
                cases[node.name] = {"file": path, "assertions": count}
    return cases


def body_spans(text, starts):
    """Each case's text runs to the next case or class-level declaration."""
    boundaries = sorted({match.start() for match in re.finditer(
        r"\n(?:    |  )(?:@\w+\s+)?(?:(?:private|fileprivate|override|static|final|public)\s+)*(?:func |var |let |// case-contract:)|\n\}",
        text)} | set(starts))
    spans = {}
    for start in starts:
        later = [boundary for boundary in boundaries if boundary > start + 1]
        spans[start] = text[start:later[0] if later else len(text)]
    return spans


def swift_cases(source, paths):
    cases = {}
    for path in paths:
        text = source.read(path)
        matches = list(re.finditer(r"\bfunc\s+(test_[A-Za-z0-9_]+)\s*\(", text))
        spans = body_spans(text, [match.start() for match in matches])
        for match in matches:
            body = spans[match.start()]
            cases[match.group(1)] = {"file": path, "assertions": len(SWIFT_ASSERTION.findall(body))}
    return cases


def annotations(source, paths, pattern):
    found = {}
    for path in paths:
        for line in source.read(path).splitlines():
            match = pattern.match(line)
            if match:
                found[match.group(1)] = match.group(2)
    return found


def shell_cases(source, paths):
    cases = {}
    for path in paths:
        text = source.read(path)
        cases[Path(path).stem] = {"file": path, "assertions": len(SHELL_ASSERTION.findall(text))}
    return cases


TS_FUNCTION = re.compile(r"^(?:export\s+)?(?:async\s+)?function\s+(\w+)")


def block_end(lines, start, closing):
    """The first line after start that closes a top-level block (it starts with closing)."""
    for index in range(start + 1, len(lines)):
        if lines[index].startswith(closing):
            return index + 1
    return len(lines)


def playwright_cases(source, paths):
    """Playwright ports: a case-contract annotation immediately followed by test('<case-id>', ...).

    A test's assertions are those in its body plus those in the file's top-level helper
    functions it calls, directly or through another helper."""
    cases, problems = {}, []
    for path in paths:
        lines = source.read(path).splitlines()
        helpers = {}
        for index, line in enumerate(lines):
            match = TS_FUNCTION.match(line)
            if match:
                helpers[match.group(1)] = "\n".join(lines[index:block_end(lines, index, "}")])
        for index, line in enumerate(lines):
            match = TS_TEST.match(line)
            if not match:
                continue
            case_id = match.group(1)
            previous = index - 1
            while previous >= 0 and not lines[previous].strip():
                previous -= 1
            annotation = SWIFT_ANNOTATION.match(lines[previous]) if previous >= 0 else None
            if not annotation or annotation.group(1) != case_id:
                problems.append(f"Playwright test {case_id} in {path} needs its case-contract annotation right above it.")
                continue
            if case_id in cases:
                problems.append(f"Playwright has duplicate tests for {case_id}.")
            body = "\n".join(lines[index:block_end(lines, index, "})")])
            called, pending = set(), [body]
            while pending:
                text = pending.pop()
                for name, helper in helpers.items():
                    if name not in called and re.search(rf"\b{name}\s*\(", text):
                        called.add(name)
                        pending.append(helper)
            assertions = len(TS_ASSERTION.findall(body)) + sum(len(TS_ASSERTION.findall(helpers[name])) for name in called)
            cases[case_id] = {"file": path, "assertions": assertions, "expectation": annotation.group(2)}
    return cases, problems


def gather(source):
    """Everything the matrix derives from the repository at one revision."""
    contract = json.loads(source.read(CONTRACT))
    expectations = {case["id"]: case["expectation"] for case in contract}
    files = {suite: sorted({path for pattern in patterns for path in source.glob(pattern)})
             for suite, patterns in SUITE_SOURCES.items()}
    linux = json.loads(source.read(LINUX_PORT))
    playwright, playwright_problems = playwright_cases(source, files["playwright"])
    suites = {
        "cli-macos": python_cases(source, files["cli-macos"]),
        "ui-macos": swift_cases(source, files["ui-macos"]),
        "ui-linux": swift_cases(source, files["ui-linux"]),
        "installed-linux": shell_cases(source, files["installed-linux"]),
        "playwright": playwright,
    }
    # The Linux CLI suite runs the macOS CLI implementations of its registered cases.
    suites["cli-linux"] = {case: suites["cli-macos"][case] for case in linux.get("cli", []) if case in suites["cli-macos"]}
    for suite in ("cli-macos", "ui-macos", "ui-linux", "cli-linux"):
        suites[suite] = {case: value for case, value in suites[suite].items() if case in expectations}
    screens = json.loads(source.read(SCREEN_FIXTURES)) if source.exists(SCREEN_FIXTURES) else {"fixtures": []}
    atoms = json.loads(source.read(ATOM_FIXTURES)) if source.exists(ATOM_FIXTURES) else {"fixtures": []}
    visual = {fixture["id"]: {"kind": "screen", "case": screens.get("case"), **fixture} for fixture in screens["fixtures"]}
    visual.update({f"atom:{fixture['id']}": {"kind": "atom", **fixture} for fixture in atoms["fixtures"]})
    matrix = json.loads(source.read(MATRIX)) if source.exists(MATRIX) else None
    return {
        "expectations": expectations,
        "suites": suites,
        "files": files,
        "visual": visual,
        "matrix": matrix,
        "playwright_problems": playwright_problems,
    }


def derived_platforms(case_id, data):
    return [platform for platform in PLATFORMS if case_id in data["suites"][platform]]


def derived_visual(case_id, data):
    return sorted(name for name, fixture in data["visual"].items() if fixture.get("case") == case_id)


def default_owner(case_id):
    for owner, pattern in OWNER_RULES:
        if re.search(pattern, case_id):
            return owner
    return "16"


def ordered_case(entry):
    order = ["owner", "status", "replacement", "platforms", "playwright", "expectationHash", "visual", "outstanding", "note"]
    return {key: entry[key] for key in order if key in entry} | {key: value for key, value in entry.items() if key not in order}


def dump(matrix):
    """One line per case and fixture keeps concurrent Electron tasks' edits apart in merges."""
    lines = ["{"]
    keys = list(matrix)
    for position, key in enumerate(keys):
        value = matrix[key]
        comma = "," if position + 1 < len(keys) else ""
        if key in ("cases", "visual") and isinstance(value, dict):
            lines.append(f'  "{key}": {{')
            items = list(value.items())
            for index, (name, entry) in enumerate(items):
                tail = "," if index + 1 < len(items) else ""
                lines.append(f"    {json.dumps(name)}: {json.dumps(entry, ensure_ascii=False)}{tail}")
            lines.append(f"  }}{comma}")
        elif isinstance(value, list) and value and all(isinstance(item, dict) for item in value):
            lines.append(f'  "{key}": [')
            for index, item in enumerate(value):
                tail = "," if index + 1 < len(value) else ""
                lines.append(f"    {json.dumps(item, ensure_ascii=False)}{tail}")
            lines.append(f"  ]{comma}")
        else:
            body = json.dumps(value, ensure_ascii=False, indent=2).replace("\n", "\n  ")
            lines.append(f"  {json.dumps(key)}: {body}{comma}")
    lines.append("}")
    return "\n".join(lines) + "\n"


def write(data):
    matrix = data["matrix"]
    if matrix is None:
        raise SystemExit(f"{MATRIX} is missing; it holds the curated owners, suites and screens.")
    cases = {}
    for case_id, expectation in data["expectations"].items():
        entry = dict(matrix["cases"].get(case_id, {}))
        entry.setdefault("owner", default_owner(case_id))
        entry.setdefault("status", "pending")
        entry.setdefault("replacement", "playwright")
        entry["platforms"] = derived_platforms(case_id, data)
        port = data["suites"]["playwright"].get(case_id)
        if port and entry["status"] == "pending":
            entry["status"] = "partial"
            entry.setdefault("outstanding", "Record what the Playwright port does not cover yet.")
        if entry["status"] != "pending" and port:
            entry["playwright"] = port["file"]
            entry["expectationHash"] = expectation_hash(expectation)
        visual = derived_visual(case_id, data)
        if visual:
            entry["visual"] = visual
        else:
            entry.pop("visual", None)
        cases[case_id] = ordered_case(entry)
    matrix["cases"] = cases
    visual = {}
    for name, fixture in data["visual"].items():
        entry = dict(matrix.get("visual", {}).get(name, {}))
        entry.setdefault("owner", "03" if fixture["kind"] == "atom" else screen_owner(matrix, name))
        entry.setdefault("electron", "pending")
        visual[name] = entry
    matrix["visual"] = visual
    (ROOT / MATRIX).write_text(dump(matrix), encoding="utf-8")
    print(f"Wrote {MATRIX}: {len(cases)} cases, {len(visual)} visual fixtures.")


def screen_owner(matrix, fixture):
    for screen in matrix.get("screens", []):
        if fixture in screen.get("fixtures", []):
            return screen["owner"]
    return "17"


def check_visual_policy(name, entry, fixture, problems):
    mode = entry.get("electron")
    if mode not in VISUAL_MODES:
        problems.append(f"Visual fixture {name}: electron must be one of {', '.join(VISUAL_MODES)}.")
        return
    if mode == "pending":
        return
    if fixture["kind"] == "screen" and fixture.get("crop") == "element" and fixture.get("element", "").find("<id>") >= 0 \
            and not entry.get("element"):
        problems.append(f"Visual fixture {name}: name the Electron test ID that replaces {fixture['element']}.")
    if mode != "exact" and not str(entry.get("reason", "")).strip():
        problems.append(f"Visual fixture {name}: {mode} comparison needs a reason.")
    if mode == "tolerance":
        delta, fraction = entry.get("maxChannelDelta"), entry.get("maxChangedFraction")
        if type(delta) is not int or not 0 <= delta < 255:
            problems.append(f"Visual fixture {name}: maxChannelDelta must be an integer from 0 to 254.")
        if type(fraction) not in (int, float) or not math.isfinite(fraction) or not 0 <= fraction < 1:
            problems.append(f"Visual fixture {name}: maxChangedFraction must be from 0 up to 1.")
        size = entry.get("maxSizeDelta", 0)
        if type(size) is not int or not 0 <= size <= 64:
            problems.append(f"Visual fixture {name}: maxSizeDelta must be an integer from 0 to 64.")
    if "linuxAdvisory" in entry and (mode == "advisory" or not str(entry["linuxAdvisory"] or "").strip()):
        problems.append(f"Visual fixture {name}: linuxAdvisory says why a tolerance or exact gate only measures on Linux.")


def check(data):
    matrix = data["matrix"]
    problems = list(data["playwright_problems"])
    if matrix is None:
        return [f"{MATRIX} is missing."]
    owners = matrix.get("owners", {})
    expectations = data["expectations"]
    cases = matrix.get("cases", {})
    for case_id in sorted(set(expectations) - set(cases)):
        problems.append(f"Matrix is missing case {case_id}; run scripts/check-electron-parity.py --write.")
    for case_id in sorted(set(cases) - set(expectations)):
        problems.append(f"Matrix tracks {case_id}, which the shared contract no longer has.")
    playwright = data["suites"]["playwright"]
    for case_id in sorted(set(playwright) - set(expectations)):
        problems.append(f"Playwright test {case_id} has no shared contract case.")
    for case_id in sorted(set(expectations) & set(cases)):
        entry = cases[case_id]
        if entry.get("owner") not in owners:
            problems.append(f"{case_id}: owner {entry.get('owner')!r} is not an Electron task in owners.")
        status = entry.get("status")
        if status not in STATUSES:
            problems.append(f"{case_id}: status must be one of {', '.join(STATUSES)}.")
        if entry.get("replacement") not in ("playwright", "native-only"):
            problems.append(f"{case_id}: replacement must be playwright or native-only.")
        if entry.get("replacement") == "native-only" and not str(entry.get("note", "")).strip():
            problems.append(f"{case_id}: a native-only case needs a note saying why Electron has no counterpart.")
        if entry.get("linuxCounterpart") and entry["linuxCounterpart"] not in {suite["id"] for suite in matrix.get("suites", [])}:
            problems.append(f"{case_id}: linuxCounterpart names no suite of the inventory.")
        if entry.get("platforms") != derived_platforms(case_id, data):
            problems.append(f"{case_id}: platforms {entry.get('platforms')} should be {derived_platforms(case_id, data)}; run --write.")
        if entry.get("visual", []) != derived_visual(case_id, data):
            problems.append(f"{case_id}: visual fixtures are out of date; run --write.")
        for platform in ("cli-macos", "ui-macos"):
            if case_id not in data["suites"][platform]:
                problems.append(f"{case_id}: the native {platform} implementation is missing; keep native tests intact.")
        port = playwright.get(case_id)
        if status in ("partial", "ported"):
            if not port:
                problems.append(f"{case_id}: marked {status} but no Playwright test carries its ID.")
                continue
            if entry.get("playwright") != port["file"]:
                problems.append(f"{case_id}: playwright should name {port['file']}.")
            if port["expectation"] != expectations[case_id]:
                problems.append(f"{case_id}: the Playwright annotation does not match the shared contract expectation.")
            if entry.get("expectationHash") != expectation_hash(expectations[case_id]):
                problems.append(f"{case_id}: the shared expectation changed since it was ported; update the Playwright test, then run --write.")
            if port["assertions"] == 0:
                problems.append(f"{case_id}: the Playwright port asserts nothing.")
            if status == "partial" and not str(entry.get("outstanding", "")).strip():
                problems.append(f"{case_id}: a partial port must record what is outstanding.")
            if status == "ported" and entry.get("outstanding"):
                problems.append(f"{case_id}: a ported case has nothing outstanding; drop the note or mark it partial.")
            if status == "ported" and UNPORTED_NOTE.search(str(entry.get("note", ""))):
                problems.append(f"{case_id}: marked ported, but its note describes unported steps; port them or mark it partial.")
            if status == "ported" and port["assertions"] < data["suites"]["ui-macos"].get(case_id, {}).get("assertions", 0) \
                    and not str(entry.get("note", "")).strip():
                problems.append(f"{case_id}: the Playwright port has fewer assertions than the macOS UI case; "
                                "add the missing ones or explain the difference in note.")
        elif port:
            problems.append(f"{case_id}: a Playwright test exists, so mark the case partial or ported (run --write).")

    visual = matrix.get("visual", {})
    for name in sorted(set(data["visual"]) - set(visual)):
        problems.append(f"Matrix is missing visual fixture {name}; run --write.")
    for name in sorted(set(visual) - set(data["visual"])):
        problems.append(f"Matrix tracks visual fixture {name}, which no fixture manifest has.")
    for name in sorted(set(visual) & set(data["visual"])):
        if visual[name].get("owner") not in owners:
            problems.append(f"Visual fixture {name}: owner {visual[name].get('owner')!r} is unknown.")
        check_visual_policy(name, visual[name], data["visual"][name], problems)

    screen_fixtures = [name for name, fixture in data["visual"].items() if fixture["kind"] == "screen"]
    mapped = Counter(fixture for screen in matrix.get("screens", []) for fixture in screen.get("fixtures", []))
    for name in screen_fixtures:
        if mapped[name] != 1:
            problems.append(f"Screen fixture {name} must belong to exactly one screen (found {mapped[name]}).")
    for name in sorted(set(mapped) - set(screen_fixtures)):
        problems.append(f"Screen inventory names unknown fixture {name}.")
    views = {str(path.relative_to(ROOT)) for path in (ROOT / "Playhouse/Views").rglob("*.swift")}
    views |= {f"Playhouse/App/{name}" for name in ("TaskTerminalPanel.swift", "MonacoDiffEditor.swift", "UpdateController.swift")}
    covered = Counter(view for screen in matrix.get("screens", []) for view in screen.get("views", []))
    for view in sorted(views - set(covered)):
        problems.append(f"Native view {view} is not in any screen of the inventory.")
    for view in sorted(set(covered) - views):
        problems.append(f"Screen inventory names missing view {view}.")
    for screen in matrix.get("screens", []):
        if screen.get("owner") not in owners or screen.get("electron") not in SCREEN_STATUSES or not screen.get("states"):
            problems.append(f"Screen {screen.get('id')}: needs a known owner, electron status and its states.")
    problems += board_fixture_drift()
    known_suites = {suite["id"] for suite in matrix.get("suites", [])}
    for suite in matrix.get("suites", []):
        if suite.get("electron") not in ("kept", "reference", "replacement"):
            problems.append(f"Suite {suite.get('id')}: electron must be kept, reference or replacement.")
        for pattern in suite.get("sources", []):
            if not any(ROOT.glob(pattern)):
                problems.append(f"Suite {suite['id']}: source {pattern} matches nothing.")
    for suite in SUITE_SOURCES:
        if suite not in known_suites:
            problems.append(f"Suite {suite} is missing from the suite inventory.")
    problems += unmapped_entry_points(matrix)
    problems += unmapped_native_tests(matrix)
    return problems


def suite_globs(suite):
    return [glob_regex(pattern) for pattern in suite.get("sources", []) + suite.get("entryPoints", [])]


def unmapped_entry_points(matrix):
    """Every test file and runner must belong to a suite of the inventory."""
    regexes = [regex for suite in matrix.get("suites", []) for regex in suite_globs(suite)]
    problems = []
    for pattern in TEST_ENTRY_POINTS:
        for path in sorted(ROOT.glob(pattern)):
            if not path.is_file() or "node_modules" in path.parts or "__pycache__" in path.parts:
                continue
            name = str(path.relative_to(ROOT))
            if not any(regex.fullmatch(name) for regex in regexes):
                problems.append(f"Test entry point {name} belongs to no suite; add it to a suite's sources or "
                                "entryPoints in the matrix inventory.")
    return problems


def unmapped_native_tests(matrix):
    """A native UI test that is not a shared case must be listed in nonContractTests with its fate."""
    contract = {case["id"] for case in json.loads((ROOT / CONTRACT).read_text(encoding="utf-8"))}
    listed = {entry.get("id"): entry for entry in matrix.get("nonContractTests", [])}
    suites = {suite["id"]: suite for suite in matrix.get("suites", [])}
    found = {}
    for pattern in ("Playhouse/PlayhouseUITests/*.swift", "Playhouse/LinuxUITests/*.swift"):
        if True:
            for path in ROOT.glob(pattern):
                for match in NATIVE_TEST_FUNCTION.finditer(path.read_text(encoding="utf-8")):
                    if match.group(1) not in contract:
                        found[match.group(1)] = str(path.relative_to(ROOT))
    for path in ROOT.glob("electron/tests/**/*.spec.ts"):
        for line in path.read_text(encoding="utf-8").splitlines():
            match = re.match(r"^\s*test\(\s*['\"]?([A-Za-z0-9_]+)", line)
            name = match and match.group(1)
            if name and name not in contract and not name.startswith("test_"):
                # A constant-named test (test(BENCH, ...)) is listed under its constant's value.
                constant = re.search(rf"const {re.escape(name)} = '([^']+)'", path.read_text(encoding="utf-8"))
                found[constant.group(1) if constant else name] = str(path.relative_to(ROOT))
    problems = []
    for name, path in sorted(found.items()):
        entry = listed.get(name)
        if not entry:
            problems.append(f"{path}: test {name} is not a shared case; list it in nonContractTests with its suite.")
            continue
        if entry.get("file") != path:
            problems.append(f"nonContractTests {name}: file should be {path}.")
        if entry.get("suite") not in suites or not str(entry.get("note", "")).strip():
            problems.append(f"nonContractTests {name}: needs a known suite and a note.")
    for name in sorted(set(listed) - set(found)):
        problems.append(f"nonContractTests lists {name}, which no suite defines any more.")
    return problems


def check_complete(data):
    """The migration is complete: every shared case ported (or native-only with a reason) and
    no Playwright case can skip, defer or isolate itself."""
    problems = []
    for case_id, entry in data["matrix"]["cases"].items():
        if entry.get("replacement") == "native-only":
            continue
        if entry.get("status") != "ported":
            problems.append(f"{case_id}: Electron port is {entry.get('status')} (owner {entry.get('owner')}); "
                            "the migration needs every case ported.")
    for path in data["files"]["playwright"]:
        for number, line in enumerate((ROOT / path).read_text(encoding="utf-8").splitlines(), 1):
            if PLAYWRIGHT_SKIP.search(line):
                problems.append(f"{path}:{number}: Playwright cases may not skip, defer or isolate themselves.")
            if "case-contract: " not in line and UNPORTED_COMMENT.search(line):
                problems.append(f"{path}:{number}: a comment says a step isn't ported yet.")
    return problems


def check_fresh(data, path):
    """Every result in the ledger was recorded with the files it tests as they are now."""
    ledger = json.loads((ROOT / path).read_text(encoding="utf-8")) if (ROOT / path).is_file() else {}
    inputs = SuiteInputs(data["matrix"])
    problems = []
    optional = {suite["id"] for suite in data["matrix"]["suites"] if suite.get("notRequired")}
    for suite_id, suite in ledger.get("suites", {}).items():
        if suite_id in optional:
            continue
        for platform, record in suite.get("platforms", {}).items():
            outdated = stale(record, suite_id, inputs)
            if outdated:
                problems.append(f"Ledger suite {suite_id} on {platform}: {len(outdated)} result(s) predate a change to what they test, "
                                f"e.g. {', '.join(outdated[:5])}.")
    return problems


LEDGER_STATUSES = ("passed", "failed", "unavailable")


def ledger_expectations(data):
    """The case set each case-based suite must have run on each platform."""
    contract = set(data["expectations"])
    linux = json.loads((ROOT / LINUX_PORT).read_text(encoding="utf-8"))
    counterparts = {case for case, entry in data["matrix"]["cases"].items() if entry.get("linuxCounterpart")}
    return {
        ("cli-macos", "macOS"): contract,
        ("ui-macos", "macOS"): contract,
        ("playwright", "macOS"): contract,
        ("playwright", "Linux"): contract - counterparts,
        ("cli-linux", "Linux"): set(linux.get("cli", [])),
        ("ui-linux", "Linux"): set(linux.get("ui", [])),
        ("installed-linux", "Linux"): set(data["suites"]["installed-linux"]),
        ("linux-update-electron", "Linux"): counterparts,
    }


def check_ledger(data, path):
    """The suite run ledger records a passing run of every suite on every platform it covers,
    except one the matrix marks `notRequired` with its reason:
    each ran everything it should, with nothing failed, skipped or unavailable, and every
    case-based suite ran every case it defines."""
    if not (ROOT / path).is_file():
        return [f"{path} is missing; run scripts/run-every-suite.py."]
    ledger = json.loads((ROOT / path).read_text(encoding="utf-8"))
    problems = []
    expectations = ledger_expectations(data)
    for suite in data["matrix"]["suites"]:
        # A suite the matrix gives a reason not to run owes the ledger nothing.
        if suite.get("notRequired"):
            continue
        record = ledger.get("suites", {}).get(suite["id"])
        label = f"Ledger suite {suite['id']}"
        if not record:
            problems.append(f"Ledger has no run of suite {suite['id']}.")
            continue
        for key in ("command", "revision", "startedAt", "finishedAt", "status", "counts", "artifacts", "platforms"):
            if key not in record:
                problems.append(f"{label}: missing {key}.")
        for platform in suite.get("requiredPlatforms", []):
            run = record.get("platforms", {}).get(platform)
            where = f"{label} on {platform}"
            if not run:
                problems.append(f"{where}: never ran.")
                continue
            if run.get("status") != "passed":
                problems.append(f"{where}: {run.get('status')}" + (f" ({run['reason']})" if run.get("reason") else "") + ".")
            counts = run.get("counts", {})
            for key in ("failed", "skipped", "unavailable"):
                if counts.get(key, 0):
                    problems.append(f"{where}: {counts[key]} {key}.")
            if counts.get("executed", 0) <= 0 or counts.get("executed") != counts.get("expected"):
                problems.append(f"{where}: executed {counts.get('executed')} of {counts.get('expected')} expected.")
            expected = expectations.get((suite["id"], platform))
            if expected is not None:
                cases = run.get("cases", {})
                missing = sorted(expected - set(cases))
                if missing:
                    problems.append(f"{where}: no run of {len(missing)} case(s), e.g. {', '.join(missing[:5])}.")
                bad = sorted(case for case in expected & set(cases) if cases[case].get("status") != "passed")
                if bad:
                    problems.append(f"{where}: {len(bad)} case(s) did not pass, e.g. {', '.join(bad[:5])}.")
    return problems


def board_fixture_drift():
    """Every seeded string of the shared board must still appear in both native seeding helpers."""
    fixture = json.loads((ROOT / BOARD_FIXTURE).read_text(encoding="utf-8"))
    strings = [task["title"] for task in fixture["initial"] + fixture["tasks"]]
    strings += [label["name"] for label in fixture["labels"]] + [fixture["epic"]["title"]]
    strings += [value for schedule in fixture["schedules"] for value in (schedule["prompt"], schedule["title"], schedule["time"])]
    strings += [entry["status"] for entry in fixture["statuses"]]
    problems = []
    for path in BOARD_FIXTURE_SEEDERS:
        source = (ROOT / path).read_text(encoding="utf-8")
        for value in strings:
            if json.dumps(value) not in source:
                problems.append(f"{BOARD_FIXTURE}: {value!r} is not seeded by {path}; keep the shared board in step.")
    keys = {task["key"] for task in fixture["initial"] + fixture["tasks"]}
    used = [key for entry in fixture["statuses"] + fixture["labels"] for key in entry["tasks"]]
    used += fixture["epic"]["tasks"] + [schedule["task"] for schedule in fixture["schedules"]]
    problems += [f"{BOARD_FIXTURE}: unknown task key {key}." for key in sorted(set(used) - keys)]
    return problems


USED_WAIVERS = set()


def accepted(matrix, kind, name, suite, before, after):
    for position, entry in enumerate((matrix or {}).get("acceptedWeakening", [])):
        if entry.get("kind") == kind and entry.get("id") == name and entry.get("suite", suite) == suite \
                and entry.get("from") == before and entry.get("to") == after and str(entry.get("reason", "")).strip():
            USED_WAIVERS.add(position)
            return True
    return False


def visual_strength(entry):
    mode = entry.get("electron", "pending")
    rank = VISUAL_MODES.index(mode) if mode in VISUAL_MODES else 0
    if mode == "tolerance":
        return rank, -entry.get("maxChannelDelta", 255), -entry.get("maxChangedFraction", 1)
    return rank, 0, 0


def visual_loosened(old, new):
    """The mode or a limit weakened. A crop's size limit counts alone: a tighter pixel limit doesn't pay for it."""
    if visual_strength(new) < visual_strength(old):
        return True
    return old.get("electron") == new.get("electron") == "tolerance" and new.get("maxSizeDelta", 0) > old.get("maxSizeDelta", 0)


def linux_gated(entry):
    """Whether the fixture's gate also holds on Linux, rather than only measuring there."""
    return entry.get("electron") in ("tolerance", "exact") and not entry.get("linuxAdvisory")


def compare_base(base, head):
    """Coverage lost between base and head that the head matrix has not accepted."""
    problems = []
    matrix = head["matrix"]
    USED_WAIVERS.clear()
    for case_id in sorted(set(base["expectations"]) - set(head["expectations"])):
        if not accepted(matrix, "case", case_id, "contract", "present", "removed"):
            problems.append(f"Shared case {case_id} was removed.")
    for suite in sorted(base["suites"]):
        old, new = base["suites"][suite], head["suites"].get(suite, {})
        for case_id in sorted(set(old) & set(base["expectations"])):
            if case_id not in new:
                if not accepted(matrix, "case", case_id, suite, "present", "removed"):
                    problems.append(f"{suite} no longer runs {case_id}.")
                continue
            before, after = old[case_id]["assertions"], new[case_id]["assertions"]
            if after < before and not accepted(matrix, "assertions", case_id, suite, before, after):
                problems.append(f"{suite} {case_id}: assertions fell from {before} to {after}.")
    old_matrix = base["matrix"] or {}
    # A suite whose recorded run the base asked for can't be let off without a waiver.
    new_suites = {suite["id"]: suite for suite in matrix.get("suites", [])}
    for suite in old_matrix.get("suites", []):
        new = new_suites.get(suite["id"], {})
        before = [] if suite.get("notRequired") else sorted(suite.get("requiredPlatforms", []))
        after = [] if new.get("notRequired") else sorted(new.get("requiredPlatforms", []))
        if set(before) - set(after) and not accepted(matrix, "suite", suite["id"], suite["id"], before, after):
            problems.append(f"Suite {suite['id']}: required runs fell from {before} to {after}.")
    for case_id, entry in old_matrix.get("cases", {}).items():
        new = (matrix.get("cases") or {}).get(case_id)
        if not new or new.get("status") not in STATUSES or entry.get("status") not in STATUSES:
            continue
        before, after = entry["status"], new["status"]
        if STATUSES.index(after) < STATUSES.index(before) and not accepted(matrix, "status", case_id, "playwright", before, after):
            problems.append(f"{case_id}: Electron port status regressed from {before} to {after}.")
    for name, entry in old_matrix.get("visual", {}).items():
        new = (matrix.get("visual") or {}).get(name)
        if new is None:
            continue
        if (visual_loosened(entry, new) or linux_gated(entry) and not linux_gated(new)) and not accepted(
                matrix, "visual", name, "electron", visual_policy(entry), visual_policy(new)):
            problems.append(f"Visual fixture {name}: the Electron gate loosened from {visual_policy(entry)} to {visual_policy(new)}.")
    for name, fixture in base["visual"].items():
        new = head["visual"].get(name)
        if new is None:
            if not accepted(matrix, "visual", name, "native", "present", "removed"):
                problems.append(f"Visual fixture {name} was removed.")
            continue
        old_gate = (VISUAL_MODES.index(fixture["comparison"]), -fixture.get("maxChannelDelta", 0), -fixture.get("maxChangedFraction", 0)) \
            if fixture["comparison"] in VISUAL_MODES else None
        new_gate = (VISUAL_MODES.index(new["comparison"]), -new.get("maxChannelDelta", 0), -new.get("maxChangedFraction", 0)) \
            if new["comparison"] in VISUAL_MODES else None
        if old_gate and new_gate and new_gate < old_gate and not accepted(
                matrix, "visual", name, "native", native_policy(fixture), native_policy(new)):
            problems.append(f"Visual fixture {name}: the native gate loosened from {native_policy(fixture)} to {native_policy(new)}.")
    # A waiver this change adds must name a weakening it makes; one an earlier change merged has
    # served its purpose once the base contains the weakening, and can go.
    carried = (base["matrix"] or {}).get("acceptedWeakening", [])
    for position, entry in enumerate(matrix.get("acceptedWeakening", [])):
        if position in USED_WAIVERS:
            continue
        if entry in carried:
            print(f"Note: acceptedWeakening {json.dumps(entry, sort_keys=True)} no longer applies and can be removed.",
                  file=sys.stderr)
        else:
            problems.append(f"acceptedWeakening {json.dumps(entry, sort_keys=True)} matches no weakening since the base.")
    return problems


def entry_point_files(source):
    names = set()
    for pattern in TEST_ENTRY_POINTS:
        names.update(name for name in source.glob(pattern) if "__pycache__/" not in name)
    return names


def reconcile(head):
    """What the native tree gained since the matrix's baseline (the revision Electron 02 took its
    native baseline at) and where each addition is now mapped. check() already fails on anything
    unmapped; this lists the additions so a run's record can show the reconciliation."""
    matrix = head["matrix"]
    baseline = (matrix.get("baseline") or {}).get("revision")
    if not baseline:
        raise SystemExit("The matrix has no baseline revision to reconcile against.")
    base = gather(Source(baseline))
    lines = [f"# Reconciliation against the native baseline {baseline[:12]}", ""]
    added_cases = sorted(set(head["expectations"]) - set(base["expectations"]))
    removed_cases = sorted(set(base["expectations"]) - set(head["expectations"]))
    lines.append(f"Shared cases: {len(base['expectations'])} at the baseline, {len(head['expectations'])} now; "
                 f"{len(added_cases)} added, {len(removed_cases)} removed.")
    for case_id in added_cases:
        entry = matrix["cases"][case_id]
        lines.append(f"- added `{case_id}`: owner {entry['owner']}, {entry['status']}, platforms {', '.join(entry['platforms'])}")
    for case_id in removed_cases:
        lines.append(f"- removed `{case_id}`")
    regexes = {suite["id"]: suite_globs(suite) for suite in matrix.get("suites", [])}
    current, previous = entry_point_files(Source()), entry_point_files(Source(baseline))
    added_files = sorted(current - previous)
    lines += ["", f"Test files and runners: {len(previous)} at the baseline, {len(current)} now; {len(added_files)} added."]
    for name in added_files:
        owners = [suite for suite, patterns in regexes.items() if any(regex.fullmatch(name) for regex in patterns)]
        lines.append(f"- `{name}` → {', '.join(owners) or 'UNMAPPED'}")
    for suite in sorted(head["suites"]):
        before, after = set(base["suites"].get(suite, {})), set(head["suites"][suite])
        lines.append(f"- suite {suite}: {len(before)} cases at the baseline, {len(after)} now "
                     f"(+{len(after - before)}, -{len(before - after)})")
    added_visual = sorted(set(head["visual"]) - set(base["visual"]))
    lines += ["", f"Visual fixtures: {len(base['visual'])} at the baseline, {len(head['visual'])} now; {len(added_visual)} added."]
    for name in added_visual:
        lines.append(f"- `{name}`: Electron gate {matrix['visual'][name]['electron']}")
    views = {str(path.relative_to(ROOT)) for path in (ROOT / "Playhouse/Views").rglob("*.swift")}
    old_views = set(Source(baseline).glob("Playhouse/Views/**/*.swift")) | set(Source(baseline).glob("Playhouse/Views/*.swift"))
    screens = {view: screen["id"] for screen in matrix.get("screens", []) for view in screen.get("views", [])}
    added_views = sorted(views - old_views)
    lines += ["", f"Native views: {len(old_views)} at the baseline, {len(views)} now; {len(added_views)} added."]
    for view in added_views:
        lines.append(f"- `{view}` → screen {screens.get(view, 'UNMAPPED')}")
    return "\n".join(lines) + "\n"


def visual_policy(entry):
    mode = entry.get("electron", "pending")
    size = f":{entry['maxSizeDelta']}" if entry.get("maxSizeDelta") else ""
    policy = f"tolerance:{entry.get('maxChannelDelta')}:{entry.get('maxChangedFraction')}{size}" if mode == "tolerance" else mode
    return f"{policy}:linux-advisory" if entry.get("linuxAdvisory") else policy


def native_policy(fixture):
    mode = fixture["comparison"]
    return f"tolerance:{fixture.get('maxChannelDelta')}:{fixture.get('maxChangedFraction')}" if mode == "tolerance" else mode


def summary(data):
    matrix = data["matrix"]
    cases = matrix["cases"]
    status = Counter(entry["status"] for entry in cases.values())
    lines = ["# Electron parity", "",
             f"Shared cases: {len(cases)} · ported {status['ported']} · partial {status['partial']} · pending {status['pending']}", ""]
    lines += ["| Owner | Task | Pending | Partial | Ported | Visual pending | Visual compared |", "| --- | --- | --: | --: | --: | --: | --: |"]
    for owner, title in matrix["owners"].items():
        mine = [entry for entry in cases.values() if entry["owner"] == owner]
        visual = [entry for entry in matrix["visual"].values() if entry["owner"] == owner]
        counts = Counter(entry["status"] for entry in mine)
        compared = sum(entry["electron"] != "pending" for entry in visual)
        lines.append(f"| {owner} | {title} | {counts['pending']} | {counts['partial']} | {counts['ported']} | "
                     f"{len(visual) - compared} | {compared} |")
    lines += ["", "## Partial ports", ""]
    for case_id, entry in cases.items():
        if entry["status"] == "partial":
            lines.append(f"- `{case_id}` (Electron {entry['owner']}): {entry['outstanding']}")
    lines += ["", "## Screens", "", "| Screen | Owner | Electron | States | Fixtures |", "| --- | --- | --- | --: | --: |"]
    for screen in matrix["screens"]:
        lines.append(f"| {screen['name']} | {screen['owner']} | {screen['electron']} | {len(screen['states'])} | {len(screen.get('fixtures', []))} |")
    lines += ["", "## Suites", "", "| Suite | Platform | Electron | Cases |", "| --- | --- | --- | --: |"]
    for suite in matrix["suites"]:
        count = len(data["suites"].get(suite["id"], {})) if suite["id"] in data["suites"] else "—"
        lines.append(f"| {suite['name']} | {suite['platform']} | {suite['electron']} | {count} |")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--write", action="store_true", help="Refresh derived fields and add new cases.")
    parser.add_argument("--base", help="Fail on coverage weakened since this Git ref.")
    parser.add_argument("--summary", type=Path, help="Write the outstanding ports as Markdown.")
    parser.add_argument("--list-ported", action="store_true", help="Print the case IDs Playwright runs.")
    parser.add_argument("--require-complete", action="store_true",
                        help="Fail unless every shared case is ported and no Playwright case can skip.")
    parser.add_argument("--ledger", nargs="?", const=LEDGER, metavar="FILE",
                        help=f"Fail unless the suite run ledger (default {LEDGER}) records a passing run of every suite.")
    parser.add_argument("--fresh", action="store_true",
                        help="With --ledger, also fail on results recorded before the files they test last changed.")
    parser.add_argument("--reconcile", action="store_true",
                        help="Print what the native tree added since the matrix's baseline revision and where each maps.")
    args = parser.parse_args()
    head = gather(Source())
    if args.write:
        write(head)
        head = gather(Source())
    problems = check(head)
    if args.require_complete:
        problems += check_complete(head)
    if args.ledger:
        problems += check_ledger(head, args.ledger)
        if args.fresh:
            problems += check_fresh(head, args.ledger)
    if args.reconcile:
        print(reconcile(head))
    if args.base:
        try:
            base = gather(Source(args.base))
        except subprocess.CalledProcessError as error:
            raise SystemExit(f"Could not read the base revision {args.base}: {error.stderr.strip()}")
        problems += compare_base(base, head)
    if problems:
        raise SystemExit("Electron parity failed:\n- " + "\n- ".join(problems))
    if args.list_ported:
        print("\n".join(sorted(case for case, entry in head["matrix"]["cases"].items() if entry["status"] != "pending")))
        return
    text = summary(head)
    if args.summary:
        args.summary.write_text(text, encoding="utf-8")
    cases = head["matrix"]["cases"]
    status = Counter(entry["status"] for entry in cases.values())
    visual = Counter(entry["electron"] for entry in head["matrix"]["visual"].values())
    print(f"Electron parity matrix matches: {len(cases)} cases ({status['ported']} ported, {status['partial']} partial, "
          f"{status['pending']} pending); {len(head['matrix']['visual'])} visual fixtures "
          f"({sum(visual.values()) - visual['pending']} compared, {visual['pending']} pending)"
          + (f"; no coverage weakened since {args.base}." if args.base else "."))


if __name__ == "__main__":
    sys.exit(main())
