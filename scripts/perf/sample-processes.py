#!/usr/bin/env python3
"""Samples the CPU time, RSS and thread count of the app and daemon in a directory once a
second, for the macOS performance reference (scripts/perf/run-macos-tart.sh). Each line is
`sample <CLOCK_UPTIME_RAW µs> <Playhouse|playhouse-daemon> <cpu seconds> <rss KB> <threads>`,
on the clock the app's perf log and the harness's markers use.

usage: sample-processes.py <out> <Contents/MacOS directory>"""
import subprocess
import sys
import time


def cpu_seconds(text):
    # ps prints [[dd-]hh:]mm:ss.cc
    days, _, rest = text.rpartition("-")
    parts = [float(part) for part in rest.split(":")]
    seconds = 0.0
    for part in parts:
        seconds = seconds * 60 + part
    return seconds + (int(days) * 86400 if days else 0)


def main():
    out, directory = sys.argv[1], sys.argv[2].rstrip("/")
    names = {f"{directory}/Playhouse": "Playhouse", f"{directory}/playhouse-daemon": "playhouse-daemon"}
    with open(out, "a", buffering=1) as handle:
        while True:
            listing = subprocess.run(["ps", "-A", "-o", "pid=,time=,rss=,command="], capture_output=True, text=True).stdout
            now = time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) // 1000
            for line in listing.splitlines():
                fields = line.split(None, 3)
                if len(fields) < 4:
                    continue
                executable = fields[3].split(" ")[0]
                if executable not in names:
                    continue
                threads = subprocess.run(["ps", "-M", "-p", fields[0]], capture_output=True, text=True).stdout.count("\n") - 1
                handle.write(f"sample {now} {names[executable]} {cpu_seconds(fields[1]):.2f} {fields[2]} {max(threads, 0)}\n")
            time.sleep(1)


if __name__ == "__main__":
    main()
