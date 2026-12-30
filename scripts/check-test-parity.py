#!/usr/bin/env python3

import argparse
import ast
import json
import re
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
CONTRACT_PATH = REPOSITORY_ROOT / "Playhouse/BridgeTests/BridgeTestContracts.json"
CLI_TEST_PATHS = [
    REPOSITORY_ROOT / "scripts/test-bridge.py",
    *sorted((REPOSITORY_ROOT / "scripts/bridge_test_cases").glob("cases_*.py")),
]
CONTRACT_ANNOTATION = re.compile(r"^\s*# case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")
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


UI_ANNOTATION = re.compile(r"^\s*// case-contract: (test_[A-Za-z0-9_]+) \| (.+)$")
TS_ASSERTION = re.compile(r"\b(?:expect(?:\.soft)?|assert(?:\.\w+)?)\s*\(")
TS_TEST = re.compile(r"^\s*test(?:\.\w+)?\(\s*['\"](test_[A-Za-z0-9_]+)['\"]")
TS_FUNCTION = re.compile(r"^(?:export\s+)?(?:async\s+)?function\s+(\w+)")


def block_end(lines, start, closing):
    """The first line after start that closes a top-level block (it starts with closing)."""
    for index in range(start + 1, len(lines)):
        if lines[index].startswith(closing):
            return index + 1
    return len(lines)


def playwright_cases(paths):
    """Playwright ports: a case-contract annotation immediately followed by test('<case-id>', ...).

    A test's assertions are those in its body plus those in the file's top-level helper
    functions it calls, directly or through another helper."""
    cases, problems = {}, []
    for path in paths:
        lines = path.read_text().splitlines()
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
            annotation = UI_ANNOTATION.match(lines[previous]) if previous >= 0 else None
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


def main() -> None:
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
    ui, problems = playwright_cases(sorted((REPOSITORY_ROOT / "app/tests").rglob("*.spec.ts")))
    for label, cases in [("CLI", cli_names), ("CLI annotations", set(cli_contracts)), ("UI", set(ui))]:
        for name in sorted(expected ^ cases):
            problems.append(f"{label} {name} {'missing' if name in expected else 'unexpected'}")
    for name in expected:
        if name in cli_contracts and cli_contracts[name] != expectations[name]:
            problems.append(f"CLI expectation mismatch: {name}")
        if name in ui and ui[name]["expectation"] != expectations[name]:
            problems.append(f"UI expectation mismatch: {name}")
    if problems:
        raise SystemExit("\n".join(problems))
    print(f"{len(expected)} paired cases")


if __name__ == "__main__":
    main()
