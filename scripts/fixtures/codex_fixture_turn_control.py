"""Held, serial, and asynchronous turn scenarios."""

import codex_fixture_protocol as _protocol


def async_error(runtime, _session_state, message):
    _session_state.async_provider_error.unlink(missing_ok=True)
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "failed", "error": {"message": "Fixture async failure echoed fixture-secret, Answer: Green, and the private recovery prompt."}},
    }})


def held_release(runtime, _session_state, message):
    _session_state.active = runtime.Path(str(runtime.sys.argv[0]) + ".turn-active")
    _session_state.release = runtime.Path(str(runtime.sys.argv[0]) + ".turn-release")
    _session_state.active.write_text("The fixture turn is active for a CLI outcome report.\n", encoding="utf-8")
    # The hold-release file may name how many seconds to wait for the release (30 when empty).
    try:
        hold_seconds = float(runtime.Path(str(runtime.sys.argv[0]) + ".hold-release").read_text(encoding="utf-8").strip() or 30)
    except (OSError, ValueError):
        hold_seconds = 30
    _session_state.deadline = runtime.time.monotonic() + hold_seconds
    while not _session_state.release.exists() and runtime.time.monotonic() < _session_state.deadline:
        _session_state.drain_pending_stdin()
        runtime.time.sleep(0.02)
    _session_state.was_released = _session_state.release.exists()
    _session_state.active.unlink(missing_ok=True)
    _session_state.release.unlink(missing_ok=True)
    runtime.time.sleep(0.1)
    if not _session_state.was_released:
        runtime.os._exit(3)
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})


def held_interrupt(runtime, _session_state, message):
    from codex_fixture_turn_scenarios import background_state, _start_background_command, save_background_state

    hold_background = _session_state.turn_message == "Hold until stopped with a Codex background command."
    if hold_background:
        background = background_state(runtime)
        _start_background_command(runtime, background)
        save_background_state(runtime, background)
    # Emit the same user item identity that thread/items/list returns for this
    # turn; the history file can already hold turns from an earlier session.
    _session_state.index = max(len(_session_state.serial_history().get("turns", [])), 1)
    runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
        "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
        "item": {"id": f"item_user_fixture_{_session_state.index}", "type": "userMessage"},
    }})
    # Report one activity before holding, so a user-initiated Stop with
    # no final answer still keeps the window's activity section mounted
    # and the fold it performs on settle is distinguishable from the
    # section simply never having rendered.
    runtime.write({"jsonrpc": "2.0", "method": "item/started", "params": {
        "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
        "item": {
            "id": "item_fixture_stop_command",
            "type": "commandExecution",
            "command": "git status --short",
            "cwd": runtime.workspace_cwd(),
        },
    }})
    _session_state.active = runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-ready")
    _session_state.active.write_text("The fixture turn is active and waiting for an interrupt.\n", encoding="utf-8")
    # Lets a test count the turns that reached this fixture, including ones it interrupted.
    with open(str(runtime.sys.argv[0]) + ".held-turns", "a", encoding="utf-8") as _held_turns:
        _held_turns.write(runtime.TURN_ID + "\n")
    # The hold only bounds a turn nobody interrupts, so it must outlast the UI work a case does
    # before its Stop (a hover-hint check with slow accessibility reads took about 30 seconds on
    # the Linux runner). The background-terminal case opens the Stop confirmation twice and
    # captures the window before confirming, so it gets longer still on a busy test machine.
    hold_seconds = 120 if hold_background else 90
    _session_state.deadline = runtime.time.monotonic() + hold_seconds
    _session_state.received_interrupt = False
    while runtime.time.monotonic() < _session_state.deadline:
        _session_state.ready, _session_state._, _session_state._ = runtime.stdin_select(0.02)
        if not _session_state.ready:
            continue
        _session_state.interrupt_message = runtime.json.loads(runtime.sys.stdin.readline())
        if _session_state.interrupt_message.get("method") != "turn/interrupt":
            _session_state.answer_read_while_held(_session_state.interrupt_message)
            continue
        _session_state.received_interrupt = True
        _session_state.saved_history = _session_state.serial_history()
        _session_state.saved_history["interruptReceived"] = True
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
        runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-received").write_text("turn/interrupt\n", encoding="utf-8")
        if hold_background:
            # The shared server keeps answering other requests, but this interrupt
            # gets no acknowledgment or terminal event.
            break
        if _session_state.mode.endswith("-hold-reject-interrupt"):
            _session_state.reject = runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-reject")
            _session_state.reject_deadline = runtime.time.monotonic() + 15
            while not _session_state.reject.exists() and runtime.time.monotonic() < _session_state.reject_deadline:
                _session_state.drain_pending_stdin()
                runtime.time.sleep(0.02)
            _session_state.reject.unlink(missing_ok=True)
            runtime.write({"jsonrpc": "2.0", "id": _session_state.interrupt_message["id"], "error": {
                "code": -32044, "message": "Fixture rejected the interrupt while the turn remains active.",
            }})
            _session_state.interrupt_release = runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-release")
            _session_state.ack_deadline = runtime.time.monotonic() + 15
            while not _session_state.interrupt_release.exists() and runtime.time.monotonic() < _session_state.ack_deadline:
                _session_state.drain_pending_stdin()
                runtime.time.sleep(0.02)
            _session_state.interrupt_release.unlink(missing_ok=True)
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID,
                "item": {"id": "item_playhouse_message", "type": "agentMessage", "text": "The turn completed after Stop was rejected."},
            }})
            runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                "threadId": runtime.THREAD_ID,
                "turn": {"id": runtime.TURN_ID, "status": "completed"},
            }})
            break
        _session_state.interrupt_release = runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-release")
        _session_state.ack_deadline = runtime.time.monotonic() + 15
        while not _session_state.interrupt_release.exists() and runtime.time.monotonic() < _session_state.ack_deadline:
            _session_state.drain_pending_stdin()
            runtime.time.sleep(0.02)
        _session_state.interrupt_release.unlink(missing_ok=True)
        runtime.write({"jsonrpc": "2.0", "id": _session_state.interrupt_message["id"], "result": {}})
        if runtime.Path(str(runtime.sys.argv[0]) + ".stop-ack-only").is_file():
            break
        runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
            "threadId": runtime.THREAD_ID,
            "turn": {"id": runtime.TURN_ID, "status": "interrupted", "error": {"message": "Codex interrupted this turn."}},
        }})
        break
    _session_state.active.unlink(missing_ok=True)
    if not _session_state.received_interrupt:
        runtime.os._exit(3)


