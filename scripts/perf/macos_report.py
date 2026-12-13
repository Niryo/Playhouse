#!/usr/bin/env python3
"""Times the macOS performance reference's scenarios from the logs the guest run left: the
harness's markers (PlayhouseUITestPerformanceHarness.swift), the app's PLAYHOUSE_PERF_LOG
(PerfHarnessLog.swift) and the process samples (sample-processes.py). All three use
CLOCK_UPTIME_RAW. Writes `macos.json` in the Linux driver's summary shape.

For each scenario, from the input the app dispatched after its marker:
- first:    the end of the first main-thread pass after the input (Core Animation commits
            the pass's frame there)
- settled:  the end of the last pass before the harness's `end` marker, which it writes once
            the app has been quiet for 0.5 s
- frames:   passes of 2 ms or more in between; popup_first: when the menu or popover showed
Cold start counts from the process's exec. A menu bar click (the Plugins menu) never reaches the
app's event monitor, so it counts from the harness's marker, an upper bound.

usage: macos_report.py <perf-dir> <size> <out.json>"""
import json
import os
import statistics
import sys



def read(path):
    events = []
    if not os.path.exists(path):
        return events
    with open(path, errors="replace") as handle:
        for line in handle:
            fields = line.split()
            if len(fields) >= 2 and fields[1].isdigit():
                events.append((fields[0], int(fields[1]) / 1e6, fields[2:]))
    return events


def summarize(values):
    values = sorted(value for value in values if value is not None)
    if not values:
        return None
    p90 = values[min(len(values) - 1, max(0, int(round(0.9 * (len(values) - 1) + 0.4999))))]
    return {"median": round(statistics.median(values), 1), "p90": round(p90, 1), "n": len(values), "min": values[0], "max": values[-1]}


def main():
    directory, size, out = sys.argv[1], sys.argv[2], sys.argv[3]
    markers = read(os.path.join(directory, f"markers-{size}.log"))
    app = read(os.path.join(directory, f"app-perf-{size}.log"))
    samples = read(os.path.join(directory, "samples.log"))
    # (start, end) of each main-thread pass.
    busy = [(event[1], int(event[2][0]) / 1e6) for event in app if event[0] == "busy"]
    inputs = [event for event in app if event[0] == "input"]
    popups = [event for event in app if event[0] == "popup"]
    execs = [event[1] for event in app if event[0] == "exec"]
    keys = [event[1] for event in app if event[0] == "window"]
    raw = {}
    open_scenarios = {}
    noisy = set()
    resources = {}

    def sample_at(time, name, field):
        before = [event for event in samples if event[2][0] == name and event[1] <= time + 1.5]
        if not before:
            return None
        values = before[-1][2]
        return {"cpu": float(values[1]), "rss": int(values[2]), "threads": int(values[3])}.get(field)

    for kind, time, fields in markers:
        name = fields[0] if fields else ""
        if kind == "scenario":
            open_scenarios[name] = time
            noisy.discard(name)
        elif kind == "noisy":
            # The harness gave up waiting for the app to go quiet inside these scenarios.
            noisy.update(open_scenarios)
        elif kind == "sample":
            label = name
            resources[f"rss_{label}_kb"] = sample_at(time, "Playhouse", "rss")
            resources[f"threads_{label}"] = sample_at(time, "Playhouse", "threads")
            resources[f"daemon_rss_{label}_kb"] = sample_at(time, "playhouse-daemon", "rss")
            if label == "after_soak" and len(fields) >= 3:
                resources["soak_loops"] = int(fields[1])
                resources["soak_minutes"] = float(fields[2])
        elif kind == "end" and name in open_scenarios:
            start = open_scenarios.pop(name)
            if name in noisy:
                raw.setdefault(name, []).append({"error": "the app never went quiet"})
                continue
            if name.startswith("idle_"):
                cpu = {}
                for process, key in (("Playhouse", "app_cpu_pct"), ("playhouse-daemon", "daemon_cpu_pct")):
                    first, last = sample_at(start, process, "cpu"), sample_at(time, process, "cpu")
                    cpu[key] = round((last - first) / (time - start) * 100, 2) if first is not None and last is not None else None
                raw.setdefault(name, []).append(cpu)
                continue
            if name == "cold_start":
                launched = next((stamp for stamp in execs if stamp >= start - 1), None)
                window = next((stamp for stamp in keys if launched and stamp >= launched), None)
                passes = [span for span in busy if launched and launched <= span[1] <= time]
                ms = lambda stamp: round((stamp - launched) * 1000, 1) if stamp and launched else None
                raw.setdefault(name, []).append({
                    "window_first_paint": ms(window),
                    "settled": ms(passes[-1][1]) if passes else None,
                    "frames": len(passes),
                })
                continue
            if name == "soak":
                continue
            event = next((item for item in inputs if start <= item[1] <= time), None)
            # A click in the menu bar goes to the system, not the app's event monitor; it is
            # timed from the harness's marker, which includes XCUITest finding the menu.
            began = event[1] if event else start
            passes = [span for span in busy if began <= span[1] <= time]
            ms = lambda stamp: round((stamp - began) * 1000, 1) if stamp is not None else None
            result = {
                "first": ms(passes[0][1]) if passes else 0.0,
                "settled": ms(passes[-1][1]) if passes else 0.0,
                "frames": len(passes),
            }
            popup = next((item for item in popups if began <= item[1] <= time), None)
            if popup:
                result["popup_first"] = ms(popup[1])
            scrolls = [item[1] for item in inputs if start <= item[1] <= time and item[2] and item[2][0] == "scrollWheel"]
            if scrolls and passes:
                result["after_last_input"] = round(max(0.0, (passes[-1][1] - scrolls[-1]) * 1000), 1)
            raw.setdefault(name, []).append(result)

    summary = {}
    for name, runs in raw.items():
        good = [run for run in runs if "error" not in run]
        metrics = sorted({key for run in good for key, value in run.items() if isinstance(value, (int, float))})
        summary[name] = {key: summarize([run.get(key) for run in good]) for key in metrics}
        summary[name]["errors"] = len(runs) - len(good)
    with open(out, "w") as handle:
        json.dump({"size": size, "runs": max((len(runs) for runs in raw.values()), default=0), "summary": summary,
                   "raw": raw, "resources": resources}, handle, indent=2)
    print(json.dumps(summary, indent=1)[:4000])


if __name__ == "__main__":
    main()
