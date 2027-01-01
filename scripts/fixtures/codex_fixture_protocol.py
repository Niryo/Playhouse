"""Thread, model, question, and account protocol handlers."""

import codex_fixture_turn_scenarios as _scenarios
import codex_fixture_plugin as _plugin
import threading


def initialize(runtime, _session_state, message):
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"serverInfo": {"name": "playhouse-fixture", "version": "1"}}})


def models(runtime, _session_state, message):
    models = [
        {"id": "gpt-6-luna", "displayName": "GPT-6 Luna", "isDefault": True,
         "supportedReasoningEfforts": [{"reasoningEffort": level} for level in ["low", "medium", "high", "xhigh"]]},
        {"id": "gpt-6-sol", "displayName": "GPT-6 Sol", "isDefault": False,
         "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]},
        {"id": "gpt-6-mini", "displayName": "GPT-6 Mini", "isDefault": False,
         "supportedReasoningEfforts": ["low", "medium"]},
        {"id": "gpt-5.6-luna", "displayName": "GPT-5.6 Luna", "isDefault": False,
         "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]},
        # Superseded in a family whose newest entry is not the default model, so a
        # test can tell "followed the family forward" from "no selection loaded yet".
        {"id": "gpt-5.6-sol", "displayName": "GPT-5.6 Sol", "isDefault": False,
         "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]},
    ]
    models_override = runtime.Path(str(runtime.sys.argv[0]) + ".models-override")
    if models_override.exists():
        models = runtime.json.loads(models_override.read_text(encoding="utf-8"))
    if runtime.Path(str(runtime.sys.argv[0]) + ".models-delay").exists():
        runtime.time.sleep(1)
    # `<executable>.models-hold` holds the list until the test removes it (at most 60 s), for a
    # window that reads the cached list more slowly than the one-second delay.
    hold = runtime.Path(str(runtime.sys.argv[0]) + ".models-hold")
    deadline = runtime.time.time() + 60
    while hold.exists() and runtime.time.time() < deadline:
        runtime.time.sleep(0.1)
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"data": models}})


def config_read(runtime, _session_state, message):
    # Codex's effective configuration: the servers a test seeds in `<executable>.mcp-status`
    # stand for the ones its config.toml defines, which Playhouse then probes one at a time.
    # `<executable>.config-read-fail` makes it fail, as a Codex that can't list its servers.
    if runtime.Path(str(runtime.sys.argv[0]) + ".config-read-fail").exists():
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32601, "message": "Fixture config/read is unavailable."}})
        return
    seeded = runtime.Path(str(runtime.sys.argv[0]) + ".mcp-status")
    servers = runtime.json.loads(seeded.read_text(encoding="utf-8")) if seeded.exists() else []
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {
        "config": {"mcp_servers": {server["name"]: {} for server in servers}}, "origins": {}}})


def mcp_status(runtime, _session_state, message):
    # Answered on its own thread, as Codex answers each server when it has started,
    # so a slow server doesn't hold back the others asked at the same time.
    _plugin._locked_writes(runtime)
    threading.Thread(target=_answer_mcp_status, args=(runtime, message), daemon=True).start()


