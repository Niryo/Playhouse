#!/usr/bin/env python3
"""Prints the bodies of macOS UI test helpers, to port them to the Linux suite.

usage: scripts/linux/dev/mac-helper.py <function name>...
"""
import re
import sys
from pathlib import Path

tests = Path(__file__).resolve().parents[3] / "Playhouse/PlayhouseUITests"
for name in sys.argv[1:]:
    pattern = re.compile(r"\n(    (?:@discardableResult\n    )?(?:private |fileprivate )?func " + re.escape(name) + r"\b[^\n]*)")
    for path in sorted(tests.glob("*.swift")):
        source = path.read_text(encoding="utf-8")
        for match in pattern.finditer(source):
            start = match.start(1)
            index = source.index("{", start)
            depth = 0
            while True:
                if source[index] == "{":
                    depth += 1
                elif source[index] == "}":
                    depth -= 1
                    if depth == 0:
                        break
                index += 1
            print(f"// {path.name}\n{source[start:index + 1]}\n")
