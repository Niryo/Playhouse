#!/usr/bin/env python3
"""Fails when a PHIcon case has no bundled Linux glyph, or a glyph can't be drawn as a symbolic icon.

Every `PHIcon` case names an SF Symbol (`sfSymbolName`). The GTK app draws the SVG it bundles
for that symbol (`Playhouse/Resources/LinuxIcons/<name>.svg`), so this checks that each case
has exactly one glyph, that each glyph carries its SF frame (`width`, `height`) and colors
itself only in GTK's symbolic foreground, as its shapes' symbolic classes say, and that the generator's inputs and the Icon
catalog page's gallery list the same icons. It runs as the app's first build phase, in scripts/test-e2e.sh,
in the Linux CI workflow and whenever a Linux build stages its assets.

usage: check-icon-glyphs.py [--playhouse <Playhouse source directory>]
"""
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHAPES = {"path", "rect", "circle", "ellipse", "line", "polyline", "polygon"}
SYMBOLIC = re.compile(r"\bforeground-(fill|stroke)\b")
# GtkSvg's symbolic foreground (black elsewhere). GTK 4.24 colors a shape from its symbolic classes
# only with GTK_SVG_TRADITIONAL_SYMBOLIC and fills an unpainted shape black, so each shape names it.
FOREGROUND = "url(#gpa:foreground) rgb(0,0,0)"


def symbol_names(source):
    """The PHIcon cases and the SF Symbol each names, from PHIcon.swift."""
    enum = source.split("public enum PHIcon", 1)[1]
    cases = re.findall(r"^    case `?(\w+)`?$", enum.split("case named(String)", 1)[0], re.MULTILINE)
    mapping = dict(re.findall(r'case \.(\w+): "([^"]+)"', enum.split("public var sfSymbolName", 1)[1]))
    known = dict(re.findall(r'^        "([^"]+)": \.(\w+),$', enum, re.MULTILINE))
    return cases, mapping, known


def check_glyph(path):
    problems = []
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError as error:
        return [f"{path.name} is not valid XML: {error}"]
    try:
        if float(root.get("width", "0")) <= 0 or float(root.get("height", "0")) <= 0:
            problems.append(f"{path.name} has no positive width and height (the SF Symbol's frame at 100 pt)")
    except ValueError:
        problems.append(f"{path.name} has a non-numeric width or height")
    if not root.get("viewBox"):
        problems.append(f"{path.name} has no viewBox")
    shapes = 0
    for element in root.iter():
        name = element.tag.rsplit("}", 1)[-1]
        classes = element.get("class", "").split() if name in SHAPES else []
        # A shape paints what its classes say in GtkSvg's symbolic foreground, and nothing else.
        expected = {
            "fill": FOREGROUND if "foreground-fill" in classes else "none" if "transparent-fill" in classes else None,
            "stroke": FOREGROUND if "foreground-stroke" in classes else None,
            "color": None,
        }
        for attribute, paint in expected.items():
            value = element.get(attribute)
            if value != paint:
                problems.append(f"{path.name}: <{name}> sets {attribute}={value!r}, not {paint!r} as its classes say")
        if element.get("style"):
            problems.append(f"{path.name}: <{name}> has a style attribute")
        if name in SHAPES:
            shapes += 1
            if not SYMBOLIC.search(element.get("class", "")):
                problems.append(f"{path.name}: <{name}> has no foreground-fill or foreground-stroke class")
    if shapes == 0:
        problems.append(f"{path.name} draws no shape")
    return problems


def main():
    arguments = sys.argv[1:]
    playhouse = ROOT / "Playhouse"
    if arguments[:1] == ["--playhouse"] and len(arguments) == 2:
        playhouse = Path(arguments[1])
    elif arguments:
        raise SystemExit(__doc__.strip().splitlines()[-1])
    cases, mapping, known = symbol_names((playhouse / "UI/Neutral/PHIcon.swift").read_text())
    problems = []
    if not cases:
        problems.append("found no PHIcon cases in PHIcon.swift")
    for case in cases:
        if case not in mapping:
            problems.append(f"PHIcon.{case} has no sfSymbolName")
        elif known.get(mapping[case]) != case:
            problems.append(f"PHIcon(named: {mapping[case]!r}) does not read as .{case}")
    names = {mapping[case] for case in cases if case in mapping}

    glyphs = playhouse / "Resources/LinuxIcons"
    present = {path.stem for path in glyphs.glob("*.svg")}
    if names - present:
        problems.append(f"no glyph for {', '.join(sorted(names - present))}: add each to scripts/linux/icons/icons.json "
                        "and run scripts/linux/icons/build.sh (Playhouse/Resources/LinuxIcons/README.md)")
    for name in sorted(present - names):
        problems.append(f"LinuxIcons/{name}.svg draws no PHIcon case")
    for name in sorted(names & present):
        problems.extend(check_glyph(glyphs / f"{name}.svg"))

    page = (playhouse / "Resources/PluginRuntime/catalog/Icon.js").read_text()
    gallery = re.search(r"^var ICONS = \[$(.*?)^\];$", page, re.MULTILINE | re.DOTALL)
    listed = re.findall(r'^  "([^"]+)",$', gallery.group(1), re.MULTILINE) if gallery else []
    if sorted(listed) != sorted(names) or len(listed) != len(set(listed)):
        missing = sorted(names - set(listed))
        extra = sorted(set(listed) - names)
        problems.append(f"the Icon catalog page's ICONS gallery must list every PHIcon once (missing {missing}, extra {extra})")

    icons = ROOT / "scripts/linux/icons"
    if (icons / "icons.json").exists():
        for source in ("icons.json", "sf-metrics.json"):
            keys = set(json.loads((icons / source).read_text()))
            if keys != names:
                problems.append(f"scripts/linux/icons/{source} must list every PHIcon symbol "
                                f"(missing {sorted(names - keys)}, extra {sorted(keys - names)})")

    if problems:
        print("Bundled icon glyphs:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
