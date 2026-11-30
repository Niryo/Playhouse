#!/usr/bin/env python3

import argparse
import ast
import json
import re
import subprocess
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
CONTRACT_PATH = REPOSITORY_ROOT / "Playhouse/BridgeTests/BridgeTestContracts.json"
LINUX_PORT_PATH = CONTRACT_PATH.with_name("LinuxPortCases.json")
CLI_TEST_PATHS = [
    REPOSITORY_ROOT / "scripts/test-bridge.py",
    *sorted((REPOSITORY_ROOT / "scripts/bridge_test_cases").glob("cases_*.py")),
]
UI_TEST_PATHS = sorted((REPOSITORY_ROOT / "Playhouse/PlayhouseUITests").glob("PlayhouseUITests*.swift"))
LINUX_UI_TEST_PATHS = sorted((REPOSITORY_ROOT / "Playhouse/LinuxUITests").glob("Cases*.swift"))
LINUX_INSTALLED_TEST_PATHS = sorted((REPOSITORY_ROOT / "scripts/linux/installed-cases").glob("test_*.sh"))
CONTRACT_ANNOTATION = re.compile(r"^\s*# case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")
SWIFT_ANNOTATION = re.compile(r"^\s*// case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")


def python_cases(paths: list[Path]) -> tuple[set[str], dict[str, str]]:
    names: set[str] = set()
    annotations: dict[str, str] = {}
    for path in paths:
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
        all_names = [
            node.name
            for node in ast.walk(tree)
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
            and node.name.startswith("test_")
        ]
        if names.intersection(all_names) or len(all_names) != len(set(all_names)):
            raise SystemExit("CLI suite contains duplicate test case names.")
        names.update(all_names)
        lines = source.splitlines()
        for index, line in enumerate(lines):
            match = CONTRACT_ANNOTATION.match(line)
            if not match:
                continue
            case_id, expectation = match.groups()
            next_code = index + 1
            while next_code < len(lines) and not lines[next_code].strip():
                next_code += 1
            if next_code >= len(lines) or not re.match(r"\s*def " + re.escape(case_id) + r"\s*\(", lines[next_code]):
                raise SystemExit(f"CLI contract annotation for {case_id} must immediately precede its test.")
            if case_id in annotations:
                raise SystemExit(f"CLI has duplicate contract annotations for {case_id}.")
            annotations[case_id] = expectation
    return names, annotations


def swift_cases(paths: list[Path]) -> tuple[set[str], dict[str, str]]:
    names: set[str] = set()
    annotations: dict[str, str] = {}
    for path in paths:
        lines = path.read_text(encoding="utf-8").splitlines()
        all_names = re.findall(r"\bfunc\s+(test_[A-Za-z0-9_]+)\s*\(", "\n".join(lines))
        if names.intersection(all_names) or len(all_names) != len(set(all_names)):
            raise SystemExit("UI suite contains duplicate test case names.")
        names.update(all_names)
        for index, line in enumerate(lines):
            match = SWIFT_ANNOTATION.match(line)
            if not match:
                continue
            case_id, expectation = match.groups()
            next_code = index + 1
            while next_code < len(lines) and not lines[next_code].strip():
                next_code += 1
            if next_code >= len(lines) or not re.match(r"\s*func " + re.escape(case_id) + r"\s*\(", lines[next_code]):
                raise SystemExit(f"UI contract annotation for {case_id} must immediately precede its test.")
            if case_id in annotations:
                raise SystemExit(f"UI suite has duplicate contract annotations for {case_id}.")
            annotations[case_id] = expectation
    return names, annotations


def installed_cases(paths: list[Path]) -> dict[str, str]:
    annotations: dict[str, str] = {}
    for path in paths:
        lines = path.read_text(encoding="utf-8").splitlines()
        matches = [CONTRACT_ANNOTATION.match(line) for line in lines]
        entries = [match.groups() for match in matches if match]
        if len(entries) != 1 or entries[0][0] != path.stem:
            raise SystemExit(f"Installed Linux case {path.name} needs one matching contract annotation.")
        case_id, expectation = entries[0]
        annotations[case_id] = expectation
    return annotations


