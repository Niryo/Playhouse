"""Read GTK's AT-SPI tree and capture the application's visible window.

The tree is read over D-Bus in batches. GTK's cache (`GetItems`) lists every accessible it has
realized, with its role, name, states and child count, in one call; the calls that are still
needed (each level's child lists, identifiers, the accessibles GTK hasn't realized yet) go out
together and are answered together. GTK answers on the app's main loop, between layout passes while a chat turn runs, and a
read that made its 10,000 calls one at a time waited for the loop each time: 15 to 25 seconds
during a turn. Batched, a read waits a handful of times."""
import argparse
import ast
import contextlib
import io
import json
import os
import sys
import re
import subprocess
import time

import gi
from PIL import ImageGrab

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib

ROOT_PATH = "/org/a11y/atspi/accessible/root"
CACHE_PATH = "/org/a11y/atspi/cache"
ACCESSIBLE = "org.a11y.atspi.Accessible"
TEXT = "org.a11y.atspi.Text"
ACTION = "org.a11y.atspi.Action"
COMPONENT = "org.a11y.atspi.Component"
CALL_TIMEOUT_MS = 30000


def state_bit(state):
    return 1 << int(state)


SHOWING = state_bit(Atspi.StateType.SHOWING)
VISIBLE = state_bit(Atspi.StateType.VISIBLE)
SENSITIVE = state_bit(Atspi.StateType.SENSITIVE)
CHECKED = state_bit(Atspi.StateType.CHECKED)
SELECTED = state_bit(Atspi.StateType.SELECTED)
FOCUSED = state_bit(Atspi.StateType.FOCUSED)


class Bus:
    """The accessibility bus, with calls sent in batches."""

    def __init__(self):
        session = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        address = session.call_sync(
            "org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", None,
            GLib.VariantType("(s)"), Gio.DBusCallFlags.NONE, CALL_TIMEOUT_MS, None).unpack()[0]
        self.batches = self.calls = 0
        self.tree_seconds = 0.0
        self.connection = Gio.DBusConnection.new_for_address_sync(
            address,
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)

    def call_all(self, calls):
        """Sends every call at once and returns their unpacked results in order: None for a call
        that failed (an accessible that went away while the tree was read). A call may name the
        function that decodes its reply, in place of the generic (and slow) `unpack`."""
        self.batches += 1
        self.calls += len(calls)
        results = [None] * len(calls)
        pending = [len(calls)]
        decoders = [call[5] if len(call) > 5 else GLib.Variant.unpack for call in calls]

        def finished(connection, result, index):
            try:
                results[index] = decoders[index](connection.call_finish(result))
            except GLib.Error:
                pass
            finally:
                # Counted even when a decoder fails, or the wait below would never end.
                pending[0] -= 1

        for index, (bus_name, path, interface, method, parameters, *_) in enumerate(calls):
            self.connection.call(bus_name, path, interface, method, parameters, None,
                                 Gio.DBusCallFlags.NONE, CALL_TIMEOUT_MS, None, finished, index)
        context = GLib.MainContext.default()
        while pending[0]:
            context.iteration(True)
        return results


class Node:
    __slots__ = ("path", "parent", "index", "child_count", "interfaces", "name", "role", "description",
                 "states", "children", "accessible_id", "help")

    def __init__(self, path):
        self.path = path
        self.parent = None
        self.index = -1
        self.child_count = 0
        self.interfaces = ()
        self.name = ""
        self.role = 0
        self.description = ""
        self.states = 0
        self.children = None
        self.accessible_id = None
        self.help = None

    def has(self, state):
        return bool(self.states & state)

    @property
    def role_name(self):
        try:
            return Atspi.role_get_name(Atspi.Role(self.role))
        except ValueError:  # The accessible went away before its role was read.
            return "invalid"


# A read asks every accessible for its identifier: one request, built once.
ACCESSIBLE_ID = GLib.Variant("(ss)", (ACCESSIBLE, "AccessibleId"))


def decode_string_property(reply):
    """A string property's `Get` reply, as `(value,)`, without the generic unpack."""
    return (reply.get_child_value(0).get_variant().get_string(),)


def decode_cache(reply):
    """GTK's cache reply, the whole realized tree. Unpacking it builds a Python object for each
    of its tens of thousands of values; parsing its printed form gives the same values faster."""
    try:
        return ast.literal_eval(reply.print_(False))
    except Exception:  # A form literal_eval can't read: the slow way gives the same values.
        return reply.unpack()


