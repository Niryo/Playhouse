#!/usr/bin/env python3
"""Drives the GTK app through the performance scenarios and times them from the app's own log.

Runs inside the dev container as the app user, with the session environment `run.sh` writes
(DISPLAY, the isolated data directory, `$APP`, `$CLI`). The app runs with PLAYHOUSE_LINUX_PERF
set, so it logs each painted frame of every surface, the mapping of watched widgets, main-loop
stalls and a heartbeat on the monotonic clock (see "Performance log" in
Playhouse/Platform/LinuxGtk/shim.h). Input goes straight to the X server through XTest, and its
time is taken just before it is sent, on the same clock, so nothing here polls the screen:

- first:   the first frame any surface painted after the input
- target:  the first frame painted once the scenario's target widget mapped (or unmapped)
- settled: the last frame before the app went quiet: no frame and no stall for `--quiet`
           seconds while the main loop kept beating
- frames:  frames painted between the input and settled; layouts: SwiftCrossUI layout
           computations in them; stall_ms: main-loop time the app spent blocked over 100 ms

Element positions come from the app too: on SIGHUP it writes every watched widget's bounds.
The harness never reads the accessibility tree, because a client reading it makes GTK send a
D-Bus update for every later change to what it read, which slowed everything it measured.

usage: driver.py <fixture.json> <out.json> [--runs N] [--soak-minutes M] [--idle-seconds S]
                 [--only scenario,...]"""
import argparse
import ctypes
import json
import os
import pathlib
import re
import signal
import statistics
import subprocess
import sys
import time
import traceback

SESSION = os.environ["PERF_SESSION"]
LOG = os.path.join(SESSION, "perf.log")
APP_LOG = os.path.join(SESSION, "app.log")
WATCH = ",".join([
    "board-title", "kanban-", "column-", "task-view-title", "conversation-scroll-view", "message-composer",
    "empty-conversation", "back-to-board-button", "chat-sidebar", "linux-app-page", "workspace-settings",
    "close-workspace-settings", "done-archive-panel", "plugin-entry-", "plugin-surface-",
    "plugin-slot-", "agents-", "model-", "composer-model", "scheduled-tasks", "task-title-", "plugins-menu",
    "open-workspace-settings", "new-task-button", "done-archive-button", "close-done-archive-button",
])


# Inside the window, below the board's columns, where a click does nothing.
EMPTY_SPOT = (1600, 1030)


# MARK: X input

class X:
    """Pointer and keyboard input through XTest, flushed at once."""

    def __init__(self):
        self.x11 = ctypes.CDLL("libX11.so.6")
        self.xtst = ctypes.CDLL("libXtst.so.6")
        self.x11.XOpenDisplay.restype = ctypes.c_void_p
        self.x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        self.x11.XFlush.argtypes = [ctypes.c_void_p]
        self.x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.x11.XStringToKeysym.argtypes = [ctypes.c_char_p]
        self.x11.XStringToKeysym.restype = ctypes.c_ulong
        self.x11.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.x11.XKeysymToKeycode.restype = ctypes.c_ubyte
        self.xtst.XTestFakeMotionEvent.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_ulong]
        self.xtst.XTestFakeButtonEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
        self.xtst.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
        self.display = self.x11.XOpenDisplay(None)
        if not self.display:
            raise SystemExit("Couldn't open the X display.")

    def flush(self):
        self.x11.XSync(self.display, 0)

    def move(self, x, y):
        self.xtst.XTestFakeMotionEvent(self.display, -1, int(x), int(y), 0)
        self.flush()

    def button(self, number, press=True, release=True):
        if press:
            self.xtst.XTestFakeButtonEvent(self.display, number, 1, 0)
        if release:
            self.xtst.XTestFakeButtonEvent(self.display, number, 0, 0)
        self.flush()

    def key(self, name):
        code = self.x11.XKeysymToKeycode(self.display, self.x11.XStringToKeysym(name.encode()))
        self.xtst.XTestFakeKeyEvent(self.display, code, 1, 0)
        self.xtst.XTestFakeKeyEvent(self.display, code, 0, 0)
        self.flush()


# MARK: The app's log

