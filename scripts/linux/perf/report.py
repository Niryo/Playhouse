#!/usr/bin/env python3
"""Merges the performance harness's per-size results into results.json and a Markdown table,
against the budgets in docs/linux-performance.md and, when present, the macOS reference
(`macos-<size>.json`, written by scripts/perf/run-macos-tart.sh).

usage: report.py <results-dir>"""
import json
import os
import sys

# (scenario, metric, budget, unit, label). The metric is the summary key compared to the budget.
ROWS = [
    ("cold_start", "window_first_paint", None, "ms", "Cold start: first window paint"),
    ("cold_start", "board_first_paint", 1000, "ms", "Cold start: first painted board"),
    ("cold_start", "sidebar_scheduled_tasks", 1000, "ms", "Cold start: Scheduled Tasks row"),
    ("cold_start", "sidebar_agents_info", 1000, "ms", "Cold start: Agents info row"),
    ("cold_start", "settled", None, "ms", "Cold start: settled"),
    ("open_conversation", "settled", 150, "ms", "Open a task's conversation"),
    ("open_conversation_long", "settled", 150, "ms", "Open the long conversation"),
    ("back_to_board", "settled", 150, "ms", "Back to the board"),
    ("chat_open", "settled", 150, "ms", "Open Chat"),
    ("chat_close", "settled", 150, "ms", "Close Chat"),
    ("settings_open", "settled", 150, "ms", "Open Settings"),
    ("settings_close", "settled", 150, "ms", "Settings back to the board"),
    ("new_task", "composer_first", None, "ms", "New Task until the composer shows"),
    ("new_task", "settled", 150, "ms", "New Task: settled"),
    ("done_archive", "settled", 150, "ms", "Open the Done archive"),
    ("card_menu", "popup_first", 100, "ms", "Card context menu: first painted frame"),
    ("plugins_menu", "popup_first", 100, "ms", "Plugins menu: first painted frame"),
    ("scheduled_popover", "popup_first", 100, "ms", "Scheduled Tasks popover: first painted frame"),
    ("model_picker", "popup_first", 100, "ms", "Model picker: first painted frame"),
    ("scroll_board", "after_last_input", 50, "ms", "Scroll the board: last frame after last input"),
    ("scroll_board", "frames", None, "", "Scroll the board: frames"),
    ("scroll_transcript", "after_last_input", 50, "ms", "Scroll the long transcript: last frame after last input"),
    ("scroll_transcript", "frames", None, "", "Scroll the long transcript: frames"),
    ("keystroke_short", "first", 50, "ms", "Keystroke to glyph, short conversation"),
    ("keystroke_long", "first", 50, "ms", "Keystroke to glyph, long conversation"),
    ("idle_board", "app_cpu_pct", 1, "%", "Idle CPU on the board (app)"),
    ("idle_board", "daemon_cpu_pct", 1, "%", "Idle CPU on the board (daemon)"),
    ("idle_conversation", "app_cpu_pct", 1, "%", "Idle CPU in a conversation (app)"),
    ("idle_conversation", "daemon_cpu_pct", 1, "%", "Idle CPU in a conversation (daemon)"),
]


def load(directory, name):
    path = os.path.join(directory, name)
    if not os.path.exists(path):
        return None
    with open(path) as handle:
        return json.load(handle)


def cell(summary, scenario, metric, unit):
    result = (summary or {}).get(scenario) or {}
    sample = result.get(metric)
    text = f"{sample['median']:g} / {sample['p90']:g}{(' ' + unit) if unit else ''}" if sample else "–"
    issues = []
    if result.get("timeouts"):
        issues.append(f"{result['timeouts']} timed out")
    if result.get("errors"):
        issues.append(f"{result['errors']} errored")
    if issues:
        text += " (" + ", ".join(issues) + ")"
    return text, sample["median"] if sample else None, bool(issues)


def status(budget, medians, incomplete):
    if incomplete:
        return "❌"
    medians = [median for median in medians if median is not None]
    if budget is None or not medians:
        return ""
    return "✅" if all(median <= budget for median in medians) else "❌"


def main():
    directory = sys.argv[1]
    sizes = [name for name in ("small", "large") if load(directory, f"linux-{name}.json")]
    linux = {size: load(directory, f"linux-{size}.json") for size in sizes}
    macos = {size: data for size in ("small", "large") if (data := load(directory, f"macos-{size}.json"))}
    header = ["Scenario"] + [f"Linux {size} ({linux[size]['fixture']['tasks']} tasks), median / p90" for size in sizes]
    header += [f"macOS {size}, median / p90" for size in macos]
    header += ["Budget", ""]
    lines = ["| " + " | ".join(header) + " |", "|" + " --- |" * len(header)]
    for scenario, metric, budget, unit, label in ROWS:
        cells, medians = [], []
        incomplete = False
        for size in sizes:
            text, median, failed = cell(linux[size]["summary"], scenario, metric, unit)
            incomplete = incomplete or failed
            cells.append(text)
            medians.append(median)
        for data in macos.values():
            cells.append(cell(data.get("summary"), scenario, metric, unit)[0])
        budget_text = f"≤ {budget:g}{(' ' + unit) if unit else ''}" if budget is not None else ""
        lines.append(f"| {label} | " + " | ".join(cells) + f" | {budget_text} | {status(budget, medians, incomplete)} |")
    lines.append("")
    resource_rows = [
        ("rss_after_start_kb", "App RSS after start (MB)"),
        ("rss_after_soak_kb", "App RSS after the soak (MB)"),
        ("daemon_rss_after_start_kb", "Daemon RSS after start (MB)"),
        ("daemon_rss_after_soak_kb", "Daemon RSS after the soak (MB)"),
        ("threads_after_start", "App threads after start"),
        ("threads_after_soak", "App threads after the soak"),
        ("soak_loops", "Soak navigation loops"),
        ("soak_rss_growth_mb_per_min", "App RSS growth during the soak (MB/min)"),
        ("soak_app_exit", "App exit status during the soak (killed if set)"),
    ]
    header = ["Resource"] + [f"Linux {size}" for size in sizes] + [f"macOS {size}" for size in macos]
    lines += ["| " + " | ".join(header) + " |", "|" + " --- |" * len(header)]
    for key, label in resource_rows:
        values = []
        for source in [linux[size] for size in sizes] + list(macos.values()):
            value = (source.get("resources") or {}).get(key)
            values.append("–" if value is None else (f"{value / 1024:.0f}" if key.endswith("_kb") else str(value)))
        lines.append(f"| {label} | " + " | ".join(values) + " |")
    warnings = [str(linux[size]["gtk_warnings"]["total"]) for size in sizes]
    lines.append("| GTK warnings in the log | " + " | ".join(warnings + ["–"] * len(macos)) + " |")
    lines.append("")
    for size in sizes:
        top = sorted(linux[size]["gtk_warnings"]["by_message"].items(), key=lambda item: -item[1])[:5]
        if top:
            lines.append(f"GTK warnings, {size}: " + "; ".join(f"{count}× `{message}`" for message, count in top))
    markdown = "\n".join(lines) + "\n"
    with open(os.path.join(directory, "results.md"), "w") as handle:
        handle.write(markdown)
    with open(os.path.join(directory, "results.json"), "w") as handle:
        json.dump({"linux": {size: {key: linux[size][key] for key in ("fixture", "runs", "summary", "resources", "gtk_warnings")}
                             for size in sizes},
                   "macos": {size: {key: data.get(key) for key in ("runs", "summary", "resources")} for size, data in macos.items()}},
                  handle, indent=2)
    print(markdown)


if __name__ == "__main__":
    main()
