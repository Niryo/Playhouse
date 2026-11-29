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


CONTROL_ROLES = (
    Atspi.Role.PUSH_BUTTON, Atspi.Role.TOGGLE_BUTTON, Atspi.Role.CHECK_BOX, Atspi.Role.RADIO_BUTTON,
    Atspi.Role.SWITCH, Atspi.Role.ENTRY, Atspi.Role.TEXT, Atspi.Role.SLIDER, Atspi.Role.COMBO_BOX,
    Atspi.Role.MENU_ITEM, Atspi.Role.LINK,
)


def control(node):
    """The control an element stands for. An identifier set on a SwiftUI-style view can land on
    the container wrapping its control, so a container stands for the first control inside it."""
    if node.get_role() in (Atspi.Role.GROUPING, Atspi.Role.PANEL, Atspi.Role.FILLER):
        for child in descendants(node):
            if child is not node and child.get_role() in CONTROL_ROLES:
                return child
    return node


def is_enabled(node):
    if not node.get_state_set().contains(Atspi.StateType.SENSITIVE):
        return False
    return control(node).get_state_set().contains(Atspi.StateType.SENSITIVE)


def print_tree(node, depth=0):
    if depth > 8:
        return
    states = [state.value_nick for state in node.get_state_set().get_states()
              if state in (Atspi.StateType.SENSITIVE, Atspi.StateType.CHECKED, Atspi.StateType.SELECTED,
                           Atspi.StateType.FOCUSED, Atspi.StateType.SHOWING)]
    print(f"{'  ' * depth}{node.get_role_name()} id={node.get_accessible_id()!r} name={node.get_name()!r} "
          f"action={node.get_action_iface() is not None} {' '.join(states)}")
    for index in range(node.get_child_count()):
        print_tree(node.get_child_at_index(index), depth + 1)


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


def node_text(node):
    text = node.get_text_iface()
    text_value = Atspi.Text.get_text(text, 0, -1) if text else None
    if text_value is None and not node.get_name():
        # GTK drops the accessible label of a generic container (macOS reads a
        # group's label), so read the text its descendants show instead.
        text_value = descendant_text(node)
    return text_value


def matches_id(node, identifier):
    """An identifier ending in * matches every identifier with that prefix."""
    actual = node.get_accessible_id() or ""
    if identifier.endswith("*"):
        return actual.startswith(identifier[:-1])
    return actual == identifier


def find_element(app, identifier, contains=None):
    for node in descendants(app):
        # A node can go away while the tree is read (a transcript still updating); skip it
        # rather than abandon the whole search.
        try:
            if matches_id(node, identifier) and visible(node) and (
                    contains is None or contains in (node_text(node) or node.get_name() or "")):
                return node
        except GLib.Error:
            continue
    return None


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
    args.add_argument("--contains", help="Match only an element whose text contains this.")
    operation = args.add_mutually_exclusive_group()
    operation.add_argument("--capture")
    operation.add_argument("--read-visible", action="store_true")
    operation.add_argument("--activate", action="store_true")
    operation.add_argument("--wait-absent", action="store_true")
    operation.add_argument("--tree", action="store_true", help="Print the element's subtree: roles, ids and states.")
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
                node = find_element(app, options.id, options.contains)
                if options.wait_absent and node is None:
                    return
                if node and options.tree:
                    print_tree(node)
                    return
                if node and options.capture and capture_element(node, options.pid, options.capture):
                    return
                if node and options.activate and node.get_state_set().contains(Atspi.StateType.SENSITIVE):
                    action = node.get_action_iface()
                    if action and Atspi.Action.do_action(action, 0):
                        return
                    raise SystemExit(f"Visible control {options.id} cannot be activated.")
                if node and not options.capture and not options.activate and not options.wait_absent:
                    text_value = node_text(node)
                    if options.read_visible:
                        print(text_value if text_value is not None else node.get_name())
                        return
                    print(json.dumps({
                        "id": node.get_accessible_id(),
                        "name": node.get_name(),
                        # GTK carries an atom's value in its description (AT-SPI has no value for
                        # non-range widgets), and its help in the help text.
                        "value": node.get_description() or None,
                        "help": node.get_help_text() or None,
                        "text": text_value,
                        "bounds": bounds(node, options.pid),
                        "enabled": is_enabled(node),
                        "selected": node.get_state_set().contains(Atspi.StateType.SELECTED),
                        "checked": control(node).get_state_set().contains(Atspi.StateType.CHECKED),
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