def _answer_mcp_status(runtime, message):
    # The servers a test seeds in `<executable>.mcp-status`, as Codex lists the ones
    # its own configuration defines; `serverName` asks about that one server only.
    # Each request is logged to `<executable>.mcp-status-log` as it arrives, and
    # `<executable>.mcp-status-delay` holds the seconds the answer takes, as Codex
    # waits for slow servers to start before it answers.
    base = str(runtime.sys.argv[0])
    name = (message.get("params") or {}).get("serverName")
    with open(base + ".mcp-status-log", "a", encoding="utf-8") as log:
        log.write(runtime.json.dumps({"method": "mcpServerStatus/list", "serverName": name}) + "\n")
    delay = runtime.Path(base + ".mcp-status-delay")
    if delay.exists():
        runtime.time.sleep(float(delay.read_text(encoding="utf-8").strip() or "0"))
    # While `<executable>.mcp-status-hold` (every server) or `<executable>.mcp-status-hold-<name>`
    # (that server) exists the answer waits, up to five minutes, since a GTK test takes many
    # slow accessibility reads before it releases it.
    holds = [runtime.Path(base + ".mcp-status-hold")] + ([runtime.Path(base + ".mcp-status-hold-" + name)] if name else [])
    held_until = runtime.time.monotonic() + 300
    while any(hold.exists() for hold in holds) and runtime.time.monotonic() < held_until:
        runtime.time.sleep(0.1)
    # `<executable>.mcp-status-fail` makes the request fail, as when Codex can't be asked, and
    # `<executable>.mcp-status-fail-<name>` makes that one server's request fail.
    if runtime.Path(base + ".mcp-status-fail").exists() or (name and runtime.Path(base + ".mcp-status-fail-" + name).exists()):
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32603, "message": "Fixture MCP status is unavailable."}})
        return
    seeded = runtime.Path(base + ".mcp-status")
    servers = runtime.json.loads(seeded.read_text(encoding="utf-8")) if seeded.exists() else []
    # A sign-in finishes when a test writes the server's name to
    # `<executable>.mcp-callback`, as the browser's redirect would.
    callback = runtime.Path(base + ".mcp-callback")
    signed_in = set(callback.read_text(encoding="utf-8").split("\n")) if callback.exists() else set()
    servers = [{**server, "authStatus": "oAuth"} if server.get("name") in signed_in and server.get("authStatus") == "notLoggedIn" else server
               for server in servers if name is None or server.get("name") == name]
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"data": servers, "nextCursor": None}})


def mcp_login(runtime, _session_state, message):
    # Codex's sign-in start: the link to open. Each start is logged.
    name = message.get("params", {}).get("name")
    with open(str(runtime.sys.argv[0]) + ".mcp-login", "a", encoding="utf-8") as starts:
        starts.write(runtime.json.dumps({"name": name}) + "\n")
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {
        "authorizationUrl": f"https://auth.example.test/codex/authorize?server={name}", "loginId": f"fixture-login-{name}"}})


def thread_instructions(saved, thread_id):
    """The instructions the thread was started with: another task's thread may have started since."""
    started = [start["developerInstructions"] for start in saved.get("threadStarts", []) if start.get("threadID") == thread_id]
    return started[-1] if started else saved.get("threadStartDeveloperInstructions")


def goal_message(turn_id, suffix, phase, text):
    return {"id": f"{turn_id}-{suffix}", "type": "agentMessage", "phase": phase, "text": text}


def emit_goal_item(runtime, thread_id, turn_id, item):
    runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
        "threadId": thread_id, "turnId": turn_id, "item": item}})


def complete_goal(runtime, _session_state):
    """Like Codex, a Goal turn marks its Goal complete before it writes its answer and ends: the state
    directory's `complete-goal` does the first and `finish-goal-turn` the second, on a Goal read."""
    if not _session_state.goal_path.is_file():
        return
    goal = runtime.json.loads(_session_state.goal_path.read_text(encoding="utf-8"))
    thread_id = goal["threadId"]
    turn_id = _session_state.goal_turns.get(thread_id)
    complete = _session_state.fixture_state_directory / "complete-goal"
    finish = _session_state.fixture_state_directory / "finish-goal-turn"
    if turn_id and complete.exists():
        complete.unlink()
        goal.update({"status": "complete", "timeUsedSeconds": 7})
        _session_state.goal_path.write_text(runtime.json.dumps(goal), encoding="utf-8")
        runtime.write({"jsonrpc": "2.0", "method": "thread/goal/updated", "params": {"threadId": thread_id, "goal": goal}})
    elif turn_id and finish.exists():
        finish.unlink()
        final = goal_message(turn_id, "final", "final_answer", f"Goal work: {goal['objective']}")
        emit_goal_item(runtime, thread_id, turn_id, final)
        runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
            "threadId": thread_id, "turn": {"id": _session_state.goal_turns.pop(thread_id), "status": "completed", "items": [final]}}})