def packed_states(words):
    return sum(word << (32 * index) for index, word in enumerate(words))


class Tree:
    """The accessible tree of one application."""

    def __init__(self, bus, bus_name, subtree_path=None):
        self.bus = bus
        self.bus_name = bus_name
        self.nodes = {}
        started = time.monotonic()
        items = self.call_all([(CACHE_PATH, "org.a11y.atspi.Cache", "GetItems", None, decode_cache)])[0]
        cached_children = {}
        for ref, _, parent, index, child_count, interfaces, name, role, description, states in (items or ([],))[0]:
            if ref[0] != bus_name:
                continue
            node = self.node(ref[1])
            if parent[0] == bus_name:
                cached_children.setdefault(parent[1], []).append((index, node))
            node.child_count = child_count
            node.interfaces = tuple(interfaces)
            node.name = name
            node.role = role
            node.description = description
            node.states = packed_states(states)
        self.root = self.node(ROOT_PATH)
        self.root.child_count = -1  # The cache lists the application with no children.
        # GTK realizes a child when it joins a realized parent, and every child a parent lists
        # over D-Bus, so a realized parent's cached children are all of its children, unless the
        # parent took children before it was realized (a view built off screen and then added):
        # those children are missing, and the count shows it. GTK also keeps a child it stopped
        # presenting (a hidden one), at a presented sibling's index, so a list whose indices
        # aren't exactly 0..<count is read live as well.
        for path, children in cached_children.items():
            node = self.nodes.get(path)
            if node is None:
                continue
            children.sort(key=lambda child: child[0])
            if [index for index, _ in children] == list(range(node.child_count)):
                node.children = [child for _, child in children]
        # A known path lets the reader resolve identifiers only in the part of
        # the window it needs. The cache still supplies realized child lists.
        nodes = list(self.descendants(self.node(subtree_path))) if subtree_path else list(self.nodes.values())
        self.read(nodes)
        self.bus.tree_seconds += time.monotonic() - started

    def call_all(self, calls):
        return self.bus.call_all([(self.bus_name, *call) for call in calls])

    def node(self, path):
        node = self.nodes.get(path)
        if node is None:
            node = self.nodes[path] = Node(path)
        return node

    def read(self, nodes):
        """Reads the identifiers of `nodes` and the child lists the cache couldn't give, then the
        same for the accessibles among those children the cache didn't list, and so on: one
        batch for everything GTK has realized, then one per level of what it hasn't."""
        seen = set()
        while nodes:
            seen.update(node.path for node in nodes)
            calls = []
            unread = [node.role == 0 and node is not self.root for node in nodes]
            listed = [node.children is None and (node.child_count != 0 or node.role == 0) for node in nodes]
            for node, is_unread, is_listed in zip(nodes, unread, listed):
                if is_unread:
                    calls += [
                        (node.path, ACCESSIBLE, "GetRole", None),
                        (node.path, ACCESSIBLE, "GetState", None),
                        (node.path, ACCESSIBLE, "GetInterfaces", None),
                        (node.path, "org.freedesktop.DBus.Properties", "GetAll", GLib.Variant("(s)", (ACCESSIBLE,))),
                    ]
                elif node is not self.root:
                    calls.append((node.path, "org.freedesktop.DBus.Properties", "Get", ACCESSIBLE_ID, decode_string_property))
                if is_listed:
                    calls.append((node.path, ACCESSIBLE, "GetChildren", None))
            results = iter(self.call_all(calls))
            unknown = {}
            for node, is_unread, is_listed in zip(nodes, unread, listed):
                if is_unread:
                    role, states, interfaces, properties = (next(results) for _ in range(4))
                    node.role = role[0] if role else -1
                    node.states = packed_states(states[0]) if states else 0
                    node.interfaces = tuple(interfaces[0]) if interfaces else ()
                    properties = properties[0] if properties else {}
                    node.name = properties.get("Name", "")
                    node.description = properties.get("Description", "")
                    node.accessible_id = properties.get("AccessibleId", "")
                    node.help = properties.get("HelpText")
                elif node is not self.root:
                    result = next(results)
                    node.accessible_id = result[0] if result else ""
                if is_listed:
                    result = next(results)
                    refs = [path for bus_name, path in (result or ([],))[0] if bus_name == self.bus_name]
                    node.children = [self.node(path) for path in refs]
                elif node.children is None:
                    node.children = []
                for child in node.children:
                    child.parent = node.path
                    if child.path not in seen:
                        unknown[child.path] = child
            nodes = list(unknown.values())

    def descendants(self, start, showing_only=False):
        """Every node under `start`, `start` first, depth first. With `showing_only`, a node
        that isn't showing is skipped with its whole subtree: GTK shows a widget only while its
        parent is showing, so none of them can match a visible element."""
        pending = [start]
        # A widget moved while the tree is read (a dialog's content) can be listed under two
        # parents, one inside it; each node is read once.
        seen = set()
        while pending:
            node = pending.pop()
            if node.path in seen or (showing_only and node is not start and not node.has(SHOWING)):
                continue
            seen.add(node.path)
            yield node
            pending.extend(reversed(node.children or []))

    def ancestors(self, node):
        current = self.nodes.get(node.parent) if node.parent else None
        seen = {node.path}
        while current is not None and current.path not in seen:
            seen.add(current.path)
            yield current
            current = self.nodes.get(current.parent) if current.parent else None