def abort(runtime, _session_state, message):
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "interrupted", "error": {"message": "Fixture interrupted the conflict-resolution turn."}},
    }})


def success(runtime, _session_state, message):
    # Emit the same item identities that thread/items/list returns.
    if "-unique-turns-success" in _session_state.mode:
        _session_state.index = len(_session_state.serial_history().get("turns", []))
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
            "item": {"id": f"item_user_fixture_{_session_state.index}", "type": "userMessage"},
        }})
        # `-fresh-threads-` turns that ask for a command first write commentary, run one
        # command and then answer, so a test can number a Codex tool call.
        if "-fresh-threads-" in _session_state.mode and (_session_state.turn_message or "").rstrip().endswith("Run one command first."):
            command = {"id": f"item_command_fixture_{_session_state.index}", "type": "commandExecution",
                       "command": "git status --short", "cwd": runtime.workspace_cwd(), "status": "inProgress"}
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {"id": f"item_commentary_fixture_{_session_state.index}", "type": "agentMessage",
                         "phase": "commentary", "text": "Checking the workspace first."},
            }})
            runtime.write({"jsonrpc": "2.0", "method": "item/started", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": command,
            }})
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {**command, "status": "completed", "exitCode": 0, "aggregatedOutput": "", "durationMs": 5},
            }})
        if "-call-tokens-" in _session_state.mode:
            # Three model calls, each reported once its items have started, as the real app-server
            # does: commentary alone, then a command, then the answer. Their usage is distinct
            # (Codex's input count includes the cached part), so a test can tell which item has which.
            command = {"id": f"item_command_fixture_{_session_state.index}", "type": "commandExecution",
                       "command": "git status --short", "cwd": runtime.workspace_cwd(), "status": "inProgress"}
            # The cumulative total is per thread, so each turn's totals start above the last turn's.
            base = _session_state.index * 10_000
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {"id": f"item_commentary_fixture_{_session_state.index}", "type": "agentMessage",
                         "phase": "commentary", "text": "Checking the workspace first."},
            }})
            runtime.write(runtime.token_usage_notification(runtime.THREAD_ID, runtime.TURN_ID, runtime.breakdown(800, 700, 10),
                                                           runtime.breakdown(base + 800, 700, 10)))
            runtime.write({"jsonrpc": "2.0", "method": "item/started", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": command,
            }})
            runtime.write(runtime.token_usage_notification(runtime.THREAD_ID, runtime.TURN_ID, runtime.breakdown(1200, 1000, 30),
                                                           runtime.breakdown(base + 2000, 1700, 40)))
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {**command, "status": "completed", "exitCode": 0, "aggregatedOutput": "", "durationMs": 5},
            }})
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {"id": f"item_assistant_fixture_{_session_state.index}", "type": "agentMessage", "phase": "final_answer",
                         "text": runtime.answer_text(_session_state.turn_message)},
            }})
            runtime.write(runtime.token_usage_notification(runtime.THREAD_ID, runtime.TURN_ID, runtime.breakdown(1500, 1400, 12),
                                                           runtime.breakdown(base + 3500, 3100, 52)))
            # It reports its outcome, so no status nudge adds a turn after it.
            runtime.SELF_CONTAINED_TURNS = getattr(runtime, "SELF_CONTAINED_TURNS", set()) | {runtime.TURN_ID}
            saved = _session_state.serial_history()
            instructions = _protocol.thread_instructions(saved, runtime.THREAD_ID) or ((saved.get("threadResumeDeveloperInstructions") or [None])[-1]) or ""
            outcome_line = next((line.strip() for line in instructions.splitlines()
                                 if line.strip().startswith("'") and " task outcome " in line), None)
            if outcome_line:
                completed = runtime.subprocess.run(runtime.shlex.split(outcome_line.replace("<completed|waiting-response|blocked>", "completed")),
                                                   capture_output=True, text=True, timeout=60)
                if completed.returncode != 0:
                    raise RuntimeError(f"Fixture task outcome command failed: {completed.stderr.strip()}")
            # The turn reports its own usage, so no fixture-wide per-call notifications follow.
            runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                "threadId": runtime.THREAD_ID,
                "turn": {"id": runtime.TURN_ID, "status": "completed"}, "usage": dict(runtime.TURN_USAGE),
            }})
            return
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
            "item": {"id": f"item_assistant_fixture_{_session_state.index}", "type": "agentMessage", "phase": "final_answer",
                     "text": runtime.answer_text(_session_state.turn_message)},
        }})
    if _session_state.mode.endswith("-long-history-success") and _session_state.turn_message in (
        "Create a long history.", "Keep this long turn running.", "Fail after a long turn."
    ):
        held = _session_state.turn_message == "Keep this long turn running."
        # The held turn's prompt falls outside the newest history page.
        for index in range(1, 101):
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": {
                    "id": f"item_live_long_history_{index}", "type": "agentMessage", "phase": "final_answer",
                    "text": f"Live long history reply {index:02d}.",
                },
            }})
        if held:
            serial_steer(runtime, _session_state, message, completes=False)
        if _session_state.turn_message == "Fail after a long turn.":
            runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                "threadId": runtime.THREAD_ID,
                "turn": {"id": runtime.TURN_ID, "status": "failed",
                         "error": {"message": "Fixture stopped after recording the long reply."}},
            }})
            return
        # These replies are the whole turn, and it reports its outcome, so no default
        # answer or status nudge follows them.
        runtime.SELF_CONTAINED_TURNS = getattr(runtime, "SELF_CONTAINED_TURNS", set()) | {runtime.TURN_ID}
        saved = _session_state.serial_history()
        instructions = _protocol.thread_instructions(saved, runtime.THREAD_ID) or ((saved.get("threadResumeDeveloperInstructions") or [None])[-1]) or ""
        outcome_line = next((line.strip() for line in instructions.splitlines()
                             if line.strip().startswith("'") and " task outcome " in line), None)
        if outcome_line:
            completed = runtime.subprocess.run(runtime.shlex.split(outcome_line.replace("<completed|waiting-response|blocked>", "completed")),
                                               capture_output=True, text=True, timeout=60)
            if completed.returncode != 0:
                raise RuntimeError(f"Fixture task outcome command failed: {completed.stderr.strip()}")
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})


