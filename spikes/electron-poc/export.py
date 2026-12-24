"""Export only the markdown needed by the local benchmark."""
import json
import os
from pathlib import Path
import re
import subprocess

db = Path.home() / "Library/Application Support/Playhouse/Conversations-v1.sqlite"
query = """
SELECT json_extract(payload,'$.role') role, json_extract(payload,'$.text') text
FROM conversation_messages WHERE task_id='TASK_ID'
ORDER BY seq
"""
sensitive = re.compile(
    r"-----BEGIN [^-]*PRIVATE KEY-----.*?-----END [^-]*PRIVATE KEY-----"
    r"|(?:password|passwd|secret|api[_-]?key|token|authorization)[\"']?\s*[:=][^\n]+"
    r"|bearer\s+\S+|(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)\S{10,}"
    r"|https?://[^/\s]+@\S+|[a-z0-9_+/=-]{40,}", re.I | re.S)

for filename, task in [
    ("conversation", "8348B573-11C4-42A4-8545-3296AEDD691A"),
    ("linux", "D0157EF4-ACA6-422F-9C6B-5FA0B6798AF8"),
]:
    rows = json.loads(subprocess.check_output(["sqlite3", "-readonly", "-json", db, query.replace("TASK_ID", task)]))
    count = 0
    for row in rows:
        row["text"], hits = sensitive.subn("[redacted]", row["text"])
        count += hits
        if sensitive.search(row["text"]) or "PRIVATE KEY-----" in row["text"]:
            raise ValueError("Inspect possible credential before exporting")
    os.umask(0o077)
    path = Path(f"fixtures/{filename}.json")
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(rows, ensure_ascii=False))
    print(len(rows), "messages,", count, "redactions,", path.stat().st_size, "bytes")