CONTROL_ROLES = {int(role) for role in (
    Atspi.Role.PUSH_BUTTON, Atspi.Role.TOGGLE_BUTTON, Atspi.Role.CHECK_BOX, Atspi.Role.RADIO_BUTTON,
    Atspi.Role.SWITCH, Atspi.Role.ENTRY, Atspi.Role.TEXT, Atspi.Role.SLIDER, Atspi.Role.COMBO_BOX,
    Atspi.Role.MENU_ITEM, Atspi.Role.LINK,
)}
CONTAINER_ROLES = {int(Atspi.Role.GROUPING), int(Atspi.Role.PANEL), int(Atspi.Role.FILLER)}


def text_of(tree, nodes):
    """Each node's text, or None for one without the text interface."""
    readable = [node for node in nodes if TEXT in node.interfaces]
    results = tree.call_all([(node.path, TEXT, "GetText", GLib.Variant("(ii)", (0, -1))) for node in readable])
    texts = {node.path: (result[0] if result else None) for node, result in zip(readable, results)}
    return [texts.get(node.path) for node in nodes]


def descendant_text(tree, root):
    nodes = [node for node in tree.descendants(root) if node is not root]
    parts = [value for value in text_of(tree, nodes) if value]
    return " ".join(parts) if parts else None


def control(tree, node):
    """The control an element stands for. An identifier set on a SwiftUI-style view can land on
    the container wrapping its control, so a container stands for the first control inside it."""
    if node.role in CONTAINER_ROLES:
        for child in tree.descendants(node):
            if child is not node and child.role in CONTROL_ROLES:
                return child
    return node


def is_enabled(tree, node):
    return node.has(SENSITIVE) and control(tree, node).has(SENSITIVE)


def print_tree(tree, node, depth=0):
    if depth > 8:
        return
    states = [state.value_nick for state in (Atspi.StateType.SENSITIVE, Atspi.StateType.CHECKED, Atspi.StateType.SELECTED,
                                             Atspi.StateType.FOCUSED, Atspi.StateType.SHOWING)
              if node.has(state_bit(state))]
    print(f"{'  ' * depth}{node.role_name} id={node.accessible_id!r} name={node.name!r} "
          f"action={ACTION in node.interfaces} {' '.join(states)}")
    for child in node.children or []:
        print_tree(tree, child, depth + 1)


def application(bus, pid):
    """The bus name of the application with process `pid`."""
    children = bus.call_all([("org.a11y.atspi.Registry", ROOT_PATH, ACCESSIBLE, "GetChildren", None)])[0]
    names = [bus_name for bus_name, _ in (children or ([],))[0]]
    pids = bus.call_all([
        ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID",
         GLib.Variant("(s)", (bus_name,)))
        for bus_name in names])
    for bus_name, result in zip(names, pids):
        if result and result[0] == pid:
            return bus_name
    return None


def visible(node):
    return node.has(VISIBLE) and node.has(SHOWING)