class PerfLog:
    def __init__(self, path):
        self.path = path
        self.offset = 0
        self.events = []
        self.partial = ""
        # The watched identifiers mapped now, from the map and unmap events since the app started.
        self.visible = set()

    def poll(self):
        if not os.path.exists(self.path):
            return
        with open(self.path, encoding="utf-8", errors="replace") as handle:
            handle.seek(self.offset)
            data = handle.read()
            self.offset = handle.tell()
        data = self.partial + data
        lines = data.split("\n")
        self.partial = lines.pop()
        for line in lines:
            fields = line.split(" ")
            if len(fields) < 2:
                continue
            try:
                stamp = int(fields[1]) / 1e6
            except ValueError:
                continue
            self.events.append((fields[0], stamp, fields[2:]))
            if fields[0] == "start":
                self.visible.clear()
            elif fields[0] == "map" and len(fields) > 2:
                self.visible.add(fields[2])
            elif fields[0] == "unmap" and len(fields) > 2:
                self.visible.discard(fields[2])

    def since(self, start, kinds=None):
        return [event for event in self.events if event[1] >= start and (kinds is None or event[0] in kinds)]

    @staticmethod
    def first_window_paint(events, after_index):
        return next((stamp for kind, stamp, fields in events[after_index + 1:]
                     if kind == "render" and fields[0] == "toplevel"), None)

    def last(self, kind):
        for event in reversed(self.events):
            if event[0] == kind:
                return event
        return None


def verify_gpu(pid):
    # X11 DRI3 can pass a primary DRM fd instead of a render node. Accept
    # that path only with kernel evidence of rendering by this client.
    proc = pathlib.Path(f"/proc/{pid}")
    for fd in (proc / "fd").iterdir():
        node = os.path.realpath(fd)
        if node.startswith("/dev/dri/renderD"):
            print(f"App render node: {node}", flush=True)
            return
        if not node.startswith("/dev/dri/card"):
            continue
        try:
            info = (proc / "fdinfo" / fd.name).read_text()
        except FileNotFoundError:
            continue  # The app closed this descriptor during enumeration.
        for line in info.splitlines():
            if line.startswith("drm-engine-render:"):
                fields = line.split()
                if len(fields) == 3 and fields[2] == "ns" and int(fields[1]) > 0:
                    print(f"App GPU: {node} {line}", flush=True)
                    return
    raise RuntimeError("No app render node or measured DRM render activity")