def title_success(runtime, _session_state, message):
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})


def title_failure(runtime, _session_state, message):
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})


def async_question(runtime, _session_state, message):
    _session_state.first_turn = len(_session_state.serial_history().get("messages", [])) == 1
    if _session_state.first_turn:
        # The pair mode asks a second, separate question in the same turn and doesn't wait.
        _session_state.items = [runtime.async_question_item()] + (
            [runtime.later_async_question_item()] if _session_state.mode.endswith("-async-question-pair") else []
        ) + [{
            "id": "item_playhouse_async_followup",
            "type": "agentMessage", "phase": "final_answer",
            "text": "I can continue while you decide.",
        }]
    else:
        _session_state.items = [{
            "id": "item_playhouse_async_answer",
            "type": "agentMessage", "phase": "final_answer",
            "text": f"Answers received: {_session_state.turn_message}",
        }]
    for _session_state.item in _session_state.items:
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": _session_state.item,
        }})
    if _session_state.first_turn and not _session_state.mode.endswith(("-async-question-queued", "-async-question-pair")):
        _session_state.ready = runtime.Path(str(runtime.sys.argv[0]) + ".question-ready")
        _session_state.ready.write_text("The async question is waiting during an active turn.\n", encoding="utf-8")
        # A case whose steps while the question waits take longer (the Linux GTK suite) writes
        # the seconds to wait into `<fixture>.question-hold-seconds`.
        _session_state.hold_seconds = runtime.Path(str(runtime.sys.argv[0]) + ".question-hold-seconds")
        _session_state.deadline = runtime.time.monotonic() + (
            float(_session_state.hold_seconds.read_text().strip()) if _session_state.hold_seconds.exists() else 120)
        held_goals = []
        _session_state.steered_answer = None
        while _session_state.steered_answer is None and runtime.time.monotonic() < _session_state.deadline:
            _session_state.readable, _session_state._, _session_state._ = runtime.stdin_select(0.02)
            if not _session_state.readable:
                continue
            _session_state.incoming = runtime.json.loads(runtime.sys.stdin.readline())
            if _session_state.incoming.get("method") == "thread/items/list":
                _session_state.entries = []
                for _session_state.index, _session_state.saved_turn in enumerate(_session_state.serial_history().get("messages", []), start=1):
                    _session_state.turn_id = _session_state.saved_turn["turnID"]
                    _session_state.entries.append({"turnId": _session_state.turn_id, "item": {
                        "id": f"item_playhouse_async_user_{_session_state.index}", "type": "userMessage",
                        "content": [{"type": "text", "text": _session_state.saved_turn["userMessage"]}],
                    }})
                    if _session_state.index == 1:
                        _session_state.entries.extend([
                            {"turnId": _session_state.turn_id, "item": runtime.async_question_item()},
                            {"turnId": _session_state.turn_id, "item": {
                                "id": "item_playhouse_async_followup", "type": "agentMessage",
                                "phase": "final_answer", "text": "I can continue while you decide.",
                            }},
                        ])
                runtime.write({"jsonrpc": "2.0", "id": _session_state.incoming["id"], "result": {"data": _session_state.entries, "nextCursor": None, "padding": "x" * 70000}})
            elif (_session_state.incoming.get("method") == "thread/goal/get"
                  and _session_state.mode.endswith("-async-question")):
                held_goals.append(_session_state.incoming["id"])
                _session_state.ready.with_suffix(".goal-held").touch()
            elif _session_state.incoming.get("method") == "turn/steer":
                _session_state.params = _session_state.incoming.get("params", {})
                if _session_state.params.get("threadId") != runtime.THREAD_ID or _session_state.params.get("expectedTurnId") != runtime.TURN_ID:
                    runtime.write({"jsonrpc": "2.0", "id": _session_state.incoming["id"], "error": {"code": -32000, "message": "No matching active turn."}})
                    continue
                _session_state.steered_answer = "\n".join(item.get("text", "") for item in _session_state.params.get("input", []) if item.get("type") == "text")
                runtime.write({"jsonrpc": "2.0", "id": _session_state.incoming["id"], "result": {"turnId": runtime.TURN_ID}})
            else:
                _session_state.answer_read_while_held(_session_state.incoming)
        for request_id in held_goals:
            runtime.write({"jsonrpc": "2.0", "id": request_id, "result": {"goal": None}})
        if _session_state.steered_answer is None:
            runtime.os._exit(3)
        _session_state.ready.unlink(missing_ok=True)
        _session_state.saved_history = _session_state.serial_history()
        _session_state.saved_history["messages"][0]["steeredAnswer"] = _session_state.steered_answer
        _session_state.saved_history["steerRequests"] = _session_state.saved_history.get("steerRequests", []) + [_session_state.params]
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": {
                "id": "item_playhouse_async_answer_steered", "type": "agentMessage", "phase": "final_answer",
                "text": f"Answers received: {_session_state.steered_answer}",
            },
        }})
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID, "item": runtime.later_async_question_item(),
        }})
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID, "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})