def x11_windows(pid, frames=None):
    """Each visible app window's content rectangle; `frames`, when given, gets each one's left
    and top shadow margins."""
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
            x, y, width, height = (int(value) for value in matches)
            # Under a compositor GTK draws a window's shadow inside its X window and names that
            # margin (left, right, top, bottom) in _GTK_FRAME_EXTENTS; its widgets start inside it.
            frame = subprocess.run(
                ["xprop", "-id", window_id, "_GTK_FRAME_EXTENTS"],
                check=False, capture_output=True, text=True, env=environment,
            ).stdout.partition("=")[2]
            margins = [int(value) for value in re.findall(r"\d+", frame)]
            left, right, top, bottom = margins if len(margins) == 4 else (0, 0, 0, 0)
            windows[window_id] = [x + left, y + top, width - left - right, height - top - bottom]
            if frames is not None:
                frames[window_id] = (left, top)
    return windows


def extents(tree, nodes):
    """Each node's window-relative rectangle, or None."""
    results = tree.call_all([
        (node.path, COMPONENT, "GetExtents", GLib.Variant("(u)", (int(Atspi.CoordType.WINDOW),))) for node in nodes])
    return [result[0] if result else None for result in results]


def bounds(tree, node, pid):
    # GTK provides window-relative accessibility coordinates. The X11
    # window manager supplies the origin for actual pointer input.
    rect = extents(tree, [node])[0] or (0, 0, 0, 0)
    frames = {}
    windows = x11_windows(pid, frames)
    active = subprocess.run(
        ["xdotool", "getactivewindow"], check=False, capture_output=True, text=True,
    ).stdout.strip()
    if active not in windows:
        return [0, 0, 0, 0]
    x, y, width, height = windows[active]
    popups = [(wx - x, wy - y, ww, wh) for window_id, (wx, wy, ww, wh) in windows.items() if window_id != active]
    nested = nested_popover_origin(tree, node, popups, (width, height), frames[active])
    if nested is not None:
        return [x + nested[0] + rect[0], y + nested[1] + rect[1], rect[2], rect[3]]
    inset = popover_content_inset(tree, node, popups)
    return [x + rect[0] + inset, y + rect[1] + inset, rect[2], rect[3]]


def nested_popover_origin(tree, node, popups, window_size, frame=(0, 0)):
    """For a node inside a popover opened from another popover (a menu in the Scheduled Tasks
    popover), GTK reports the inner popover and its content relative to the outer popover's
    surface, not the window. Its nearest ancestor the size of one of the app's popup windows,
    but not at that window's place, is the inner popover: the content's offset within it is
    kept, and the popup window gives the origin. The outer popover is an ancestor at its own popup
    window's place: without one, a widget in the window that happens to be the size of an open
    popup (a 57 by 17 Recall button below a label's tooltip) is no popover. An ancestor whose
    reported place lies outside the window (the title bar's update buttons, on a surface of their
    own) can't be a widget of the window, so it needs no outer popover. Under a compositor GTK
    reports the window's own popovers from the window's X origin, its shadow frame (`frame`, the
    left and top of _GTK_FRAME_EXTENTS) included, so an outer popover is at its place at either
    origin: the Plugins menu read 14 by 12 pixels off its popup window, its submenu was taken for
    none, and a press on a submenu row landed a thousand pixels to its left. Returns the
    window-relative offset to add to the node's rectangle, content inset included, or None
    outside a nested popover."""
    if not popups:
        return None
    chain = []
    for ancestor in tree.ancestors(node):
        if ancestor.role in WINDOW_ROLES or ancestor is tree.root:
            break
        chain.append(ancestor)
    rects = extents(tree, chain)

    def outside_window(rect):
        return rect[0] < 0 or rect[1] < 0 or rect[0] + rect[2] > window_size[0] + 1 or rect[1] + rect[3] > window_size[1] + 1

    def at_its_place(rect):
        return any(abs(rect[2] - pw) <= 1 and abs(rect[3] - ph) <= 1
                   and any(abs(rect[1] - py - dy) <= 1 and abs(rect[0] - px - dx) <= 8 for dx, dy in {(0, 0), frame})
                   for px, py, pw, ph in popups)

    for index, rect in enumerate(rects):
        if rect is None:
            continue
        if at_its_place(rect):
            return None  # a popover of the window itself
        for px, py, pw, ph in popups:
            if abs(rect[2] - pw) <= 1 and abs(rect[3] - ph) <= 1:
                if outside_window(rect) or any(outer is not None and at_its_place(outer) for outer in rects[index + 1:]):
                    inner_content = rects[index - 1] if index > 0 else None
                    margin_reported = inner_content is not None and inner_content[0] - rect[0] > 1
                    inset = NESTED_POPOVER_CONTENT_INSET if margin_reported else POPOVER_CONTENT_INSET
                    return (px - rect[0] + inset, py - rect[1] + inset)
    return None