class Session:
    def __init__(self, options, fixture):
        self.options = options
        self.fixture = fixture
        self.x = X()
        self.log = PerfLog(LOG)
        self.app = None
        self.pid = None
        self.window = None

    # The app process

    def launch(self):
        self.stop()
        environment = dict(os.environ, PLAYHOUSE_LINUX_PERF=LOG, PLAYHOUSE_LINUX_PERF_WATCH=WATCH)
        self.log.poll()
        started = time.monotonic()
        with open(APP_LOG, "a") as output:
            self.app = subprocess.Popen([os.environ["APP"]], env=environment, stdout=output, stderr=subprocess.STDOUT,
                                        stdin=subprocess.DEVNULL, start_new_session=True)
        self.pid = self.app.pid
        return started

    def stop(self):
        if self.app and self.app.poll() is None:
            self.app.terminate()
            try:
                self.app.wait(10)
            except subprocess.TimeoutExpired:
                self.app.kill()
                self.app.wait()
        self.app = None
        subprocess.run([os.environ["CLI"], "daemon", "shutdown"], capture_output=True, timeout=60)
        # Every process of this session's build goes with it: the daemon, and an app another run
        # left, which would keep the application ID and stop this one registering.
        subprocess.run(["pkill", "-f", os.path.join(SESSION, "bin/playhouse-daemon")], capture_output=True)
        subprocess.run(["pkill", "-f", f"^{os.environ['APP']}$"], capture_output=True)
        self.window = None

    def daemon_pid(self):
        found = subprocess.run(["pgrep", "-f", os.path.join(SESSION, "bin/playhouse-daemon")], capture_output=True, text=True).stdout.split()
        return int(found[0]) if found else None

    # Lookups

    def window_origin(self):
        """Where the app's main window sits on the screen (its largest visible X window)."""
        if not self.window:
            best = None
            for window in subprocess.run(["xdotool", "search", "--onlyvisible", "--pid", str(self.pid)],
                                         capture_output=True, text=True).stdout.split():
                # The client window's own corner; xdotool's geometry includes the title bar.
                output = subprocess.run(["xwininfo", "-id", window], capture_output=True, text=True).stdout
                values = {key.strip(): value.strip() for key, _, value in (line.partition(":") for line in output.splitlines())}
                # Under a compositor, GTK draws its window's shadow inside the X window and names that
                # margin in _GTK_FRAME_EXTENTS (left, right, top, bottom); the widgets start inside it.
                extents = subprocess.run(["xprop", "-id", window, "_GTK_FRAME_EXTENTS"], capture_output=True, text=True).stdout
                margins = [int(value) for value in re.findall(r"\d+", extents.partition("=")[2])] if "=" in extents else []
                left, right, top, bottom = margins if len(margins) == 4 else (0, 0, 0, 0)
                width, height = int(values.get("Width", 0)) - left - right, int(values.get("Height", 0)) - top - bottom
                area = width * height
                if not best or area > best[0]:
                    best = (area, int(values.get("Absolute upper-left X", 0)) + left, int(values.get("Absolute upper-left Y", 0)) + top,
                            width, height)
            self.window = best and (best[1], best[2])
            self.window_size = best and (best[3], best[4])
        if not self.window and os.getenv("PERF_NATIVE_GL") == "1":
            raise RuntimeError("Cannot locate native Playhouse window")
        return self.window or (0, 0)

    def visible_center(self, element):
        """The center of the part of `element` inside the main window. A column taller than the
        board's viewport reaches far below the window, and its own center would put the pointer
        off the window: the wheel then reached the desktop, where openbox switches desktops."""
        x, y, width, height = element["bounds"]
        left, top = self.window_origin()
        if not getattr(self, "window_size", None):
            return self.center(element)
        right, bottom = left + self.window_size[0], top + self.window_size[1]
        x0, x1 = max(x, left), min(x + width, right)
        y0, y1 = max(y, top), min(y + height, bottom)
        return (x0 + x1) / 2, (y0 + y1) / 2

    def locate(self, *identifiers, timeout=60):
        """The watched controls' positions on the screen. On SIGHUP the app writes the current
        bounds of every mapped watched widget (`where`, then `located`), so the harness never
        reads the accessibility tree: a client reading it makes GTK send a D-Bus update for
        every change to what it has read, which slowed every scenario it timed."""
        self.log.poll()
        asked = time.monotonic()
        os.kill(self.pid, signal.SIGHUP)
        deadline = asked + timeout
        while time.monotonic() < deadline:
            self.log.poll()
            done = next((event for event in reversed(self.log.events) if event[0] == "located" and event[1] >= asked), None)
            if done:
                break
            time.sleep(0.05)
        else:
            return [None for _ in identifiers]
        found = {}
        for kind, stamp, fields in self.log.events:
            if kind == "where" and stamp == done[1] and len(fields) >= 6 and int(fields[3]) > 0 and fields[5].endswith("Window"):
                found.setdefault(fields[0], [int(fields[1]), int(fields[2]), int(fields[3]), int(fields[4])])
        left, top = self.window_origin()
        return [{"id": identifier, "bounds": [found[identifier][0] + left, found[identifier][1] + top, found[identifier][2], found[identifier][3]]}
                if identifier in found else None for identifier in identifiers]

    def shown(self, identifier):
        self.log.poll()
        return identifier in self.log.visible

    def wait_shown(self, identifier, timeout=60, absent=False):
        """Waits for a watched widget to be mapped (or unmapped), from the app's log."""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.shown(identifier) != absent:
                return
            time.sleep(0.05)
        raise RuntimeError(f"{identifier} never {'left' if absent else 'showed'}")

    def wait_for(self, identifier, timeout=30):
        """A control's position: for a watched one, once it shows."""
        if any(identifier.startswith(prefix) for prefix in WATCH.split(",")):
            self.wait_shown(identifier, timeout)
        element = self.locate(identifier)[0]
        if not element:
            raise RuntimeError(f"No visible {identifier}")
        return element

    @staticmethod
    def center(element):
        x, y, width, height = element["bounds"]
        return x + width / 2, y + height / 2

    # Waiting and timing

    def wait_quiet(self, quiet=1.0, timeout=60):
        """Waits until nothing painted and nothing stalled for `quiet` seconds, so a scenario
        starts from a still screen."""
        start = time.monotonic()
        while time.monotonic() - start < timeout:
            self.log.poll()
            now = time.monotonic()
            activity = [event[1] if event[0] != "stall" else int(event[2][0]) / 1e6
                        for event in self.log.since(now - quiet - 0.2, {"render", "stall"})]
            if (not activity or now - max(activity) >= quiet) and self.beating(now):
                return
            time.sleep(0.05)

    def beating(self, now):
        """The main loop beat on time for the last half second (every 250 ms when free)."""
        beats = [event[1] for event in self.log.since(now - 0.6, {"beat"})]
        return len(beats) >= 2 and beats[-1] >= now - 0.3

    def measure(self, act, target=None, popup=False, timeout=60, quiet=None, may_paint_nothing=False):
        """Times `act` (which sends the input) to the frames that followed."""
        quiet = quiet or self.options.quiet
        self.log.poll()
        started = time.monotonic()
        act()
        sent = time.monotonic()
        result = {"timed_out": False}
        target_index = None
        target_paint_time = None
        while True:
            time.sleep(0.02)
            self.log.poll()
            now = time.monotonic()
            events = self.log.since(started)
            renders = [event for event in events if event[0] == "render"]
            if target and target_index is None:
                kind, name = ("unmap", target[1:]) if target.startswith("-") else ("map", target)
                target_index = next((index for index, event in enumerate(events)
                                     if event[0] == kind and event[2] and event[2][0] == name), None)
            if target_index is not None and target_paint_time is None:
                target_paint_time = self.log.first_window_paint(events, target_index)
            popup_renders = [event for event in renders if self.is_menu(event)]
            # An input that may change nothing (a wheel over a column that already shows all of it)
            # has settled once nothing painted for `quiet` after it: an idle window paints no
            # other frame to wait for.
            ready = (renders or may_paint_nothing) and (not target or target_paint_time is not None) and (not popup or popup_renders)
            stalls = [event for event in events if event[0] == "stall"]
            activity = max([sent if may_paint_nothing else started] + [event[1] for event in renders] + [int(event[2][0]) / 1e6 for event in stalls])
            if ready and now - activity >= quiet and self.beating(now):
                break
            if now - started > timeout:
                result["timed_out"] = True
                break
        renders = [event for event in self.log.since(started, {"render"}) if event[1] <= activity + 1e-6]
        stalls = [event for event in self.log.since(started, {"stall"})]
        milliseconds = lambda stamp: round((stamp - started) * 1000, 1)
        result.update({
            "input_ms": round((sent - started) * 1000, 1),
            "first": milliseconds(renders[0][1]) if renders else None,
            "settled": milliseconds(renders[-1][1]) if renders else None,
            "frames": len(renders),
            "layouts": sum(int(event[2][3]) for event in renders if len(event[2]) > 3),
            # GTK's own share of the frames: measure and allocate, then snapshot and render.
            "gtk_layout_ms": round(sum(int(event[2][6]) for event in renders if len(event[2]) > 7) / 1000, 1),
            "paint_ms": round(sum(int(event[2][7]) for event in renders if len(event[2]) > 7) / 1000, 1),
            "stall_ms": round(sum((int(event[2][0]) / 1e6 - event[1]) * 1000 for event in stalls), 1),
        })
        if target_index is not None:
            target_time = events[target_index][1]
            first_after = next((event[1] for event in events[target_index + 1:] if event[0] == "render"), target_time)
            result["target"] = milliseconds(first_after)
            if target_paint_time is not None:
                result["target_paint"] = milliseconds(target_paint_time)
        if popup:
            popup_renders = [event for event in renders if self.is_menu(event)]
            mapped = next((event for event in self.log.since(started, {"surface", "surface-mapped"}) if self.is_menu(event)), None)
            result["popup_first"] = milliseconds(popup_renders[0][1]) if popup_renders else None
            result["popup_mapped"] = milliseconds(mapped[1]) if mapped else None
        return result

    @staticmethod
    def is_menu(event):
        """A popup other than a tooltip (hovering the target before the click shows one)."""
        return len(event[2]) > 1 and event[2][0] == "popup" and event[2][1] != "GtkTooltipWindow"

    # Input helpers

    def hover(self, element, settle=True):
        self.x.move(*self.center(element))
        if settle:
            self.wait_quiet()

    def press_until(self, find, measure, worked):
        """Hovers what `find` returns and measures the press; when the press shows nothing
        (GTK loses a press after a popover closes on the large board, see "lost presses" in
        docs/linux-performance.md), presses once more and counts the lost press."""
        for attempt in range(2):
            self.hover(find())
            result = measure()
            if worked(result) or attempt:
                result["lost_presses"] = attempt
                return result
            self.wait_quiet()

    def press(self, button=1):
        return lambda: self.x.button(button)

    OVERLAYS = ("back-to-board-button", "close-workspace-settings", "done-archive-panel", "chat-sidebar")

    def on_board(self):
        return self.shown("board-title") and not any(self.shown(name) for name in self.OVERLAYS)

    def ensure_board(self):
        """Returns to the board from whatever screen a scenario left, by the screen's own control."""
        for _ in range(4):
            if self.on_board():
                return
            close = {"back-to-board-button": "back-to-board-button", "close-workspace-settings": "close-workspace-settings",
                     "done-archive-panel": "close-done-archive-button", "chat-sidebar": "chat-sidebar-button"}
            control = next((close[name] for name in self.OVERLAYS if self.shown(name)), None)
            element = self.locate(control)[0] if control else None
            if element:
                self.x.move(*self.center(element))
                self.x.button(1)
            else:
                self.x.key("Escape")
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline and not self.on_board():
                time.sleep(0.1)
            self.wait_quiet()
        if not self.on_board():
            raise RuntimeError("Couldn't return to the board")

    def park_pointer(self):
        """Moves the pointer onto the window's empty app bar, where nothing hovers."""
        self.x.move(900, 15)