def get_goal(runtime, _session_state, message):
    if "-single-server" in _session_state.mode:
        complete_goal(runtime, _session_state)
    if _session_state.mode.endswith("-goal-continuation"):
        _scenarios.finish_goal_continuation(runtime, _session_state)
    _session_state.goal = runtime.json.loads(_session_state.goal_path.read_text(encoding="utf-8")) if _session_state.goal_path.is_file() else None
    if _session_state.goal is not None:
        thread_id = _session_state.goal["threadId"]
        turn_id = _session_state.goal_turns.get(thread_id)
        release_progress = _session_state.fixture_state_directory / "release-goal-progress"
        if turn_id and release_progress.exists():
            release_progress.unlink()
            emit_goal_item(runtime, thread_id, turn_id,
                           goal_message(turn_id, "verified", "commentary", "Verified the shared server."))
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"goal": _session_state.goal}})


def set_goal(runtime, _session_state, message):
    _session_state.params = message.get("params", {})
    _session_state.goal = runtime.json.loads(_session_state.goal_path.read_text(encoding="utf-8")) if _session_state.goal_path.is_file() else {
        "threadId": _session_state.params.get("threadId"), "objective": "", "status": "active",
        "tokenBudget": None, "tokensUsed": None, "timeUsedSeconds": 0,
    }
    _session_state.goal.update({key: value for key, value in _session_state.params.items() if key in {"objective", "status"}})
    _session_state.goal_path.write_text(runtime.json.dumps(_session_state.goal), encoding="utf-8")
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"goal": _session_state.goal}})
    if "-single-server" in _session_state.mode:
        # Like Codex, the server tells every client on it that the Goal changed, starts
        # a work turn for an active Goal, and ends it when the Goal is paused.
        runtime.write({"jsonrpc": "2.0", "method": "thread/goal/updated",
               "params": {"threadId": _session_state.goal["threadId"], "goal": _session_state.goal}})
        goal_thread = _session_state.goal["threadId"]
        if _session_state.goal["status"] == "active" and goal_thread not in _session_state.goal_turns:
            _session_state.goal_turns[goal_thread] = f"turn-goal-{runtime.uuid.uuid4()}"
            runtime.write({"jsonrpc": "2.0", "method": "turn/started", "params": {
                "threadId": goal_thread, "turn": {"id": _session_state.goal_turns[goal_thread], "status": "inProgress"}}})
            turn_id = _session_state.goal_turns[goal_thread]
            emit_goal_item(runtime, goal_thread, turn_id,
                           goal_message(turn_id, "checking", "commentary", "Checking the shared server."))
        elif _session_state.goal["status"] != "active" and goal_thread in _session_state.goal_turns:
            turn_id = _session_state.goal_turns.pop(goal_thread)
            final = goal_message(turn_id, "final", "final_answer", f"Goal work: {_session_state.goal['objective']}")
            emit_goal_item(runtime, goal_thread, turn_id, final)
            # Repeat streamed messages and include an activity only in the terminal envelope.
            items = [
                goal_message(turn_id, "checking", "commentary", "Checking the shared server."),
                goal_message(turn_id, "verified", "commentary", "Verified the shared server."),
                final,
                {"id": f"{turn_id}-check", "type": "commandExecution", "status": "completed",
                 "command": "echo goal-check", "aggregatedOutput": "goal-check", "durationMs": 12},
            ]
            runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                "threadId": goal_thread, "turn": {"id": turn_id, "status": "interrupted", "items": items}}})


def clear_goal(runtime, _session_state, message):
    _session_state.goal_path.unlink(missing_ok=True)
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {}})
    if "-single-server" in _session_state.mode:
        goal_thread = message.get("params", {}).get("threadId")
        runtime.write({"jsonrpc": "2.0", "method": "thread/goal/cleared", "params": {"threadId": goal_thread}})
        if goal_thread in _session_state.goal_turns:
            runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
                "threadId": goal_thread, "turn": {"id": _session_state.goal_turns.pop(goal_thread), "status": "completed"}}})


def skill_roots(runtime, _session_state, message):
    # Records the bridged skill folders Playhouse hands the shared app-server.
    _session_state.history = _session_state.serial_history()
    _session_state.history["skillExtraRoots"] = message.get("params", {}).get("extraRoots", [])
    _session_state.history["skillExtraRootsCalls"] = _session_state.history.get("skillExtraRootsCalls", 0) + 1
    _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {}})


