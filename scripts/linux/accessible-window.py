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


def descendants(root, showing_only=False):
    """Every node under `root`, depth first. With `showing_only`, a node that isn't showing is
    skipped with its whole subtree: GTK shows a widget only while its parent is showing, so none
    of them can match a visible element, and each node costs D-Bus round trips. Hidden pages,
    closed panels and offscreen views made a full read take over 15 seconds on CI."""
    pending = [root]
    while pending:
        node = pending.pop()
        if node is None:
            continue
        try:
            if showing_only and node is not root and not node.get_state_set().contains(Atspi.StateType.SHOWING):
                continue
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
            # GTK realizes a widget's accessible lazily and its AT-SPI cache lists only realized
            # children, so a view inserted into an already-read container (a transcript's new
            # message, a question form) stayed missing from cached child lists for many seconds.
            # Read child lists live, which realizes them, and keep caching everything else.
            app.set_cache_mask(Atspi.Cache(int(Atspi.Cache.DEFAULT) & ~int(Atspi.Cache.CHILDREN)))
            app.clear_cache()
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
    popups = [(wx - x, wy - y, ww, wh) for window_id, (wx, wy, ww, wh) in windows.items() if window_id != active]
    nested = nested_popover_origin(node, popups)
    if nested is not None:
        return [x + nested[0] + rect.x + POPOVER_CONTENT_INSET, y + nested[1] + rect.y + POPOVER_CONTENT_INSET, rect.width, rect.height]
    inset = popover_content_inset(node, popups)
    return [x + rect.x + inset, y + rect.y + inset, rect.width, rect.height]


def nested_popover_origin(node, popups):
    """For a node inside a popover opened from another popover (a menu in the Scheduled Tasks
    popover), GTK reports the inner popover and its content relative to the outer popover's
    surface, not the window. Its nearest ancestor the size of one of the app's popup windows,
    but not at that window's place, is the inner popover: the content's offset within it is
    kept, and the popup window gives the origin. Returns the window-relative offset to add to
    the node's rectangle, or None outside a nested popover."""
    if not popups:
        return None
    current = node.get_parent()
    while current is not None and current.get_role() not in (Atspi.Role.APPLICATION, Atspi.Role.FRAME):
        try:
            component = current.get_component_iface()
            rect = component.get_extents(Atspi.CoordType.WINDOW) if component else None
        except GLib.Error:
            rect = None
        if rect is not None:
            for px, py, pw, ph in popups:
                if abs(rect.width - pw) <= 1 and abs(rect.height - ph) <= 1:
                    if abs(rect.y - py) <= 1 and abs(rect.x - px) <= 8:
                        return None  # a popover of the window itself
                    return (px - rect.x, py - rect.y)
        current = current.get_parent()
    return None


# GTK reports a popover itself at its surface's window-relative rectangle, but places the
# widgets inside it without the popover surface's shadow margin, so they read up and left of
# where they're drawn (and hit) by this many pixels (measured on the repository picker and
# repository settings popovers).
POPOVER_CONTENT_INSET = int(os.environ.get("PLAYHOUSE_A11Y_POPOVER_INSET", "9"))


def popover_content_inset(node, popups):
    """The correction for a node inside a popover: an ancestor at the rectangle of one of the
    app's other X11 windows (a popover's surface) holds it."""
    if not popups:
        return 0
    current = node.get_parent()
    while current is not None and current.get_role() not in (Atspi.Role.APPLICATION, Atspi.Role.FRAME):
        try:
            component = current.get_component_iface()
            rect = component.get_extents(Atspi.CoordType.WINDOW) if component else None
        except GLib.Error:
            rect = None
        if rect is not None and any(
                abs(rect.y - py) <= 1 and abs(rect.height - ph) <= 1 and abs(rect.x - px) <= 8 and abs(rect.width - pw) <= 8
                for px, py, pw, ph in popups):
            return POPOVER_CONTENT_INSET
        current = current.get_parent()
    return 0


