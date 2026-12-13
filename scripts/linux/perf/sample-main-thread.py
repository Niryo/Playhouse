#!/usr/bin/env python3
"""Samples a process's main thread with lldb, for the performance harness's hotspot report.

Runs inside a sidecar container that shares the dev container's PID namespace (in-container
ptrace is blocked by Yama); `profile.sh` starts it. Every `--interval` seconds it stops the
process, records the main thread's stack and lets it run on, for `--seconds`. Samples taken
while the main loop waits for events (g_main_context_iterate polling) count as idle. Prints
the hottest functions by inclusive and by self samples, and writes every stack to `--out`
(one line per sample, frames root first, `;`-separated, the folded format flame graph tools
read).

usage: sample-main-thread.py <pid> --seconds 20 [--interval 0.02] [--out stacks.folded]"""
import argparse
import os
import collections
import re
import sys
import time

import lldb

IDLE = ("g_poll", "poll", "__poll", "ppoll", "g_main_context_poll")
# Each busy sample counts toward the first category one of its frames matches.
CATEGORIES = [
    ("AT-SPI accessibility bridge (D-Bus)", re.compile(r"g_dbus_|gtk_at_spi|atspi")),
    ("SwiftCrossUI layout (computeLayout)", re.compile(r"computeLayout|computeStackLayout")),
    ("SwiftCrossUI update (body, node updates)", re.compile(r"bottomUpUpdate|\.body\.getter|ViewGraphNode\.update|ViewGraphNode\.init|ErasedViewGraphNode")),
    ("SwiftCrossUI commit", re.compile(r"\.commit<|\.commit\(")),
    ("GSK rendering and snapshots", re.compile(r"gsk_|gtk_widget_snapshot|gtk_snapshot")),
    ("GTK measure and allocate", re.compile(r"gtk_widget_measure|gtk_widget_allocate|gtk_layout_manager|size_allocate")),
    ("Pango text", re.compile(r"pango_")),
]


def short(name):
    if not name:
        return "?"
    name = re.sub(r"\(.*\)$", "", name)
    name = re.sub(r"^(static |merged |generic specialization <.*?> of |closure #\d+ .*? in )", "", name)
    return name[:160]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("pid", type=int)
    parser.add_argument("--seconds", type=float, default=20)
    parser.add_argument("--interval", type=float, default=0.02)
    parser.add_argument("--out")
    parser.add_argument("--top", type=int, default=40)
    options = parser.parse_args()

    debugger = lldb.SBDebugger.Create()
    debugger.SetAsync(True)
    # The sidecar sees the app's files only through its /proc root.
    root = f"/proc/{options.pid}/root"
    executable = os.path.realpath(f"/proc/{options.pid}/exe")
    for directory in ("/usr/lib/aarch64-linux-gnu", "/usr/lib/x86_64-linux-gnu", "/usr/lib/swift/linux", "/lib/aarch64-linux-gnu",
                      os.path.dirname(executable)):
        debugger.HandleCommand(f"settings append target.exec-search-paths {root}{directory}")
    target = debugger.CreateTarget(root + executable)
    error = lldb.SBError()
    listener = debugger.GetListener()
    process = target.AttachToProcessWithID(listener, options.pid, error)
    if not error.Success():
        raise SystemExit(f"attach failed: {error}")
    event = lldb.SBEvent()

    def wait_for(state, timeout=10):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if process.GetState() == state:
                return True
            listener.WaitForEvent(1, event)
        return process.GetState() == state

    wait_for(lldb.eStateStopped)
    stacks = []
    deadline = time.monotonic() + options.seconds
    while time.monotonic() < deadline:
        process.Continue()
        wait_for(lldb.eStateRunning, 2)
        time.sleep(options.interval)
        process.Stop()
        if not wait_for(lldb.eStateStopped, 5):
            continue
        thread = process.GetThreadAtIndex(0)
        frames = [short(thread.GetFrameAtIndex(i).GetFunctionName()) for i in range(min(thread.GetNumFrames(), 4000))]
        stacks.append(frames)
    # Detaching from a stopped process leaves it stopped, so it runs on first.
    process.Continue()
    wait_for(lldb.eStateRunning, 2)
    process.Detach()

    # The poll sits under an unnamed libc frame or two.
    idle = [stack for stack in stacks if any(frame in IDLE for frame in stack[:4])]
    busy = [stack for stack in stacks if stack not in idle]
    inclusive, selfs = collections.Counter(), collections.Counter()
    for stack in busy:
        for name in set(stack):
            inclusive[name] += 1
        selfs[stack[0]] += 1
    print(f"samples={len(stacks)} busy={len(busy)} idle={len(idle)} interval={options.interval}s "
          f"median_depth={sorted(len(s) for s in busy)[len(busy) // 2] if busy else 0}")
    total = max(len(busy), 1)
    print("\nInclusive (share of busy samples, below the main loop):")
    shown = 0
    for name, count in inclusive.most_common():
        if count >= 0.97 * total or name.startswith("___lldb_unnamed"):
            continue
        print(f"  {count * 100 / total:5.1f}%  {name}")
        shown += 1
        if shown >= options.top:
            break
    print("\nPlayhouse frames, inclusive:")
    for name, count in [(name, count) for name, count in inclusive.most_common() if "Playhouse" in name][:25]:
        print(f"  {count * 100 / total:5.1f}%  {name}")
    categories = collections.Counter()
    views = collections.Counter()
    for stack in busy:
        joined = ";".join(stack)
        categories[next((name for name, pattern in CATEGORIES if pattern.search(joined)), "other")] += 1
        for name in {match.group(1) for frame in stack if (match := re.search(r"(Playhouse(?:Views|Atoms)\.[A-Za-z]+)", frame))}:
            views[name] += 1
    print("\nBy category:")
    for name, count in categories.most_common():
        print(f"  {count * 100 / total:5.1f}%  {name}")
    print("\nComposites and atoms on the stack:")
    for name, count in views.most_common(15):
        print(f"  {count * 100 / total:5.1f}%  {name}")
    print("\nSelf:")
    for name, count in selfs.most_common(20):
        print(f"  {count * 100 / max(len(busy), 1):5.1f}%  {name}")
    if options.out:
        with open(options.out, "w") as handle:
            for stack in stacks:
                handle.write(";".join(reversed(stack)) + " 1\n")


if __name__ == "__main__":
    main()