def wait_for_release(runtime, name, description):
    """Pauses at a protocol point when the test created `<fixture>.<name>-pause`. The pause
    marker can specify seconds to wait (60 otherwise), as the Claude Code fixture's does."""
    base = str(runtime.sys.argv[0])
    try:
        wait_seconds = runtime.Path(base + f".{name}-pause").read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        return
    runtime.Path(base + f".{name}-ready").write_text(f"{description}\n", encoding="utf-8")
    release = runtime.Path(base + f".{name}-release")
    deadline = runtime.time.monotonic() + (int(wait_seconds) if wait_seconds.isdecimal() else 60)
    while not release.exists() and runtime.time.monotonic() < deadline:
        runtime.time.sleep(0.02)
    if not release.exists():
        runtime.os._exit(3)


def start_thread(runtime, _session_state, message):
    # A slow provider start: the turn is still launching and nothing was sent to it yet.
    wait_for_release(runtime, "thread-start", "Codex is starting the thread.")
    # `-single-server` modes run several tasks' threads on one server.
    # The thread replacing a missing one gets an ID of its own, as a real new thread does.
    # `-fresh-threads-` modes answer every thread/start with a new thread, as the real
    # app-server does, so a test can tell a fresh session from a resumed one.
    if "-question-isolation-" in _session_state.mode or "-single-server" in _session_state.mode \
            or "-fresh-threads-" in _session_state.mode \
            or getattr(_session_state, "replaces_missing_thread", False):
        runtime.THREAD_ID = str(runtime.uuid.uuid4())
        _session_state.replaces_missing_thread = False
    _session_state.thread_start_instructions = message.get("params", {}).get("developerInstructions")
    if _session_state.serial_mode:
        _session_state.history = _session_state.serial_history()
        if _session_state.history.get("threadID") is not None:
            runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32001, "message": "This fixture thread already exists; resume it instead of starting another."}})
            return
        runtime.THREAD_ID = str(runtime.uuid.uuid4())
        _session_state.history["threadID"] = runtime.THREAD_ID
        _session_state.history["threadStartDeveloperInstructions"] = _session_state.thread_start_instructions
        _session_state.history["events"].append({"method": "thread/start", "threadID": runtime.THREAD_ID})
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
    else:
        _session_state.history = _session_state.serial_history()
        _session_state.history.update({
            "threadID": runtime.THREAD_ID,
            "threadStartDeveloperInstructions": _session_state.thread_start_instructions,
            "threadStartConfig": message.get("params", {}).get("config"),
            "threadStartCwd": message.get("params", {}).get("cwd"),
            "threadStartRuntimeWorkspaceRoots": message.get("params", {}).get("runtimeWorkspaceRoots", []),
            "threadStartCount": _session_state.history.get("threadStartCount", 0) + 1,
        })
        _session_state.history.setdefault("threadStarts", []).append({
            "threadID": runtime.THREAD_ID,
            "developerInstructions": _session_state.thread_start_instructions,
            "sandbox": message["params"].get("sandbox"),
            "approvalPolicy": message["params"].get("approvalPolicy"),
        })
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"thread": {"id": runtime.THREAD_ID}, "model": message.get("params", {}).get("model", "gpt-6-luna")}})