# GTK reports a popover itself at its surface's window-relative rectangle, but places the
# widgets inside it without the popover surface's shadow margin, so they read up and left of
# where they're drawn (and hit) by this many pixels (measured on the repository picker and
# repository settings popovers).
POPOVER_CONTENT_INSET = int(os.environ.get("PLAYHOUSE_A11Y_POPOVER_INSET", "9"))
# A popover opened from another popover is placed from its popup window's origin. GTK reports
# some of them with their surface margin between the popover and its content (a Plugins menu
# row's submenu: its content 12 pixels inside it), and the content's offset then already holds it
# where it is drawn: the window inset put a one-row submenu's row 15 pixels below where it was drawn,
# and a press there missed it. Others report their content at the popover's own origin (the
# repository settings' branch menu, a menu button inside a popover) and need the window inset,
# without which a press near a row's edge missed it.
NESTED_POPOVER_CONTENT_INSET = int(os.environ.get("PLAYHOUSE_A11Y_NESTED_POPOVER_INSET", "0"))
WINDOW_ROLES = {int(Atspi.Role.APPLICATION), int(Atspi.Role.FRAME)}


def popover_content_inset(tree, node, popups):
    """The correction for a node inside a popover: an ancestor at the rectangle of one of the
    app's other X11 windows (a popover's surface) holds it."""
    if not popups:
        return 0
    chain = []
    for ancestor in tree.ancestors(node):
        if ancestor.role in WINDOW_ROLES or ancestor is tree.root:
            break
        chain.append(ancestor)
    for rect in extents(tree, chain):
        if rect is not None and any(
                abs(rect[1] - py) <= 1 and abs(rect[3] - ph) <= 1 and abs(rect[0] - px) <= 8 and abs(rect[2] - pw) <= 8
                for px, py, pw, ph in popups):
            return POPOVER_CONTENT_INSET
    return 0


def node_text(tree, node):
    text_value = text_of(tree, [node])[0]
    if text_value is None and not node.name:
        # GTK drops the accessible label of a generic container (macOS reads a
        # group's label), so read the text its descendants show instead.
        text_value = descendant_text(tree, node)
    return text_value


def matches_id(node, identifier):
    """An identifier ending in * matches every identifier with that prefix. `name:<text>` matches
    an element by its accessible name instead (macOS `element(withAccessibilityLabel:)`), for
    GTK's own widgets, such as a file dialog's buttons, that carry no identifier."""
    if identifier.startswith("name:"):
        return (node.name or "") == identifier[len("name:"):]
    actual = node.accessible_id or ""
    if identifier.endswith("*"):
        return actual.startswith(identifier[:-1])
    return actual == identifier


def find_elements(tree, start, identifier, contains=None, first_only=False):
    found = []
    for node in tree.descendants(start, showing_only=True):
        if matches_id(node, identifier) and visible(node) and (
                contains is None or contains in (node_text(tree, node) or node.name or "")):
            found.append(node)
            if first_only:
                break
    return found


def find_element(tree, start, identifier, contains=None):
    found = find_elements(tree, start, identifier, contains, first_only=True)
    return found[0] if found else None


def has_state_at_path(bus, bus_name, path, identifier, state):
    """Checks a known control directly without asking GTK to list its children."""
    actual, states = bus.call_all([
        (bus_name, path, "org.freedesktop.DBus.Properties", "Get", ACCESSIBLE_ID, decode_string_property),
        (bus_name, path, ACCESSIBLE, "GetState", None),
    ])
    flags = packed_states(states[0]) if states else 0
    required = SHOWING | VISIBLE | state
    return bool(actual and actual[0] == identifier and flags & required == required)


def attributes(tree, nodes):
    results = tree.call_all([(node.path, ACCESSIBLE, "GetAttributes", None) for node in nodes])
    return [result[0] if result else {} for result in results]