def serial_steer(runtime, _session_state, message, *, completes=True):
    _session_state.ready = runtime.Path(str(runtime.sys.argv[0]) + ".resolve-ready")
    _session_state.resume = runtime.Path(str(runtime.sys.argv[0]) + ".resolve-continue")
    _session_state.ready.write_text("The first serialized fixture turn is active.\n", encoding="utf-8")
    # The UI case exercises several XPC/UI round trips while the
    # turn remains active. Keep the deterministic fixture held
    # long enough for that interaction sequence in Tart and in the
    # Linux GTK suite, whose accessibility reads are slower.
    _session_state.deadline = runtime.time.monotonic() + 300
    _session_state.steer_requests = []
    _session_state.rejected_steer_requests = []
    while not _session_state.resume.exists() and runtime.time.monotonic() < _session_state.deadline:
        _session_state.readable, _session_state._, _session_state._ = runtime.stdin_select(0.02)
        if _session_state.readable:
            try:
                _session_state.steer_request = runtime.json.loads(runtime.sys.stdin.readline())
            except runtime.json.JSONDecodeError:
                continue
            if _session_state.steer_request.get("method") == "thread/items/list":
                _session_state.observe_history = runtime.Path(str(runtime.sys.argv[0]) + ".observe-history-while-active")
                if _session_state.observe_history.exists():
                    runtime.Path(str(runtime.sys.argv[0]) + ".history-read-while-active").touch()
                runtime.write({"jsonrpc": "2.0", "id": _session_state.steer_request.get("id"), "result": {"data": [], "nextCursor": None}})
            elif _session_state.steer_request.get("method") == "turn/steer":
                _session_state.params = _session_state.steer_request.get("params", {})
                _session_state.reject_marker = runtime.Path(str(runtime.sys.argv[0]) + ".reject-next-steer")
                if _session_state.reject_marker.exists():
                    _session_state.rejection = _session_state.reject_marker.read_text(encoding="utf-8").strip()
                    _session_state.reject_marker.unlink()
                    _session_state.rejected_steer_requests.append(_session_state.params)
                    _session_state.error_code = -32010 if _session_state.rejection == "The expected turn ID is stale." else -32000
                    runtime.write({"jsonrpc": "2.0", "id": _session_state.steer_request["id"], "error": {"code": _session_state.error_code, "message": _session_state.rejection}})
                elif _session_state.params.get("threadId") != runtime.THREAD_ID or _session_state.params.get("expectedTurnId") != runtime.TURN_ID:
                    _session_state.rejected_steer_requests.append(_session_state.params)
                    runtime.write({"jsonrpc": "2.0", "id": _session_state.steer_request["id"], "error": {"code": -32000, "message": f"expected active turn id {_session_state.params.get('expectedTurnId')} but found {runtime.TURN_ID}"}})
                else:
                    _session_state.steer_requests.append(_session_state.params)
                    runtime.write({"jsonrpc": "2.0", "id": _session_state.steer_request["id"], "result": {"turnId": runtime.TURN_ID}})
                    # Lets a test see how many steers the held turn has taken so far.
                    runtime.Path(str(runtime.sys.argv[0]) + ".steers-received").write_text(str(len(_session_state.steer_requests)), encoding="utf-8")
            elif not _session_state.answer_read_while_held(_session_state.steer_request):
                runtime.write({"jsonrpc": "2.0", "id": _session_state.steer_request.get("id"), "error": {"code": -32601, "message": "Unsupported fixture request."}})
    if not _session_state.resume.exists():
        runtime.os._exit(3)
    _session_state.ready.unlink(missing_ok=True)
    _session_state.resume.unlink(missing_ok=True)
    if _session_state.steer_requests or _session_state.rejected_steer_requests:
        _session_state.saved_history = _session_state.serial_history()
        _session_state.saved_history["steerRequests"] = _session_state.saved_history.get("steerRequests", []) + _session_state.steer_requests
        _session_state.saved_history["rejectedSteerRequests"] = _session_state.saved_history.get("rejectedSteerRequests", []) + _session_state.rejected_steer_requests
        # Codex keeps input steered into a turn in that turn's history, as user messages.
        if _session_state.steer_requests and _session_state.saved_history.get("messages"):
            _session_state.saved_history["messages"][-1]["steers"] = [
                "\n".join(item.get("text", "") for item in request.get("input", []) if item.get("type") == "text")
                for request in _session_state.steer_requests
            ]
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
    if completes:
        runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
            "threadId": runtime.THREAD_ID,
            "turn": {"id": runtime.TURN_ID, "status": "completed"},
        }})


