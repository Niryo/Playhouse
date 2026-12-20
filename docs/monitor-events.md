# Event-triggered monitors

Create a monitor with `playhouse monitor create --config PATH`. With an
`eventTrigger`, the monitor waits for events instead of scheduling interval polls.
Set `names` to one or more distinct Playhouse event names, for example
`"eventTrigger": {"names": ["task.created", "task.updated"], "once": false}`.
Use `["*"]` to subscribe to all app events. Each selected event can trigger the
action, which can inspect the payload to decide what to do.

The legacy configuration uses `name` for a single event or `"*"` and accepts
optional `fields` that must all match exactly. The editor preserves a legacy
filter until you change the event selection or choose **Use unfiltered events**.

| Event | Fields |
| --- | --- |
| `task.created` | `taskID`, `title` |
| `task.updated` | `taskID`, `title`, `fields` (changed task settings and board fields) |
| `task.deleted` | `taskID`, `title` |
| `task.statusChanged` | `taskID`, `from`, `to` |
| `task.pullRequestMerged` | `taskID`, `repository`, `number`, `url`, `targetBranch` |
| `app.launched`, `app.focus` | No fields |
| `plugin.stateChanged` | `pluginID`, `key`, `value` |
| `agent.finished` | `pluginID`, `runID`, `status`, `result`, `error`, `context` |

Task creation, editing and deletion events are emitted after the task store
commits. Task edits cover changes such as renaming, labels, dependencies, and
schedule settings. Status transitions have a dedicated event. `agent.finished` describes an agent launched by a plugin. App launch
and focus events come from the window.

During a triggered action, `PLAYHOUSE_MONITOR_EVENT_FILE` points
to a JSON file containing `name`, `payload`, and `pluginID` when the event
targets a plugin. Both scripts and prompt steps can read it while running.
Interval and manual runs have no event file. Subscriptions receive live events
while enabled and idle.

This example sends a follow-up to a Waiting Response task after its prerequisite
moves to Done. Replace both UUIDs and set `workingDirectory` to an existing
directory. With `once: true`, the first successful action completes the
monitor. Without it, the action runs for every match while the monitor is idle. Events raised while a monitor is running do not start
another run.

For a prompt action, set the top-level `provider` to `claude`, `codex`, or
`opencode`. The monitor editor and CLI JSON both support optional `model`
and `effort` fields. Use a provider model ID for `model` (`provider/model`
for OpenCode) and `low`, `medium`, `high`, or `xhigh` for `effort`.
For example, a prompt configuration can include
`"provider": "claude", "model": "sonnet", "effort": "high"`.
Omit either field to use the provider default. OpenCode can use the closest
supported effort at or below the requested level.

```json
{
  "name": "Resume after prerequisite",
  "workingDirectory": "/tmp",
  "eventTrigger": {
    "name": "task.statusChanged",
    "fields": {
      "taskID": "11111111-1111-4111-8111-111111111111",
      "to": "Done"
    },
    "once": true
  },
  "action": {
    "kind": "script",
    "text": "\"$PLAYHOUSE_CLI\" conversation send 22222222-2222-4222-8222-222222222222 --message 'The prerequisite is complete. Please continue.'"
  }
}
```

For a confirmed pull request merge, use `task.pullRequestMerged`, for example
with `"fields": {"taskID": "...", "targetBranch": "main"}`. The payload also
contains `repository`, `number`, and `url` when Playhouse has it.
A closed, unmerged PR and a move to Done that bypasses merge verification
do not produce this event.

Plugin services can subscribe to these events through their existing event API. A mounted
task card gets status changes as its task props update and receives confirmed
merge events for its own task.

## Action lifecycle

Interval monitors accept `intervalSeconds` of 1 or more. Each interval starts
after the previous run settles. A short interval that comes due while the
daemon is unavailable runs once when scheduling resumes.

Bash and prompt actions can request a lifecycle change through the bundled CLI:

```sh
"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" stop
```

The CLI identifies the current action through its run environment. The last
accepted request takes effect after a successful action.

| Value | Result |
| --- | --- |
| `stop` | Mark the monitor complete. Keep its history unless **Delete when done** is enabled. |
| `disable` | Pause future runs and keep the monitor and its history. |
| `delete` | Remove the monitor and its history. |

A saved legacy `stopCondition` continues to run until its configuration is
replaced without that field using `playhouse monitor edit`.