def composer_coverage_problems(source: str) -> list[str]:
    """Catch known false-positive UI checks; reviewers still assess behavior."""
    case_id = "test_conversation_composer_rejects_blank_and_supports_live_turn_controls"
    match = re.search(r"func " + case_id + r"\(\).*?(?=\n    func test_|\Z)", source, re.S)
    if not match:
        return ["Composer UI coverage case is missing."]
    body = match.group(0)
    problems = []
    if re.search(r"\bapp\.scrollBars", body):
        problems.append("Composer/transcript scrollbar assertions must be scoped to their own scroll view.")
    if "composer.frame.height" in body:
        problems.append("Composer growth assertions must measure the viewport, not the text document.")
    required = {
        'editorViewport.frame.height >= 205': "initial expansion of a restored long draft",
        'editorViewport.frame.height > fiveLineHeight': "visible growth beyond five lines",
        'editorViewport.frame.height > shortHeight': "growth from wrapped text",
        'editorViewport.frame.height < 60': "shrinking after replacement",
        'editorViewport.scrollBars.firstMatch': "the composer scrollbar",
        'transcriptScrollView.scrollBars.firstMatch': "the transcript scrollbar",
        'editorViewport.swipeUp()': "scrolling to later draft content",
        'editorViewport.swipeDown()': "scrolling to earlier draft content",
        'draftEditor.frame.minY < draftTopPosition': "asserted movement to later draft content",
        'draftEditor.frame.minY > draftLowerPosition': "asserted movement to earlier draft content",
        'titleComposer.typeKey(.return, modifierFlags: [])': "Return submission",
        '"Before\\nAfter"': "newline insertion at the caret",
    }
    for marker, behavior in required.items():
        if marker not in body:
            problems.append(f"Composer UI coverage is missing {behavior}.")
    return problems


def port_registrations(source: str) -> dict[str, set[str]]:
    record = json.loads(source)
    result = {}
    if not isinstance(record, dict) or record.keys() - {"cli", "ui", "installed", "pending"}:
        raise SystemExit("Unknown Linux port registration group.")
    # "pending" lists Linux UI cases that are written but do not pass yet; the GTK runner
    # skips them, and the full port gate (--require-linux) refuses any that remain.
    for kind in ("cli", "ui", "installed", "pending"):
        cases = record.get(kind, [])
        if not isinstance(cases, list) or any(not isinstance(case, str) for case in cases):
            raise SystemExit(f"Linux {kind.upper()} registration must be a list of shared case IDs.")
        result[kind] = set(cases)
        if len(result[kind]) != len(cases):
            raise SystemExit(f"Linux {kind.upper()} registration contains duplicate case IDs.")
    return result


def show_at_revision(revision: str, path: Path, required: bool = True) -> str:
    result = subprocess.run(
        ["git", "show", f"{revision}:{path.relative_to(REPOSITORY_ROOT)}"],
        cwd=REPOSITORY_ROOT, check=required, capture_output=True, text=True,
    )
    return result.stdout if result.returncode == 0 else "{}"