# MARK: Resources

def cpu_seconds(pid):
    with open(f"/proc/{pid}/stat") as handle:
        fields = handle.read().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")


def status_value(pid, key):
    with open(f"/proc/{pid}/status") as handle:
        for line in handle:
            if line.startswith(key + ":"):
                return int(line.split()[1])
    return None


def gtk_warnings(path):
    counts = {}
    pattern = re.compile(r"\b((?:Gtk|Gdk|GLib|GLib-GObject|Gsk|Pango|GLib-GIO)-(?:WARNING|CRITICAL)) \*\*: [0-9:.]+: (.*)")
    if not os.path.exists(path):
        return counts
    with open(path, errors="replace") as handle:
        for line in handle:
            match = pattern.search(line)
            if match:
                message = re.sub(r"0x[0-9a-f]+", "0x…", match.group(2))
                message = re.sub(r"\d+", "N", message)[:140]
                key = f"{match.group(1)}: {message}"
                counts[key] = counts.get(key, 0) + 1
    return counts


# MARK: Scenarios

class Scenarios:
    def __init__(self, session):
        self.s = session
        fixture = session.fixture
        self.short = fixture["short"]
        self.long = fixture["long"]
        self.card = fixture["card"]

    def cold_start(self):
        s = self.s
        started = s.launch()
        result = {}
        deadline = started + 60
        board_mapped = None
        while time.monotonic() < deadline:
            time.sleep(0.05)
            s.log.poll()
            events = s.log.since(started)
            marks = {event[2][0]: event[1] for event in events if event[0] == "mark"}
            maps = {}
            for event in events:
                if event[0] == "map" and event[2]:
                    maps.setdefault(event[2][0], event[1])
            board_mapped = maps.get("board-title")
            sidebar = [maps.get(name) for name in ("plugin-entry-scheduled-tasks",) if maps.get(name)]
            if board_mapped and sidebar and "plugins-loaded" in marks:
                break
        if board_mapped:
            s.wait_quiet(timeout=30)
        s.log.poll()
        events = s.log.since(started)
        renders = [event for event in events if event[0] == "render"]
        ms = lambda stamp: round((stamp - started) * 1000, 1) if stamp else None
        map_indexes = {}
        for index, event in enumerate(events):
            if event[0] == "map" and event[2]:
                map_indexes.setdefault(event[2][0], index)

        def first_paint_of(watched):
            index = map_indexes.get(watched)
            return s.log.first_window_paint(events, index) if index is not None else None

        marks = {event[2][0]: event[1] for event in events if event[0] == "mark"}
        start_line = next((event for event in events if event[0] == "start"), None)
        agents = next((name for name in map_indexes if name.startswith(("plugin-entry-agents", "agents-"))), None)
        board_first_paint = first_paint_of("board-title")
        result = {
            "timed_out": board_first_paint is None,
            "process_to_log": ms(start_line[1]) if start_line else None,
            "window_first_paint": ms(s.log.first_window_paint(events, -1)),
            "lifecycle_ready": ms(marks.get("lifecycle-ready")),
            "board_first_paint": ms(board_first_paint),
            "plugins_loaded": ms(marks.get("plugins-loaded")),
            "sidebar_scheduled_tasks": ms(first_paint_of("plugin-entry-scheduled-tasks")),
            "sidebar_agents_info": ms(first_paint_of(agents)),
            "settled": ms(renders[-1][1]) if renders else None,
            "frames": len(renders),
        }
        return result

    def open_conversation(self, task):
        s = self.s
        s.ensure_board()
        s.hover(s.wait_for(f"task-title-{task['id']}"))
        result = s.measure(s.press(), target="back-to-board-button", timeout=30)
        result["lost_presses"] = int(result["timed_out"] and "target" not in result)
        if not result["timed_out"]:
            s.wait_shown("conversation-scroll-view")
        return result

    def back_to_board(self):
        s = self.s
        back = s.wait_for("back-to-board-button")
        s.hover(back)
        return s.measure(s.press(), target="-back-to-board-button")

    def chat(self):
        s = self.s
        s.ensure_board()
        button = s.wait_for("chat-sidebar-button")
        s.hover(button)
        opened = s.measure(s.press(), target="chat-sidebar")
        if opened["timed_out"]:
            return {"chat_open": opened}
        button = s.wait_for("chat-sidebar-button")
        s.hover(button)
        closed = s.measure(s.press(), target="-chat-sidebar")
        return {"chat_open": opened, "chat_close": closed}

    def settings(self):
        s = self.s
        s.ensure_board()
        button = s.wait_for("open-workspace-settings")
        s.hover(button)
        opened = s.measure(s.press(), target="close-workspace-settings")
        if opened["timed_out"]:
            return {"settings_open": opened}
        close = s.wait_for("close-workspace-settings")
        s.hover(close)
        closed = s.measure(s.press(), target="-close-workspace-settings")
        return {"settings_open": opened, "settings_close": closed}

    def new_task(self):
        s = self.s
        s.ensure_board()
        button = s.wait_for("new-task-button")
        s.hover(button)
        result = s.measure(s.press(), target="message-composer")
        result["composer_first"] = result.get("target_paint")
        if not result["timed_out"]:
            s.wait_shown("message-composer")
            s.ensure_board()
        return result

    def done_archive(self):
        s = self.s
        s.ensure_board()
        button = s.wait_for("done-archive-button")
        s.hover(button)
        opened = s.measure(s.press(), target="done-archive-panel")
        if not opened["timed_out"]:
            s.ensure_board()
        return opened

    def popup(self, find, button=1, prepare=None):
        s = self.s
        if prepare:
            prepare()
        result = s.press_until(find, lambda: s.measure(s.press(button), popup=True, timeout=30),
                               lambda result: result.get("popup_first") is not None)
        # Closed as a person closes it, by a click on empty board space: after Escape, GTK lost
        # or delayed the next press on the large board (docs/linux-ui-porting.md describes
        # lost presses after a popover closes).
        point = EMPTY_SPOT
        if os.environ.get("PERF_NATIVE_GL") == "1":
            left, top = s.window_origin()
            if not s.window_size:
                raise RuntimeError("Cannot locate the native window for popup dismissal")
            width, height = s.window_size
            point = (left + width - 20, top + height - 20)
        s.x.move(*point)
        s.wait_quiet()
        s.x.button(1)
        s.wait_quiet()
        s.park_pointer()
        s.wait_quiet()
        return result

    def card_menu(self):
        self.s.ensure_board()
        return self.popup(lambda: self.s.wait_for(f"task-title-{self.card['id']}"), button=3)

    def plugins_menu(self):
        self.s.ensure_board()
        return self.popup(lambda: self.s.wait_for("plugins-menu"))

    def scheduled_popover(self):
        self.s.ensure_board()
        return self.popup(lambda: self.s.wait_for("plugin-entry-scheduled-tasks"))

    def model_picker(self):
        return self.popup(lambda: self.s.wait_for("model-picker-menu"))

    def scroll(self, element, notches=10, span=0.2, down=True):
        s = self.s
        s.x.move(*s.visible_center(element))
        s.wait_quiet()
        button = 5 if down else 4
        times = []

        def wheel():
            for index in range(notches):
                s.x.button(button)
                times.append(time.monotonic())
                if index < notches - 1:
                    time.sleep(span / (notches - 1))

        result = s.measure(wheel, may_paint_nothing=True)
        # The first notch goes out as the measurement starts, so the last one is this far in.
        after = result["settled"] - (times[-1] - times[0]) * 1000 if result["settled"] is not None else None
        # Nothing painted after the last notch: the view was already at that end.
        result["after_last_input"] = round(after, 1) if after is not None and after >= 0 else None
        return result

    def scroll_to_top(self, element):
        """Puts a column back at its top, so its cards are where they were read."""
        s = self.s
        s.x.move(*s.visible_center(element))
        for _ in range(60):
            s.x.button(4)
        s.wait_quiet(quiet=2.0, timeout=120)

    def keystroke(self):
        s = self.s
        composer = s.wait_for("message-composer")
        s.hover(composer, settle=False)
        s.x.button(1)
        s.wait_quiet()
        typed = s.measure(lambda: s.x.key("a"), quiet=0.4)
        erased = s.measure(lambda: s.x.key("BackSpace"), quiet=0.4)
        return typed, erased

    def idle(self, seconds):
        s = self.s
        s.park_pointer()
        s.wait_quiet()
        os.kill(s.pid, signal.SIGUSR1)
        daemon = s.daemon_pid()
        app_before, daemon_before = cpu_seconds(s.pid), cpu_seconds(daemon) if daemon else 0
        start = time.monotonic()
        time.sleep(seconds)
        elapsed = time.monotonic() - start
        app_after, daemon_after = cpu_seconds(s.pid), cpu_seconds(daemon) if daemon else 0
        os.kill(s.pid, signal.SIGUSR2)
        time.sleep(0.3)
        return {
            "app_cpu_pct": round((app_after - app_before) / elapsed * 100, 2),
            "daemon_cpu_pct": round((daemon_after - daemon_before) / elapsed * 100, 2) if daemon else None,
        }