def resume_thread(runtime, _session_state, message):
    # A one-shot marker: Codex no longer has the thread (its rollout was deleted) and
    # answers the resume the way the real app-server does.
    missing_thread = runtime.Path(str(runtime.sys.argv[0]) + ".missing-thread")
    if missing_thread.is_file():
        missing_thread.unlink(missing_ok=True)
        _session_state.replaces_missing_thread = True
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {
            "code": -32600,
            "message": f"no rollout found for thread id {message['params']['threadId']}",
        }})
        return
    if "-question-isolation-" in _session_state.mode or "-single-server" in _session_state.mode \
            or "-fresh-threads-" in _session_state.mode:
        runtime.THREAD_ID = message["params"]["threadId"]
    if "-single-server" in _session_state.mode:
        with open(_session_state.fixture_state_directory / f"{runtime.Path(runtime.sys.argv[0]).name}.resumes", "a", encoding="utf-8") as handle:
            handle.write(runtime.json.dumps({"threadId": runtime.THREAD_ID, "model": message["params"].get("model")}) + "\n")
    _session_state.resume_error = runtime.Path(str(runtime.sys.argv[0]) + ".resume-error")
    if _session_state.resume_error.is_file():
        _session_state.resume_error.unlink(missing_ok=True)
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {
            "code": -32010,
            "message": "Fixture thread resume failed after receiving fixture-secret.",
        }})
        return
    if _session_state.serial_mode:
        _session_state.requested_thread_id = message.get("params", {}).get("threadId")
        _session_state.history = _session_state.serial_history()
        if not _session_state.history.get("threadID") or _session_state.requested_thread_id != _session_state.history["threadID"]:
            runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32002, "message": "The requested thread does not match the fixture's existing thread."}})
            return
        runtime.THREAD_ID = _session_state.history["threadID"]
        _session_state.history["events"].append({"method": "thread/resume", "threadID": runtime.THREAD_ID})
        _session_state.history.setdefault("threadResumeDeveloperInstructions", []).append(
            message.get("params", {}).get("developerInstructions")
        )
        _session_state.history.setdefault("threadResumeModels", []).append(message.get("params", {}).get("model"))
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
    else:
        _session_state.history = _session_state.serial_history()
        _session_state.history.update({
            "threadID": runtime.THREAD_ID,
            "threadResumeCount": _session_state.history.get("threadResumeCount", 0) + 1,
            "threadResumeConfig": message.get("params", {}).get("config"),
        })
        _session_state.history.setdefault("threadResumes", []).append(message.get("params", {}).get("threadId"))
        _session_state.history.setdefault("threadResumeDeveloperInstructions", []).append(
            message.get("params", {}).get("developerInstructions")
        )
        _session_state.history.setdefault("threadResumeModels", []).append(message.get("params", {}).get("model"))
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
    resumed_model = message.get("params", {}).get("model", "gpt-6-luna")
    # Codex ignores the requested model when it still has the thread open (a
    # turn on it just ended) and reports the thread's own; a one-shot marker
    # names the model that loaded thread keeps.
    kept_model = runtime.Path(str(runtime.sys.argv[0]) + ".resume-keeps-model")
    if kept_model.is_file():
        _session_state.history = _session_state.serial_history()
        _session_state.history.setdefault("threadResumeKeptModels", []).append(
            {"requested": resumed_model, "reported": kept_model.read_text(encoding="utf-8").strip()}
        )
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.history), encoding="utf-8")
        resumed_model = _session_state.history["threadResumeKeptModels"][-1]["reported"]
        kept_model.unlink(missing_ok=True)
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"thread": {"id": runtime.THREAD_ID}, "model": resumed_model}})


