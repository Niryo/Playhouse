"""Exercise the Linux bridge with both normal and confined CLI processes."""

import json
import os
from pathlib import Path
import subprocess
import sys


cli, data_directory = sys.argv[1:]
environment = {**os.environ, "PLAYHOUSE_DATA_DIRECTORY": data_directory}


def run(*arguments, confined=False, status=0):
    command = ["setpriv", "--no-new-privs", cli] if confined else [cli]
    result = subprocess.run(
        [*command, *arguments], env=environment, capture_output=True, text=True, timeout=30
    )
    if result.returncode != status:
        raise RuntimeError(f"{command + list(arguments)} exited {result.returncode}: {result.stdout} {result.stderr}")
    return json.loads(result.stdout)


daemon = run("status")["result"]["processID"]
runtime = Path(environment["XDG_RUNTIME_DIR"]) / "playhouse"
if not any(path.is_socket() for path in runtime.glob("*.sock")):
    raise RuntimeError(f"No Playhouse socket in {runtime}")
run("task", "list", confined=True)
for arguments in [("status",), ("daemon", "shutdown")]:
    response = run(*arguments, confined=True, status=1)
    if response["error"]["code"] != "forbidden":
        raise RuntimeError(f"Unexpected response for confined {arguments}: {response}")
if run("status")["result"]["processID"] != daemon:
    raise RuntimeError("A confined client caused the daemon to restart.")
print("Linux bridge: XDG socket and confined CLI command restrictions passed.")