def describe(tree, node, pid):
    target = control(tree, node)
    own, controls = attributes(tree, [node, target])
    if node.help is None:
        result = tree.call_all([(node.path, "org.freedesktop.DBus.Properties", "Get",
                                 GLib.Variant("(ss)", (ACCESSIBLE, "HelpText")))])[0]
        node.help = result[0] if result else ""
    return {
        "id": node.accessible_id,
        "accessibilityPath": node.path,
        "name": node.name,
        # GTK carries an atom's value in its description (AT-SPI has no value for
        # non-range widgets), and its help in the help text. GTK withholds a description
        # from a role that can't be named (a scroll pane), so the value text attribute
        # `accessibilityValue` also sets stands in for it there.
        "value": node.description or own.get("valuetext") or None,
        "help": node.help or None,
        # A text field's placeholder (macOS `placeholderValue`), which GTK publishes as an attribute.
        "placeholder": controls.get("placeholder-text") or None,
        "text": node_text(tree, node),
        "bounds": bounds(tree, node, pid),
        "enabled": node.has(SENSITIVE) and target.has(SENSITIVE),
        "selected": node.has(SELECTED),
        "checked": target.has(CHECKED),
    }


def character_extents(tree, node, pid, offset):
    """The screen rectangle of the text character at `offset` (counted from the end when
    negative) of a text control, as `bounds` places an element: a GtkTextView scrolls its text
    inside its own allocation, so where its text lies shows only through its characters."""
    count = tree.call_all([(node.path, "org.freedesktop.DBus.Properties", "Get",
                            GLib.Variant("(ss)", (TEXT, "CharacterCount")))])[0]
    count = count[0] if count else 0
    if offset < 0:
        offset = max(count + offset, 0)
    result = tree.call_all([(node.path, TEXT, "GetCharacterExtents",
                             GLib.Variant("(iu)", (offset, int(Atspi.CoordType.WINDOW))))])[0]
    if not result:
        return None
    element = bounds(tree, node, pid)
    rect = extents(tree, [node])[0] or (0, 0, 0, 0)
    # The element's window-relative origin maps to its screen origin; the character shares it.
    return [element[0] - rect[0] + result[0], element[1] - rect[1] + result[1], result[2], result[3]]


def capture(pid, output, window_id=None):
    windows = x11_windows(pid)
    if window_id is not None and window_id not in windows:
        return False
    rectangles = [windows[window_id]] if window_id is not None else windows.values()
    if not rectangles:
        return False
    left = min(x for x, _, _, _ in rectangles)
    top = min(y for _, y, _, _ in rectangles)
    right = max(x + width for x, _, width, _ in rectangles)
    bottom = max(y + height for _, y, _, height in rectangles)
    ImageGrab.grab(bbox=(left, top, right, bottom)).save(output)
    return True


def capture_element(tree, node, pid, output):
    x, y, width, height = bounds(tree, node, pid)
    if width <= 0 or height <= 0:
        return False
    ImageGrab.grab(bbox=(x, y, x + width, y + height)).save(output)
    return True


