#!/usr/bin/env python3
"""Check the four real-board benchmark runs in a single output directory."""
import json
import math
import sys
from pathlib import Path

root = Path(sys.argv[1])
failures = []


def check(condition, message):
    if not condition:
        failures.append(f"{scenario}: {message}")


def budget(label, value, limit):
    print(f"{scenario:10} {label:26} {value:9.2f} ms  (< {limit:.2f})")
    check(0 < value < limit, f"{label} {value:.2f} ms exceeds {limit:.2f}")


def samples(name, count):
    data = sorted(real[name])
    if len(data) != count or not all(math.isfinite(x) and x >= 0 for x in data):
        sys.exit(f"{scenario}: invalid {name}")
    budget(name + " max", data[-1], 100)
    return data


for surface in ("task", "chat"):
    short = {}
    for turns in (20, 200):
        scenario = f"{surface}-{turns}"
        real = json.loads((root / scenario / "run-1.json").read_text())["real"]
        check("error" not in real and real["surface"] == surface, "invalid surface")
        check(real["storedMessages"] == 2 * turns, "incorrect history count")
        check(real["streamChanged"], "no visible stream growth")
        budget("cold open", real["openToHistoryMs"], 100)
        budget("warm open p95", samples("warmSamples", 20)[18], 100)
        budget("exit p95", samples("exitSamples", 20)[18], 50)
        for phase in ("typing", "streamTyping"):
            keys = samples(phase + "Samples", 200)
            budget(phase + " median", (keys[99] + keys[100]) / 2, 16)
            budget(phase + " p95", keys[189], 32)
            budget(phase + " p99", keys[197], 50)
            if turns == 20:
                short[phase] = keys[189]
            else:
                check(keys[189] < 1.1 * short[phase], f"{phase} p95 grew by at least 10%")
        for direction in ("scrollUp", "scrollDown"):
            scroll = real[direction]
            check(scroll["reachedEnd"] and scroll["distance"] > 0 and scroll["frames"] > 0,
                  f"incomplete {direction}")
            budget(direction + " p95", scroll["frameWork"]["p95"], 1000 / 60)
            budget(direction + " max", scroll["longestFrameMs"], 100)
if failures:
    sys.exit("\n".join(failures))