def node_text(node):
    text = node.get_text_iface()
    text_value = Atspi.Text.get_text(text, 0, -1) if text else None
    if text_value is None and not node.get_name():
        # GTK drops the accessible label of a generic container (macOS reads a
        # group's label), so read the text its descendants show instead.
        text_value = descendant_text(node)
    return text_value


def matches_id(node, identifier):
    """An identifier ending in * matches every identifier with that prefix. `name:<text>` matches
    an element by its accessible name instead (macOS `element(withAccessibilityLabel:)`), for
    GTK's own widgets, such as a file dialog's buttons, that carry no identifier."""
    if identifier.startswith("name:"):
        return (node.get_name() or "") == identifier[len("name:"):]
    actual = node.get_accessible_id() or ""
    if identifier.endswith("*"):
        return actual.startswith(identifier[:-1])
    return actual == identifier


def find_element(app, identifier, contains=None):
    for node in descendants(app, showing_only=True):
        # A node can go away while the tree is read (a transcript still updating); skip it
        # rather than abandon the whole search.
        try:
            if matches_id(node, identifier) and visible(node) and (
                    contains is None or contains in (node_text(node) or node.get_name() or "")):
                return node
        except GLib.Error:
            continue
    return None


def find_elements(app, identifier, contains=None):
    found = []
    for node in descendants(app, showing_only=True):
        try:
            if matches_id(node, identifier) and visible(node) and (
                    contains is None or contains in (node_text(node) or node.get_name() or "")):
                found.append(node)
        except GLib.Error:
            continue
    return found


def value_text(node):
    try:
        return (node.get_attributes() or {}).get("valuetext") or None
    except GLib.Error:
        return None


def placeholder_text(node):
    """A text field's placeholder (macOS `placeholderValue`), which GTK publishes as an attribute."""
    try:
        return (control(node).get_attributes() or {}).get("placeholder-text") or None
    except GLib.Error:
        return None


def describe(node, pid):
    return {
        "id": node.get_accessible_id(),
        "name": node.get_name(),
        # GTK carries an atom's value in its description (AT-SPI has no value for
        # non-range widgets), and its help in the help text. GTK withholds a description
        # from a role that can't be named (a scroll pane), so the value text attribute
        # `accessibilityValue` also sets stands in for it there.
        "value": node.get_description() or value_text(node),
        "help": node.get_help_text() or None,
        "placeholder": placeholder_text(node),
        "text": node_text(node),
        "bounds": bounds(node, pid),
        "enabled": is_enabled(node),
        "selected": node.get_state_set().contains(Atspi.StateType.SELECTED),
        "checked": control(node).get_state_set().contains(Atspi.StateType.CHECKED),
    }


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
    args.add_argument("--role", help="With --all, match only elements of this AT-SPI role (\"progress bar\").")
    args.add_argument("--inside", help="Search only inside the first visible element with this identifier.")
    operation = args.add_mutually_exclusive_group()
    operation.add_argument("--capture")
    operation.add_argument("--read-visible", action="store_true")
    operation.add_argument("--activate", action="store_true")
    operation.add_argument("--wait-absent", action="store_true")
    operation.add_argument("--tree", action="store_true", help="Print the element's subtree: roles, ids and states.")
    operation.add_argument("--all", action="store_true", help="Print every visible match, in tree order.")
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
            if app and options.inside:
                # Searching one element's subtree (a message's text labels, which carry no
                # identifier) reads far fewer nodes than the whole window.
                app = find_element(app, options.inside)
            if app and options.capture and not options.id and capture(options.pid, options.capture):
                return
            if app and options.id and options.all:
                print(json.dumps([describe(node, options.pid) for node in find_elements(app, options.id, options.contains)
                                  if not options.role or node.get_role_name() == options.role]))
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
                    print(json.dumps(describe(node, options.pid)))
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
    print("[]" if options.all else "null")


if __name__ == "__main__":
    main()