def main(argv=None, bus=None):
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("pid", type=int)
    args.add_argument("--id")
    args.add_argument("--contains", help="Match only an element whose text contains this.")
    args.add_argument("--role", help="With --all, match only elements of this AT-SPI role (\"progress bar\").")
    args.add_argument("--inside", help="Search only inside the first visible element with this identifier.")
    args.add_argument("--subtree", help="Read only the widget at this AT-SPI path and its descendants.")
    args.add_argument("--each", action="append", help="Print, as one object keyed by identifier, the first visible match of each "
                      "--each identifier, from one read of the tree (a page's many checks without a read each).")
    operation = args.add_mutually_exclusive_group()
    operation.add_argument("--capture")
    args.add_argument("--capture-window", help="Crop the screen to this app-owned X11 window")
    operation.add_argument("--read-visible", action="store_true")
    operation.add_argument("--activate", action="store_true")
    operation.add_argument("--wait-absent", action="store_true")
    operation.add_argument("--tree", action="store_true", help="Print the element's subtree: roles, ids and states.")
    operation.add_argument("--character-extents", type=int, metavar="OFFSET",
                           help="Print the screen rectangle of a text control's character (negative: from the end).")
    operation.add_argument("--all", action="store_true", help="Print every visible match, in tree order.")
    operation.add_argument("--enabled-at-path", help="Check the exact --id at this known AT-SPI path.")
    operation.add_argument("--focused-at-path", help="Check keyboard focus for the exact --id at this known AT-SPI path.")
    options = args.parse_args(argv)
    if not options.id and (options.read_visible or options.activate or options.wait_absent):
        args.error("Reading or activating a visible control requires --id.")
    if path := options.enabled_at_path or options.focused_at_path:
        if not options.id:
            args.error("State queries at a known path require --id.")
        bus = bus or Bus()
        bus_name = application(bus, options.pid)
        state = FOCUSED if options.focused_at_path else SENSITIVE
        print(json.dumps(bool(bus_name and has_state_at_path(bus, bus_name, path, options.id, state))))
        return
    bus = bus or Bus()
    # Allow fresh processes and windows to appear without guessing a startup delay.
    required = options.capture or options.read_visible or options.activate or options.wait_absent
    deadline = time.monotonic() + (20 if required else 0.25)
    while True:
        try:
            if options.capture and not options.id and capture(options.pid, options.capture, options.capture_window):
                return
            bus_name = application(bus, options.pid)
            tree = Tree(bus, bus_name, options.subtree) if bus_name else None
            start = None
            if tree:
                start = tree.node(options.subtree) if options.subtree else tree.root
            if start and options.inside:
                # Searching one element's subtree (a message's text labels, which carry no
                # identifier) reads far fewer nodes than the whole window.
                start = find_element(tree, start, options.inside)
            if start and options.each:
                found = {}
                for node in tree.descendants(start, showing_only=True):
                    for identifier in options.each:
                        if identifier not in found and matches_id(node, identifier) and visible(node):
                            found[identifier] = node
                print(json.dumps({identifier: describe(tree, found[identifier], options.pid) if identifier in found else None
                                  for identifier in options.each}))
                return
            if start and options.id and options.all:
                print(json.dumps([describe(tree, node, options.pid) for node in find_elements(tree, start, options.id, options.contains)
                                  if not options.role or node.role_name == options.role]))
                return
            if start and options.id:
                node = find_element(tree, start, options.id, options.contains)
                if options.wait_absent and node is None:
                    return
                if node and options.tree:
                    print_tree(tree, node)
                    return
                if node and options.character_extents is not None:
                    print(json.dumps(character_extents(tree, node, options.pid, options.character_extents)))
                    return
                if node and options.capture and capture_element(tree, node, options.pid, options.capture):
                    return
                if node and options.activate and node.has(SENSITIVE):
                    if ACTION in node.interfaces:
                        result = tree.call_all([(node.path, ACTION, "DoAction", GLib.Variant("(i)", (0,)))])[0]
                        if result and result[0]:
                            return
                    raise SystemExit(f"Visible control {options.id} cannot be activated.")
                if node and not options.capture and not options.activate and not options.wait_absent:
                    if options.read_visible:
                        text_value = node_text(tree, node)
                        print(text_value if text_value is not None else node.name)
                        return
                    print(json.dumps(describe(tree, node, options.pid)))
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
    print("[]" if options.all else ("{}" if options.each else "null"))


PROFILE = os.environ.get("PLAYHOUSE_LINUX_UI_PROFILE") == "1"


def serve():
    """Answers requests until standard input closes, so a test reads the tree without starting
    Python, importing GTK's bindings and connecting to the accessibility bus for every read.
    Each request is a JSON list of the arguments `main` takes; each answer is one JSON line
    with the exit status and what the read printed, as running the script with them would."""
    bus = None
    for line in sys.stdin:
        output, errors, status = io.StringIO(), io.StringIO(), 0
        started, arguments = time.monotonic(), []
        try:
            if bus is None or bus.connection.is_closed():
                bus = Bus()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
                arguments = json.loads(line)
                bus.batches = bus.calls = 0
                bus.tree_seconds = 0.0
                main(arguments, bus)
        except SystemExit as exit:
            if isinstance(exit.code, str):
                errors.write(exit.code + "\n")
                status = 1
            else:
                status = exit.code or 0
        except Exception as error:  # Report it as a failed read; the next request starts afresh.
            errors.write(f"{type(error).__name__}: {error}\n")
            status = 1
            bus = None
        if PROFILE and bus is not None:
            # With PLAYHOUSE_LINUX_UI_PROFILE=1, how many D-Bus batches (each a wait for the app)
            # and calls each read took, beside the runner's PROFILE line for it.
            print(f"PROFILE-READ {time.monotonic() - started:.3f}s ended={time.time():.1f} tree={bus.tree_seconds:.3f}s batches={bus.batches} calls={bus.calls} "
                  + " ".join(arguments[:3]), file=sys.stderr, flush=True)
        sys.stdout.write(json.dumps({"status": status, "stdout": output.getvalue(), "stderr": errors.getvalue()}) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    if sys.argv[1:] == ["--serve"]:
        serve()
    else:
        main()
