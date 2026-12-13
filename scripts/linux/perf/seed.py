#!/usr/bin/env python3
"""Seeds the performance harness's board through the real CLI and daemon, deterministically.

The sizes are in fixture-layout.json: `small` is 16 tasks with one label; `large` is 150, with an
epic of 12 Backlog tasks and four labels. Both have three short conversations and one long one,
made by the long-history Codex fixture (three "Create a long history." turns of sixty replies
each, 183 messages). Run it with the sandbox's
environment and `PLAYHOUSE_E2E_CODEX_EXECUTABLE` pointing at `codex-fixture-long-history-success`;
it shuts the daemon down at the end, so the app starts its own.

Prints a JSON object naming the tasks the scenarios use."""
import json
import os
import subprocess
import sys
import time

CLI = os.environ["CLI"]
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..")

LAYOUT = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixture-layout.json")))
WORDS, SUBJECTS = LAYOUT["words"], LAYOUT["subjects"]


def cli(*arguments, check=True):
    completed = subprocess.run([CLI, *arguments], capture_output=True, text=True, timeout=180)
    if check and completed.returncode:
        raise SystemExit(f"playhouse {' '.join(arguments)} failed: {completed.stderr.strip() or completed.stdout.strip()}")
    lines = [line for line in completed.stdout.splitlines() if line.strip()]
    return json.loads(lines[-1]) if lines else {}


def result(response):
    return response.get("result", response)


def title(index):
    return f"{WORDS[index % len(WORDS)]} {SUBJECTS[(index * 7) % len(SUBJECTS)]} #{index + 1:03d}"


def prompt(index):
    return (f"Perf fixture task {index + 1}. Keep the change small and measured; "
            f"compare against the macOS app before and after.")


def wait_for_idle(task_id, minimum_messages, timeout=120):
    """Waits until the task's stored history has `minimum_messages` and no turn runs."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        history = result(cli("conversation", "history", task_id, "--limit", "400"))
        messages = history.get("messages", [])
        running = history.get("isRunning") or history.get("running") or history.get("turnInProgress")
        if len(messages) >= minimum_messages and not running:
            return len(messages)
        time.sleep(0.5)
    raise SystemExit(f"Task {task_id} never reached {minimum_messages} messages.")


def main():
    size = sys.argv[1]
    layout = dict(LAYOUT["layouts"][size])
    # Sending needs the repository suggestions folder, which the app sets at launch from
    # PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER.
    cli("settings", "set-parent", os.environ["PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER"])
    tasks = []
    index = 0
    for status, count in layout.items():
        for _ in range(count):
            created = result(cli("task", "create", "--title", title(index), "--prompt", prompt(index), "--provider", "codex"))
            tasks.append({"id": created["id"], "title": created["title"], "status": status})
            index += 1

    by_status = {status: [task for task in tasks if task["status"] == status] for status in layout}
    # Conversations: three short ones in Review and one long one in Waiting Response.
    # A column lists its newest tasks first, and the large board scrolls Backlog and In Progress
    # out of view, so the scenarios use the newest tasks of Waiting Response and Review.
    long_task = by_status["Waiting Response"][-1]
    short_tasks = by_status["Review"][-3:][::-1]
    for task in short_tasks:
        for message in LAYOUT["shortMessages"]:
            count = len(result(cli("conversation", "history", task["id"], "--limit", "400")).get("messages", []))
            cli("conversation", "send", task["id"], "--message", message)
            wait_for_idle(task["id"], count + 2)
    for _ in range(LAYOUT["longTurns"]):
        count = len(result(cli("conversation", "history", long_task["id"], "--limit", "400")).get("messages", []))
        cli("conversation", "send", long_task["id"], "--message", LAYOUT["longMessage"])
        wait_for_idle(long_task["id"], count + 61)

    epic_tasks = by_status["Backlog"][:LAYOUT["epicTasks"][size]]
    if epic_tasks:
        epic = result(cli("epic", "create", "--title", "Perf epic: smooth Linux board", *sum((["--task", t["id"]] for t in epic_tasks), [])))
        cli("epic", "expand", epic["id"])
    # Label n tags every (n + 3)th task that stays on the board.
    for number, name in enumerate(LAYOUT["labels"][size]):
        tagged = [task["id"] for position, task in enumerate(tasks) if position % (number + 3) == 0 and task["status"] != "Done"]
        cli("label", "create", "--name", name, *sum((["--task", task_id] for task_id in tagged), []))

    # The provider controls a task's column, so the columns are written into the store, as a
    # finished turn would, with the UI suites' seeder (scripts/seed-task-status.swift).
    cli("daemon", "shutdown", check=False)
    seeder = os.path.join(os.environ["PERF_SESSION"], "seed-task-status")
    if not os.access(seeder, os.X_OK):
        subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", "-O",
                        "-I", os.path.join(ROOT, "Vendor/GRDB.swift/Sources/GRDBSQLite"),
                        os.path.join(ROOT, "scripts/task-store-seeding.swift"), os.path.join(ROOT, "scripts/seed-task-status.swift"),
                        "-o", seeder], check=True, capture_output=True)
    for status, items in by_status.items():
        subprocess.run([seeder, os.environ["PLAYHOUSE_DATA_DIRECTORY"], status, *[task["id"] for task in items]],
                       check=True, capture_output=True)
    print(json.dumps({
        "size": size,
        "tasks": len(tasks),
        "short": short_tasks[0],
        "long": long_task,
        "card": by_status["Waiting Response"][-2],
        "statuses": {status: len(items) for status, items in by_status.items()},
    }))


if __name__ == "__main__":
    main()