def answer_question(runtime, _session_state, message):
    if "-question-isolation-" in _session_state.mode:
        runtime.THREAD_ID, runtime.TURN_ID = runtime.question_contexts.pop(message["id"])
    if "error" in message:
        _session_state.answers = None
        _session_state.rejection_message = message.get("error", {}).get("message", "")
        if "private Playhouse status nudge" in _session_state.rejection_message:
            with runtime.Path(str(runtime.sys.argv[0]) + ".private-reminder-question-rejection").open("a", encoding="utf-8") as _session_state.stream:
                _session_state.stream.write(_session_state.rejection_message + "\n")
    else:
        _session_state.answers = message.get("result", {}).get("answers")
    if "-slow" in _session_state.mode and not _session_state.mode.endswith("-interrupted"):
        runtime.time.sleep(2)
    _session_state.expected_answers = {
        "color": {"answers": ["Blue"]},
        "token": {"answers": ["fixture-secret"]},
    }
    if "-nonblocking" in _session_state.mode:
        _session_state.expected_answers = {"color": {"answers": ["Custom approach"]}, "token": {"answers": ["fixture-secret"]}}
    elif runtime.is_restart_question_mode(_session_state.mode):
        _session_state.no_secret_fixture = _session_state.mode.endswith("-restart-question-no-secret")
        _session_state.secret_stage = runtime.Path(str(runtime.sys.argv[0]) + ".secret-stage").exists()
        _session_state.expected_answers = (
            {"color": {"answers": ["Blue"]}}
            if _session_state.no_secret_fixture and not _session_state.secret_stage
            else ({"color": {"answers": ["Green"]}, "token": {"answers": ["fixture-secret"]}}
                  if _session_state.no_secret_fixture else {"token": {"answers": ["fixture-secret"]}})
        )
    elif _session_state.mode.endswith("-nonblocking-slow"):
        _session_state.expected_answers["color"] = {"answers": ["Custom approach"]}
    if _session_state.mode.endswith("-user-question"):
        _session_state.expected_answers = {"question_action": {"answers": ["Continue"]}}
    _session_state.failed = _session_state.mode.endswith("-empty") or _session_state.mode.endswith("-fail") or _session_state.answers != _session_state.expected_answers
    if not _session_state.failed and "-question-isolation-" in _session_state.mode and runtime.THREAD_ID == runtime.first_question_thread and runtime.question_rounds[runtime.THREAD_ID] == 1:
        runtime.question_request(901, followup=True)
        return
    if "-question-isolation-" in _session_state.mode:
        _session_state.isolation_turns[runtime.THREAD_ID] = (runtime.TURN_ID, _session_state.answers)
    if not _session_state.failed and runtime.Path(str(runtime.sys.argv[0]) + ".outcome-hold").exists():
        _session_state.active = runtime.Path(str(runtime.sys.argv[0]) + ".outcome-active")
        _session_state.release = runtime.Path(str(runtime.sys.argv[0]) + ".outcome-release")
        _session_state.active.write_text("The answered fixture turn is waiting for its explicit outcome.\n", encoding="utf-8")
        # The hold file may name how many seconds to wait for the release (30 when empty), for a
        # suite whose steps during the held turn take longer.
        try:
            hold_seconds = float(runtime.Path(str(runtime.sys.argv[0]) + ".outcome-hold").read_text(encoding="utf-8").strip() or 30)
        except (OSError, ValueError):
            hold_seconds = 30
        _session_state.deadline = runtime.time.monotonic() + hold_seconds
        while not _session_state.release.exists() and runtime.time.monotonic() < _session_state.deadline:
            _session_state.drain_pending_stdin()
            runtime.time.sleep(0.02)
        _session_state.was_released = _session_state.release.exists()
        _session_state.active.unlink(missing_ok=True)
        _session_state.release.unlink(missing_ok=True)
        if not _session_state.was_released:
            runtime.os._exit(3)
    if not _session_state.failed and runtime.is_restart_question_mode(_session_state.mode):
        runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
            "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
            "item": {"id": f"item_recovered_answer_{runtime.TURN_ID}", "type": "agentMessage", "phase": "final_answer", "text": runtime.answer_text(_session_state.turn_message)},
        }})
    else:
        _session_state.echoed = runtime.echoed_outcome_answer(_session_state.turn_message)
        if not _session_state.failed and _session_state.echoed:
            runtime.write({"jsonrpc": "2.0", "method": "item/completed", "params": {
                "threadId": runtime.THREAD_ID, "turnId": runtime.TURN_ID,
                "item": {
                    "id": "item_playhouse_echoed_outcome",
                    "type": "agentMessage",
                    "phase": "final_answer",
                    "text": _session_state.echoed,
                },
            }})
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID,
        "turn": {"id": runtime.TURN_ID, "status": "interrupted" if _session_state.mode.endswith("-interrupted") else ("failed" if _session_state.failed else "completed"),
                 **({"error": {"message": "Codex interrupted this turn."}} if _session_state.mode.endswith("-interrupted") else ({"error": {"message": "Question response was missing or incorrect."}} if _session_state.failed else {}))},
    }})


def steer_turn(runtime, _session_state, message):
    _session_state.params = message.get("params", {})
    if _session_state.params.get("threadId") != runtime.THREAD_ID or _session_state.params.get("expectedTurnId") != runtime.TURN_ID:
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32010, "message": "The expected turn ID is stale."}})
    else:
        _session_state.saved_history = _session_state.serial_history()
        _session_state.saved_history.setdefault("steerRequests", []).append(_session_state.params)
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"turnId": runtime.TURN_ID}})


def interrupt_turn(runtime, _session_state, message):
    params = message.get("params", {})
    if _scenarios.interrupt_goal_continuation(runtime, params):
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {}})
        return
    thread_id = params.get("threadId")
    turn_id = _session_state.goal_turns.get(thread_id)
    if turn_id and params.get("turnId") == turn_id and _session_state.goal:
        # Acknowledge Stop without a terminal event after sending a final item.
        emit_goal_item(runtime, thread_id, turn_id,
                       goal_message(turn_id, "final", "final_answer", f"Goal work: {_session_state.goal['objective']}"))
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {}})


