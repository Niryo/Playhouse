# Event-triggered monitors

Create a monitor with `playhouse monitor create --config PATH`. With an
`eventTrigger`, the monitor waits for events instead of scheduling interval polls.
The event name and every field in `fields` must match exactly. Omitted fields
are ignored. Use the task ID as reported by `playhouse task get`.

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

Plugins can subscribe to both names via their existing event APIs. A mounted
task card gets status changes as its task props update and receives confirmed
merge events for its own task.
