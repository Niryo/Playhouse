"""Read GTK's AT-SPI tree and capture the application's visible window."""
import argparse
import json
import os
import re
import subprocess
import time

import gi
from PIL import ImageGrab

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib


def descendants(root):
    pending = [root]
    while pending:
        node = pending.pop()
        if node is None:
            continue
        try:
            children = [node.get_child_at_index(index) for index in range(node.get_child_count())]
            pending.extend(reversed(children))
            yield node
        except GLib.Error:
            continue


def descendant_text(root):
    parts = []
    for node in descendants(root):
        if node is root:
            continue
        try:
            text = node.get_text_iface()
            value = Atspi.Text.get_text(text, 0, -1) if text else None
        except GLib.Error:
            value = None
        if value:
            parts.append(value)
    return " ".join(parts) if parts else None


def application(pid):
    desktop = Atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(index)
        if app and app.get_process_id() == pid:
            return app
    return None


def visible(node):
    state = node.get_state_set()
    return state.contains(Atspi.StateType.VISIBLE) and state.contains(Atspi.StateType.SHOWING)


def x11_windows(pid):
    environment = {**os.environ, "LC_ALL": "C"}
    listed = subprocess.run(
        ["xdotool", "search", "--onlyvisible", "--pid", str(pid)],
        check=False, capture_output=True, text=True, env=environment,
    )
    windows = {}
    for window_id in listed.stdout.splitlines():
        status = subprocess.run(
            ["xwininfo", "-id", window_id],
            check=False, capture_output=True, text=True, env=environment,
        )
        matches = re.findall(r"^\s*(?:Absolute upper-left [XY]|Width|Height):\s*(-?\d+)\s*$",
                             status.stdout, flags=re.MULTILINE)
        if status.returncode == 0 and len(matches) == 4:
            windows[window_id] = [int(value) for value in matches]
    return windows


def bounds(node, pid):
    # GTK provides window-relative accessibility coordinates. The X11
    # window manager supplies the origin for actual pointer input.
    rect = node.get_component_iface().get_extents(Atspi.CoordType.WINDOW)
    windows = x11_windows(pid)
    active = subprocess.run(
        ["xdotool", "getactivewindow"], check=False, capture_output=True, text=True,
    ).stdout.strip()
    if active not in windows:
        return [0, 0, 0, 0]
    x, y, _, _ = windows[active]
    return [x + rect.x, y + rect.y, rect.width, rect.height]


def find_element(app, identifier):
    return next(
        (node for node in descendants(app) if node.get_accessible_id() == identifier and visible(node)),
        None,
    )


def capture(pid, output):
    rectangles = x11_windows(pid).values()
    if not rectangles:
        return False
    left = min(x for x, _, _, _ in rectangles)
    top = min(y for _, y, _, _ in rectangles)
    right = max(x + width for x, _, width, _ in rectangles)
    bottom = max(y + height for _, y, _, height in rectangles)
    ImageGrab.grab(bbox=(left, top, right, bottom)).save(output)
    return True


def capture_element(node, pid, output):
    x, y, width, height = bounds(node, pid)
    if width <= 0 or height <= 0:
        return False
    ImageGrab.grab(bbox=(x, y, x + width, y + height)).save(output)
    return True


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("pid", type=int)
    args.add_argument("--id")
    operation = args.add_mutually_exclusive_group()
    operation.add_argument("--capture")
    operation.add_argument("--read-visible", action="store_true")
    operation.add_argument("--activate", action="store_true")
    operation.add_argument("--wait-absent", action="store_true")
    options = args.parse_args()
    if not options.id and (options.read_visible or options.activate or options.wait_absent):
        args.error("Reading or activating a visible control requires --id.")
    Atspi.init()
    # Allow fresh processes and windows to appear without guessing a startup delay.
    required = options.capture or options.read_visible or options.activate or options.wait_absent
    deadline = time.monotonic() + (20 if required else 0.25)
    while True:
        try:
            app = application(options.pid)
            if app and options.capture and not options.id and capture(options.pid, options.capture):
                return
            if app and options.id:
                node = find_element(app, options.id)
                if options.wait_absent and node is None:
                    return
                if node and options.capture and capture_element(node, options.pid, options.capture):
                    return
                if node and options.activate and node.get_state_set().contains(Atspi.StateType.SENSITIVE):
                    action = node.get_action_iface()
                    if action and Atspi.Action.do_action(action, 0):
                        return
                    raise SystemExit(f"Visible control {options.id} cannot be activated.")
                if node and not options.capture and not options.activate and not options.wait_absent:
                    text = node.get_text_iface()
                    text_value = Atspi.Text.get_text(text, 0, -1) if text else None
                    if text_value is None and not node.get_name():
                        # GTK drops the accessible label of a generic container (macOS reads a
                        # group's label), so read the text its descendants show instead.
                        text_value = descendant_text(node)
                    if options.read_visible:
                        print(text_value if text_value is not None else node.get_name())
                        return
                    print(json.dumps({
                        "name": node.get_name(),
                        "text": text_value,
                        "bounds": bounds(node, options.pid),
                        "enabled": node.get_state_set().contains(Atspi.StateType.SENSITIVE),
                        "selected": node.get_state_set().contains(Atspi.StateType.SELECTED),
                        "checked": node.get_state_set().contains(Atspi.StateType.CHECKED),
                    }))
                    return
        except GLib.Error:
            pass
        if time.monotonic() >= deadline:
            break
        time.sleep(0.05)
    if options.wait_absent:
        raise SystemExit(f"Control {options.id} did not disappear for PID {options.pid}")
    if options.read_visible or options.activate:
        raise SystemExit(f"No visible control {options.id} for PID {options.pid}")
    if options.capture:
        raise SystemExit(f"No visible window for PID {options.pid}")
    print("null")


if __name__ == "__main__":
    main()