def main() -> None:
    parser = argparse.ArgumentParser(description="Validate Playhouse CLI and UI case contracts.")
    parser.add_argument("--require-linux", action="store_true", help="Require every contract on both Linux suites.")
    parser.add_argument("--linux-base", help="Require new or changed contracts on Linux compared with this Git revision.")
    parser.add_argument("--list-linux-cli", action="store_true", help="Print Linux CLI case IDs for the incremental port job.")
    parser.add_argument("--list-linux-ui", action="store_true", help="Print registered Linux UI case IDs.")
    parser.add_argument("--list-linux-installed", action="store_true", help="Print Linux cases that exercise an installed package.")
    args = parser.parse_args()

    contracts = json.loads(CONTRACT_PATH.read_text(encoding="utf-8"))
    contract_names = [contract.get("id") for contract in contracts]
    if not contract_names or any(not isinstance(name, str) for name in contract_names):
        raise SystemExit("The shared bridge/UI test contract list must contain named cases.")
    if len(contract_names) != len(set(contract_names)):
        raise SystemExit("The shared bridge/UI test contract list contains duplicate case IDs.")
    expectations = {contract["id"]: contract.get("expectation") for contract in contracts}
    if any(not isinstance(text, str) or not text.strip() for text in expectations.values()):
        raise SystemExit("Every shared test contract must have a non-empty expectation.")

    expected = set(contract_names)
    cli_names, cli_contracts = python_cases(CLI_TEST_PATHS)
    ui_names, ui_contracts = swift_cases(UI_TEST_PATHS)
    registrations = port_registrations(LINUX_PORT_PATH.read_text(encoding="utf-8"))
    linux_cli_names = registrations["cli"]
    written_linux_ui, written_linux_ui_contracts = swift_cases(LINUX_UI_TEST_PATHS)
    pending_ui = registrations["pending"]
    linux_ui_names = written_linux_ui - pending_ui
    linux_ui_contracts = {case: text for case, text in written_linux_ui_contracts.items() if case not in pending_ui}
    package_contracts = installed_cases(LINUX_INSTALLED_TEST_PATHS)
    package_names = set(package_contracts)
    covered_linux_cli = linux_cli_names | package_names
    covered_linux_ui = linux_ui_names | package_names

    required_linux = expected if args.require_linux else set()
    previous_registrations = {"cli": set(), "ui": set(), "installed": set(), "pending": set()}
    if args.linux_base:
        base = show_at_revision(args.linux_base, CONTRACT_PATH)
        former = {contract["id"]: contract["expectation"] for contract in json.loads(base)}
        previous_registrations = port_registrations(show_at_revision(args.linux_base, LINUX_PORT_PATH, required=False))
        required_linux = required_linux | {case for case, text in expectations.items() if former.get(case) != text}

    ui_source = "\n".join(path.read_text(encoding="utf-8") for path in UI_TEST_PATHS)
    problems = composer_coverage_problems(ui_source)
    if pending_ui - written_linux_ui:
        problems.append(f"Pending Linux UI cases have no implementation: {', '.join(sorted(pending_ui - written_linux_ui))}")
    if pending_ui & registrations["ui"]:
        problems.append(f"Linux UI cases are both registered and pending: {', '.join(sorted(pending_ui & registrations['ui']))}")
    if args.require_linux and pending_ui:
        problems.append(f"Linux UI cases are still pending: {', '.join(sorted(pending_ui))}")
    for kind, covered in (("cli", covered_linux_cli), ("ui", covered_linux_ui)):
        previous = previous_registrations[kind] | previous_registrations["installed"]
        removed = sorted((previous & expected) - covered)
        if removed:
            problems.append(f"Linux {kind.upper()} registration removed existing cases: {', '.join(removed)}")
    duplicate_packages = sorted(package_names & (linux_cli_names | linux_ui_names))
    if duplicate_packages:
        problems.append(f"Installed Linux cases are duplicated in another runner: {', '.join(duplicate_packages)}")
    if package_names != registrations["installed"]:
        missing_registration = sorted(package_names - registrations["installed"])
        missing_source = sorted(registrations["installed"] - package_names)
        if missing_registration:
            problems.append(f"Installed Linux tests missing registration: {', '.join(missing_registration)}")
        if missing_source:
            problems.append(f"Installed Linux tests missing implementation: {', '.join(missing_source)}")
    linux_ui_source = "\n".join(path.read_text(encoding="utf-8") for path in LINUX_UI_TEST_PATHS)
    undispatched = sorted(name for name in written_linux_ui
                          if f'"{name}": {{ try $0.{name}() }}' not in linux_ui_source)
    if undispatched:
        problems.append(f"Linux UI tests missing from their file's case table: {', '.join(undispatched)}")
    tables = set(re.findall(r"static let (cases[A-Za-z0-9]+): \[String: LinuxUICase\]", linux_ui_source))
    listing = (REPOSITORY_ROOT / "Playhouse/LinuxUITests/LinuxUICaseTables.swift").read_text(encoding="utf-8")
    unlisted = sorted(table for table in tables if f"        {table}," not in listing)
    if unlisted:
        problems.append(f"Linux UI case tables missing from LinuxUICaseTables.swift: {', '.join(unlisted)}")
    unregistered_ui = sorted(linux_ui_names - registrations["ui"])
    if unregistered_ui:
        problems.append(f"Linux UI tests missing registration: {', '.join(unregistered_ui)}")
    for label, actual, annotated, required in [
        ("CLI", cli_names, cli_contracts, expected),
        ("UI", ui_names, ui_contracts, expected),
        ("Linux CLI", covered_linux_cli, {case: cli_contracts.get(case) for case in linux_cli_names} | package_contracts, required_linux),
        ("Linux UI", covered_linux_ui, linux_ui_contracts | package_contracts, required_linux | registrations["ui"]),
    ]:
        missing = sorted(required - actual)
        extra = sorted(actual - expected)
        if missing:
            problems.append(f"{label} suite is missing cases: {', '.join(missing)}")
        if extra:
            problems.append(f"{label} suite has unpaired cases: {', '.join(extra)}")
        missing_annotations = sorted(actual - set(annotated))
        extra_annotations = sorted(set(annotated) - actual)
        if missing_annotations:
            problems.append(f"{label} suite is missing shared expectation annotations: {', '.join(missing_annotations)}")
        if extra_annotations:
            problems.append(f"{label} suite has unpaired expectation annotations: {', '.join(extra_annotations)}")
        for case_id in sorted(expected & set(annotated)):
            if annotated[case_id] != expectations[case_id]:
                problems.append(f"{label} expectation for {case_id} does not match the shared contract.")

    if problems:
        raise SystemExit("CLI/UI test parity failed:\n- " + "\n- ".join(problems))

    if args.list_linux_cli:
        print("\n".join(sorted(linux_cli_names)))
        return
    if args.list_linux_ui:
        print("\n".join(sorted(linux_ui_names)))
        return
    if args.list_linux_installed:
        print("\n".join(sorted(package_names)))
        return
    print(f"CLI/UI parity passed: {len(expected)} identical named cases and shared expectations.")
    print(f"Linux parity registered: {len(covered_linux_cli)}/{len(expected)} CLI, {len(covered_linux_ui)}/{len(expected)} UI.")
    if pending_ui:
        print(f"Linux UI cases written but pending: {len(pending_ui)}.")
    if package_names:
        print(f"Installed package contracts: {len(package_names)} across CLI and GTK.")


if __name__ == "__main__":
    main()