def summarize(values):
    values = sorted(value for value in values if value is not None)
    if not values:
        return None
    p90_index = min(len(values) - 1, max(0, int(round(0.9 * (len(values) - 1) + 0.4999))))
    return {"median": round(statistics.median(values), 1), "p90": round(values[p90_index], 1), "n": len(values),
            "min": values[0], "max": values[-1]}


def summarize_scenarios(raw):
    summary = {}
    for name, runs in raw.items():
        errors = [run for run in runs if "error" in run]
        timeouts = [run for run in runs if "error" not in run and run.get("timed_out")]
        complete = [run for run in runs if "error" not in run and not run.get("timed_out")]
        keys = sorted({
            key for run in complete for key, value in run.items()
            if isinstance(value, (int, float)) and not isinstance(value, bool)
        })
        summary[name] = {key: summarize([run.get(key) for run in complete]) for key in keys}
        summary[name]["errors"] = len(errors)
        summary[name]["timeouts"] = len(timeouts)
    return summary


def write_results(options, fixture, raw, resources):
    warnings = gtk_warnings(APP_LOG)
    with open(options.out, "w") as handle:
        json.dump({"fixture": fixture, "runs": options.runs, "summary": summarize_scenarios(raw),
                   "raw": raw, "resources": resources,
                   "gtk_warnings": {"total": sum(warnings.values()), "by_message": warnings}},
                  handle, indent=2)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("fixture")
    parser.add_argument("out")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--soak-minutes", type=float, default=10)
    parser.add_argument("--idle-seconds", type=float, default=30)
    parser.add_argument("--quiet", type=float, default=0.5)
    parser.add_argument("--only", default="")
    options = parser.parse_args()
    with open(options.fixture) as handle:
        fixture = json.load(handle)
    session = Session(options, fixture)
    scenarios = Scenarios(session)
    only = set(filter(None, options.only.split(",")))
    wanted = lambda name: not only or name in only
    raw = {}

    def record(name, value):
        raw.setdefault(name, []).append(value)
        print(f"{name}: {json.dumps(value)}", flush=True)

    def guarded(name, function):
        try:
            return function()
        except Exception as error:  # One broken scenario mustn't lose the others' numbers.
            traceback.print_exc()
            shot = os.path.join(SESSION, f"error-{name}-{len(raw.get(name, []))}.png")
            try:
                if os.getenv("PERF_NATIVE") == "1":
                    raise PermissionError("No whole-desktop capture on a shared seat")
                from PIL import ImageGrab
                ImageGrab.grab().save(shot)
            except Exception:
                shot = None
            record(name, {"error": f"{type(error).__name__}: {error}", "screenshot": shot})
            return None

    resources = {}
    try:
        launch = None
        if wanted("cold_start"):
            for _ in range(options.runs):
                launch = scenarios.cold_start()
                record("cold_start", launch)
        if launch is None:
            launch = scenarios.cold_start()
            if launch["timed_out"]:
                record("cold_start", launch)
        elif launch["timed_out"] and only != {"cold_start"}:
            # Preserve the failed sample. Give the other measurements a fresh window.
            launch = scenarios.cold_start()
            if launch["timed_out"]:
                record("startup_recovery", launch)
        if launch["timed_out"]:
            return 1
        if os.environ.get("PERF_NATIVE_GL") == "1":
            verify_gpu(session.pid)

        # Every board control the scenarios press, in one read of the tree.
        session.locate("chat-sidebar-button", "open-workspace-settings", "new-task-button", "done-archive-button",
                       "plugins-menu", "plugin-entry-scheduled-tasks", *[f"task-title-{task['id']}" for task in
                                                                         (scenarios.short, scenarios.long, scenarios.card)])
        session.wait_quiet()
        resources["rss_after_start_kb"] = status_value(session.pid, "VmRSS")
        resources["threads_after_start"] = status_value(session.pid, "Threads")
        daemon = session.daemon_pid()
        resources["daemon_rss_after_start_kb"] = status_value(daemon, "VmRSS") if daemon else None
        for _ in range(options.runs):
            if wanted("open_conversation") or wanted("back_to_board"):
                opened = guarded("open_conversation", lambda: scenarios.open_conversation(scenarios.short))
                if opened:
                    record("open_conversation", opened)
                if opened and not opened["timed_out"]:
                    back = guarded("back_to_board", scenarios.back_to_board)
                    if back:
                        record("back_to_board", back)
            if wanted("chat"):
                both = guarded("chat_open", scenarios.chat)
                if both:
                    for key, value in both.items():
                        record(key, value)
            if wanted("settings"):
                both = guarded("settings_open", scenarios.settings)
                if both:
                    for key, value in both.items():
                        record(key, value)
            if wanted("new_task"):
                value = guarded("new_task", scenarios.new_task)
                if value:
                    record("new_task", value)
            if wanted("done_archive"):
                value = guarded("done_archive", scenarios.done_archive)
                if value:
                    record("done_archive", value)
            for name, function in (("card_menu", scenarios.card_menu), ("plugins_menu", scenarios.plugins_menu),
                                   ("scheduled_popover", scenarios.scheduled_popover)):
                if wanted(name):
                    value = guarded(name, function)
                    if value:
                        record(name, value)
        # After the other board scenarios, which press cards a scrolled column would move.
        if wanted("scroll_board"):
            session.ensure_board()
            # Review: on screen at both sizes, and 40 tasks tall on the large board.
            column = session.locate("column-review")[0]
            if column:
                for _ in range(options.runs):
                    for down in (True, False):
                        value = guarded("scroll_board", lambda: scenarios.scroll(column, down=down))
                        if value:
                            record("scroll_board", value)
                scenarios.scroll_to_top(column)
        # Conversation scenarios: the short conversation, then the long one.
        for label, task in (("short", scenarios.short), ("long", scenarios.long)):
            if not (wanted("keystroke") or wanted("model_picker") or wanted("scroll_transcript") or wanted("open_conversation") or wanted("idle")):
                break
            open_case = f"open_conversation_{label}"
            open_runs = max(1, options.runs) if label == "long" and wanted("open_conversation") else 1
            for _ in range(open_runs):
                opened = guarded(open_case, lambda: scenarios.open_conversation(task))
                if label == "long" and opened:
                    record(open_case, opened)
            if not opened or opened["timed_out"]:
                continue
            for _ in range(options.runs):
                if wanted("keystroke"):
                    keys = guarded(f"keystroke_{label}", scenarios.keystroke)
                    if keys:
                        record(f"keystroke_{label}", keys[0])
                        record(f"backspace_{label}", keys[1])
                if wanted("model_picker"):
                    value = guarded("model_picker", scenarios.model_picker)
                    if value:
                        record("model_picker", value)
                if label == "long" and wanted("scroll_transcript"):
                    transcript = session.wait_for("conversation-scroll-view")
                    for down in (False, True):
                        value = guarded("scroll_transcript", lambda: scenarios.scroll(transcript, down=down))
                        if value:
                            record("scroll_transcript", value)
            if label == "long" and wanted("idle"):
                for _ in range(options.runs):
                    record("idle_conversation", scenarios.idle(options.idle_seconds))
            session.ensure_board()
        if wanted("idle"):
            session.ensure_board()
            for _ in range(options.runs):
                record("idle_board", scenarios.idle(options.idle_seconds))
        if wanted("soak") and options.soak_minutes > 0:
            # Scripted navigation for --soak-minutes, with the app's RSS after every loop, so the
            # growth per minute survives even an app the OOM killer ends.
            started = time.monotonic()
            deadline = started + options.soak_minutes * 60
            loops, series = 0, []
            steps = (lambda: scenarios.open_conversation(scenarios.short), scenarios.back_to_board,
                     scenarios.settings, scenarios.chat, scenarios.new_task, scenarios.card_menu,
                     lambda: scenarios.open_conversation(scenarios.long), scenarios.back_to_board)
            while time.monotonic() < deadline and session.app.poll() is None:
                for step in steps:
                    if time.monotonic() >= deadline or session.app.poll() is not None:
                        break
                    guarded("soak_step", step)
                loops += 1
                if session.app.poll() is None:
                    series.append([round(time.monotonic() - started), status_value(session.pid, "VmRSS")])
            resources["soak_loops"] = loops
            resources["soak_minutes"] = round((time.monotonic() - started) / 60, 1)
            resources["soak_rss_series_kb"] = series
            if session.app.poll() is not None:
                resources["soak_app_exit"] = session.app.returncode
            else:
                guarded("soak_step", session.ensure_board)
                session.wait_quiet()
                resources["rss_after_soak_kb"] = status_value(session.pid, "VmRSS")
                resources["threads_after_soak"] = status_value(session.pid, "Threads")
            if len(series) >= 2:
                resources["soak_rss_growth_mb_per_min"] = round((series[-1][1] - series[0][1]) / 1024 / max((series[-1][0] - series[0][0]) / 60, 0.1), 1)
            daemon = session.daemon_pid()
            resources["daemon_rss_after_soak_kb"] = status_value(daemon, "VmRSS") if daemon else None
    finally:
        try:
            session.stop()
        finally:
            write_results(options, fixture, raw, resources)
    expected_outputs = {
        "cold_start": ("cold_start",),
        "open_conversation": ("open_conversation", "open_conversation_long"),
        "back_to_board": ("back_to_board",),
        "chat": ("chat_open", "chat_close"),
        "settings": ("settings_open", "settings_close"),
        "new_task": ("new_task",),
        "done_archive": ("done_archive",),
        "card_menu": ("card_menu",),
        "plugins_menu": ("plugins_menu",),
        "scheduled_popover": ("scheduled_popover",),
        "scroll_board": ("scroll_board",),
        "keystroke": ("keystroke_short", "keystroke_long"),
        "model_picker": ("model_picker",),
        "scroll_transcript": ("scroll_transcript",),
        "idle": ("idle_board", "idle_conversation"),
    }
    missing = {name for scenario, outputs in expected_outputs.items() if wanted(scenario)
               for name in outputs if not raw.get(name)}
    if wanted("soak") and options.soak_minutes > 0 and not resources.get("soak_loops"):
        missing.add("soak")
    if missing:
        print(f"Missing requested measurements: {', '.join(sorted(missing))}", file=sys.stderr)
    return int(bool(missing) or (not raw and not resources.get("soak_loops")) or "soak_app_exit" in resources or any(
        "error" in sample or sample.get("timed_out") for samples in raw.values() for sample in samples
    ))


if __name__ == "__main__":
    raise SystemExit(main())