def compact_thread(runtime, _session_state, message):
    _session_state.params = message.get("params", {})
    if _session_state.params.get("threadId") != runtime.THREAD_ID:
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32005, "message": "Unknown fixture thread."}})
        return
    _session_state.saved_history = _session_state.serial_history()
    _session_state.saved_history.setdefault("rpcOrder", []).append({"method": "thread/compact/start"})
    if runtime.Path(str(runtime.sys.argv[0]) + ".compact-fail").exists():
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32020, "message": "Fixture compaction failed."}})
        return
    turn_list = _session_state.saved_history.get("messages") or _session_state.saved_history.get("turns") or []
    compaction_index = len(_session_state.saved_history.get("compactions", [])) + 1
    compaction_turn_id = f"turn_compaction_{compaction_index}"
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {}})
    runtime.write({"jsonrpc": "2.0", "method": "turn/started", "params": {
        "threadId": runtime.THREAD_ID, "turn": {"id": compaction_turn_id, "status": "inProgress"},
    }})
    # Accept reads while compaction is pending. Starting work in this
    # interval is a protocol error, even though the start RPC succeeded.
    _session_state.deadline = runtime.time.monotonic() + 0.3
    while runtime.time.monotonic() < _session_state.deadline:
        _session_state.readable, _session_state._, _session_state._ = runtime.stdin_select(0.02)
        if not _session_state.readable:
            continue
        _session_state.incoming = runtime.json.loads(runtime.sys.stdin.readline())
        if _session_state.incoming.get("method") == "turn/start":
            runtime.write({"jsonrpc": "2.0", "id": _session_state.incoming["id"], "error": {
                "code": -32020, "message": "Work started before compaction completed.",
            }})
        else:
            _session_state.handle_message(_session_state.incoming)
    _session_state.saved_history.setdefault("rpcOrder", []).append({"method": "compaction/completed"})
    if runtime.Path(str(runtime.sys.argv[0]) + ".compact-terminal-fail").exists():
        _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
        runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
            "threadId": runtime.THREAD_ID, "turn": {"id": compaction_turn_id, "status": "failed",
            "error": {"message": "Compaction failed after acknowledgment."}}, "usage": {},
        }})
        return
    record = {
        "afterTurnCount": len(turn_list),
        "turnID": turn_list[-1].get("turnID") if turn_list else None,
        "item": {"id": f"item_playhouse_compaction_{compaction_index}", "type": "contextCompaction"},
    }
    _session_state.saved_history.setdefault("compactions", []).append(record)
    _session_state.history_path.write_text(runtime.json.dumps(_session_state.saved_history), encoding="utf-8")
    runtime.write({"jsonrpc": "2.0", "method": "turn/completed", "params": {
        "threadId": runtime.THREAD_ID, "turn": {"id": compaction_turn_id, "status": "completed"}, "usage": {},
    }})


def read_thread(runtime, _session_state, message):
    if message.get("params", {}).get("threadId") != runtime.CHILD_THREAD_ID:
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32005, "message": "Unknown fixture child thread."}})
        return
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {"thread": {"id": runtime.CHILD_THREAD_ID, "turns": []}}})


def list_turns(runtime, _session_state, message):
    if message.get("params", {}).get("threadId") == runtime.THREAD_ID and runtime.TURN_ID:
        # A client that reconnects mid-turn learns the turn is still running.
        held = (getattr(_session_state, "held_turn_id", None) == runtime.TURN_ID
                or runtime.Path(str(runtime.sys.argv[0]) + ".interrupt-ready").exists())
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {
            "data": [{"id": runtime.TURN_ID, "status": "inProgress" if held else "completed"}],
            "nextCursor": None,
        }})
        return
    if message.get("params", {}).get("threadId") != runtime.CHILD_THREAD_ID:
        runtime.write({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32005, "message": "Unknown fixture child thread."}})
        return
    runtime.write({"jsonrpc": "2.0", "id": message["id"], "result": {
        "data": [{"id": runtime.CHILD_TURN_ID, "status": "completed"}],
        "nextCursor": None,
    }})
