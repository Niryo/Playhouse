# Monitor new GitHub issues

Create a monitor from the **Monitors** sidebar or with `playhouse monitor create --config PATH`. Set the interval to 300 seconds, select Bash for both steps, and use an existing working directory. The example uses `gh` and `jq` on the monitor's PATH. Authenticate `gh` for the repository before enabling the monitor.

Use `exit 1` as the stop script to keep polling until you disable the monitor or it expires. Use this as the action, replacing `OWNER/REPO` with the repository to watch.

```bash
set -euo pipefail

repository=OWNER/REPO
state="$HOME/.local/state/playhouse/issue-monitor-$PLAYHOUSE_MONITOR_ID"
mkdir -p "$state"
issues="$(gh api --paginate "repos/$repository/issues?state=open&per_page=100" |
  jq -c '.[] | select(has("pull_request") | not)')"
while IFS= read -r issue; do
  [[ -n "$issue" ]] || continue
  number="$(jq -r '.number' <<<"$issue")"
  [[ ! -f "$state/$number" ]] || continue
  title="$(jq -r '.title' <<<"$issue")"
  url="$(jq -r '.html_url' <<<"$issue")"
  task_title="GitHub $repository #$number"
  # Recover a successful task creation if the previous poll stopped before writing its marker.
  tasks="$("$PLAYHOUSE_CLI" task list)"
  if ! jq -e --arg title "$task_title" '.result.tasks | any(.title == $title)' <<<"$tasks" >/dev/null; then
    "$PLAYHOUSE_CLI" task create --title "$task_title" --prompt "Review $title at $url."
    "$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Created a task for #$number · $title"
  fi
  touch "$state/$number"
done <<<"$issues"
```

The first poll imports open issues. Later polls skip issue numbers the monitor has recorded. The monitor creates tasks in Backlog, so you can review them before they start. Its state directory is separate from Playhouse notification history and can be removed after you remove the monitor.

## JSON configuration

Create and edit accept the same object. Use `--config -` to read it from standard input.

```json
{
  "name": "GitHub issues",
  "intervalSeconds": 300,
  "workingDirectory": "/absolute/path/to/an/existing/directory",
  "stopCondition": { "kind": "script", "text": "exit 1" },
  "action": { "kind": "script", "text": "printf 'Replace with the poll script'" },
  "timeoutSeconds": 600,
  "ttlSeconds": null,
  "deleteWhenDone": false
}
```

For prompt steps, use `"kind": "prompt"` and select `"provider": "claude"`, `"codex"`, or `"opencode"`. A stop prompt returns a JSON boolean in the `stop` field. A stop script returns 0 to finish or 1 to run the action. An unsuccessful stop check skips the action until the next poll.
