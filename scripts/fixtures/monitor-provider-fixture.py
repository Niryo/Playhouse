#!/usr/bin/env python3
"""Exercise monitor catalog discovery and unattended actions without a provider account."""
import json
import os
from pathlib import Path
import subprocess
import sys

provider = Path(sys.argv[0]).name.split("-")[0]
args = sys.argv[1:]


def serve_claude_catalog():
    for line in sys.stdin:
        request = json.loads(line)
        if request.get("request", {}).get("subtype") == "initialize":
            payload = {"models": [{"value": "monitor-test-model", "displayName": "Claude Monitor Model"}]}
            print(json.dumps({"type": "control_response", "response": {
                "subtype": "success", "request_id": request["request_id"], "response": payload,
            }}), flush=True)


if provider == "claude" and "stream-json" in args:
    serve_claude_catalog()
    sys.exit(0)

prompt = args[-1]
stop = "Return a JSON object with just the boolean key stop." in prompt or "Set stop to true only when" in prompt
asks = "Request input" in prompt
decision = {"stop": "Finish monitoring" in prompt}


def require(*flags):
    if any(flag not in args for flag in flags):
        sys.exit("Incorrect unattended invocation")


if not stop and "Publish progress with prompt settings" in prompt:
    require("--model")
    expected_model = "gpt-6-sol" if provider == "codex" else "monitor-test-model"
    assert args[args.index("--model") + 1] == expected_model
    if provider == "claude":
        require("--effort")
        assert args[args.index("--effort") + 1] == "high"
    elif provider == "codex":
        assert 'model_reasoning_effort="high"' in [
            value for flag, value in zip(args, args[1:]) if flag == "-c"
        ]


if provider == "claude":
    require("--print", "--dangerously-skip-permissions", "--no-session-persistence", "json")
    response = {"is_error": False, "result": "Done"}
    if stop:
        require("--json-schema")
        assert json.loads(args[args.index("--json-schema") + 1])["required"] == ["stop"]
        response["structured_output"] = decision
    if asks:
        response["permission_denials"] = [{"tool_name": "AskUserQuestion"}]
    print(json.dumps(response))
elif provider == "codex":
    require("exec", "--ephemeral", "--json", "danger-full-access", 'approval_policy="never"')
    require("--output-schema")
    schema = Path(args[args.index("--output-schema") + 1])
    assert json.loads(schema.read_text())["required"] == (["needsInput", "stop"] if stop else ["needsInput"])
    path = Path(args[args.index("--output-last-message") + 1])
    answer = {"needsInput": asks}
    if stop:
        answer.update(decision)
    path.write_text(json.dumps(answer), encoding="utf-8")
    print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1}}))
else:
    sys.exit("Unknown provider fixture")

if not stop and not asks:
    subprocess.run([os.environ["PLAYHOUSE_CLI"], "monitor", "notify", os.environ["PLAYHOUSE_MONITOR_ID"],
                    "--message", f"{provider} action ran"], check=True, stdout=subprocess.DEVNULL)
