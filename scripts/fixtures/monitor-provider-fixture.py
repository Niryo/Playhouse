#!/usr/bin/env python3
"""Exercise each unattended provider CLI contract without a provider account."""
import json
import os
from pathlib import Path
import subprocess
import sys

provider = Path(sys.argv[0]).name.split("-")[0]
args = sys.argv[1:]
prompt = args[-1]
stop = "Return a JSON object with just the boolean key stop." in prompt or "Set stop to true only when" in prompt
asks = "Request input" in prompt
decision = {"stop": "Finish monitoring" in prompt}


def require(*flags):
    if any(flag not in args for flag in flags):
        sys.exit("Incorrect unattended invocation")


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
