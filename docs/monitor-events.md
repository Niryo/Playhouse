# Event-triggered monitors

Create a monitor with `playhouse monitor create --config PATH`. With an
`eventTrigger`, the monitor waits for events instead of scheduling interval polls.
Set `name` to a Playhouse event or `"*"` to subscribe to the entire stream.
Every entry in `fields` must match exactly. Omit `fields` to accept any
payload. Use the task ID as reported by `playhouse task get`.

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

During a triggered stop or action step, `PLAYHOUSE_MONITOR_EVENT_FILE` points
to a JSON file containing `name`, `payload`, and `pluginID` when the event
targets a plugin. Both scripts and prompt steps can read it while running.
Interval and manual runs have no event file. Subscriptions receive live events
while enabled and idle.

This example sends a follow-up to a Waiting Response task after its prerequisite
moves to Done. Replace both UUIDs and set `workingDirectory` to an existing
directory. With `once: true`, the first successful action completes the
monitor. Without it, each match uses the same stop condition and action as an
interval monitor. Events raised while a monitor is running do not start
another run.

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