def serial_queue(runtime, _session_state, message):
    _session_state.hold_marker = runtime.Path(str(runtime.sys.argv[0]) + ".hold-next-queued-turn")
    # A numeric marker allows time for UI relaunch before the explicit release.
    hold = _session_state.hold_marker.read_text(encoding="utf-8").strip()
    _session_state.hold_marker.unlink(missing_ok=True)
    _session_state.ready = runtime.Path(str(runtime.sys.argv[0]) + ".queued-turn-ready")
    _session_state.release = runtime.Path(str(runtime.sys.argv[0]) + ".queued-turn-release")
    _session_state.held_turn_id = runtime.TURN_ID
    _session_state.ready.write_text("A targeted queued turn is active.\n", encoding="utf-8")
    _session_state.deadline = runtime.time.monotonic() + (int(hold) if hold.isdecimal() else 30)
    _session_state.steer_requests = []
    _session_state.rejected_steer_requests = []
    completed_before_steer = False
    while not _session_state.release.exists() and runtime.time.monotonic() < _session_state.deadline:
        _session_state.readable, _session_state._, _session_state._ = runtime.stdin_select(0.02)
        if not _session_state.readable:
            continue
        try:
            _session_state.queued_request = runtime.json.loads(runtime.sys.stdin.readline())
        except runtime.json.JSONDecodeError:
            continue
        if _session_state.queued_request.get("method") == "thread/items/list":
            runtime.write({"jsonrpc": "2.0", "id": _session_state.queued_request.get("id"), "result": {"data": [], "nextCursor": None}})
        elif _session_state.queued_request.get("method") == "turn/steer":
            complete_first = runtime.Path(str(runtime.sys.argv[0]) + ".complete-before-steer-rejection")
            if complete_first.exists():
                complete_first.unlink()
                runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                    "threadId": runtime.THREAD_ID, "turn": {"id": runtime.TURN_ID, "status": "completed"},
                }})
                runtime.time.sleep(2)
                _session_state.rejected_steer_requests.append(_session_state.queued_request.get("params", {}))
                runtime.write({"jsonrpc": "2.0", "id": _session_state.queued_request["id"], "error": {"code": -32000, "message": "no active turn to steer"}})
                completed_before_steer = True
                break
            _session_state.rejection = runtime.Path(str(runtime.sys.argv[0]) + ".reject-next-steer")
            if _session_state.rejection.exists():
                _session_state.message_text = _session_state.rejection.read_text(encoding="utf-8").strip()
                _session_state.rejection.unlink(missing_ok=True)
                _session_state.rejected_steer_requests.append(_session_state.queued_request.get("params", {}))
                _session_state.error_code = -32010 if _session_state.message_text == "The expected turn ID is stale." else -32000
                runtime.write({"jsonrpc": "2.0", "id": _session_state.queued_request["id"], "error": {"code": _session_state.error_code, "message": _session_state.message_text}})
            else:
                _session_state.params = _session_state.queued_request.get("params", {})
                _session_state.steer_requests.append(_session_state.params)
                runtime.write({"jsonrpc": "2.0", "id": _session_state.queued_request["id"], "result": {"turnId": runtime.TURN_ID}})
        elif not _session_state.answer_read_while_held(_session_state.queued_request):
            runtime.write({"jsonrpc": "2.0", "id": _session_state.queued_request.get("id"), "error": {"code": -32601, "message": "Unsupported fixture request."}})
    _session_state.held_turn_id = None
    _session_state.ready.unlink(missing_ok=True)
    _session_state.released = _session_state.release.exists() or completed_before_steer
    _session_state.release.unlink(missing_ok=True)
    if not _session_state.released:
        runtime.os._exit(3)
    _session_state.saved_history = _session_state.serial_history()
    _session_state.saved_history["steerRequests"] = _session_state.saved_history.get("steerRequests", []) + _session_state.steer_requests
    _session_state.saved_history["rejectedSteerRequests"] = _session_state.saved_history.get("rejectedSteerRequests", []) + _session_state.rejected_steer_requests
    _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
    if not completed_before_steer:
        runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
            "threadId": runtime.THREAD_ID,
            "turn": {"id": runtime.TURN_ID, "status": "completed"},
        }})


def serial_success(runtime, _session_state, message):
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "completed"},
    }})
