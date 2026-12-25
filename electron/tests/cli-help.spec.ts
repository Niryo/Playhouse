import { join } from 'node:path'
import { captureDirectory, expect, test, type Playhouse } from './support/playhouse'

/** The help's command lines, as the native case reads them. */
const commands = (text: string) => text.split('\n').filter(line => line.startsWith('  playhouse ')).map(line => line.trim())

/** A command the parser refuses as invalid_argument, with a message that points at help. */
function refused(playhouse: Playhouse, ...args: string[]) {
  const failure = playhouse.cliFailure(...args)
  expect(failure.status, `${args.join(' ')} exits 2`).toBe(2)
  expect(failure.code).toBe('invalid_argument')
  expect(failure.message, `${args.join(' ')} points at help`).toContain('help')
  return failure.message ?? ''
}

// case-contract: test_cli_help_lists_commands_by_group_and_audience | The CLI's help is printed from its single command catalog, which the parser also requires: help, help <group> and <group> --help print that group's declared commands with their usage and a one-line description, and --for <audience> narrows them to one agent. The standalone chat's help lists the board commands, task create and every schedule command but no internal command (schedule tick) and no task-only command (task outcome, task progress publish, task pr autopilot, task move to Done --discard-changes); the task agent's help lists those task commands and still no internal one; the side chat's help lists only the read-only board commands its hook lets it run, the same list it is refused with, and never the option that starts a task; the plugin editor's help lists plugin render and no task or schedule command. The full help lists everything, internal commands marked. An unknown group or audience and an undeclared command or operation are refused as invalid_argument, pointing at help. Following the chat's help, a new task is created and scheduled once for tomorrow at 09:00 with schedule set, and it is in schedule list and in the Scheduled Tasks popover with that run time. The help reads only the CLI's own catalog and the schedule goes through the shared board manager, so provider selection cannot change either; no provider runs.
test('test_cli_help_lists_commands_by_group_and_audience', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })

  const full = playhouse.cliText('help')
  expect(full).toContain(`\`playhouse\` stands for this CLI: ${join(playhouse.bin, 'playhouse-cli')}`)
  expect(playhouse.cliText(), 'Running the CLI with no arguments prints the full help.').toBe(full)
  expect(full).toContain('  playhouse schedule tick [--now <ISO8601>]')
  expect(full, 'The full help marks internal commands.').toContain('each minute. (internal)')
  expect(full).toContain('  playhouse task outcome <task-id> <completed|waiting-response|blocked> [--reason <text>]')

  // One group, asked either way, lists only its own commands, each with a description.
  const schedule = playhouse.cliText('help', 'schedule')
  expect(playhouse.cliText('schedule', '--help')).toBe(schedule)
  expect(commands(schedule).length).toBeGreaterThan(0)
  expect(commands(schedule).every(line => line.startsWith('playhouse schedule ')), schedule).toBe(true)
  expect(commands(schedule)).toContain('playhouse schedule set <task-id> --prompt <text> --once <ISO8601> [--title <title>] [--image <path>...] [--mode default|plan] [--model <id>]')
  expect(schedule).toContain('      Schedule a task to start once with this prompt')
  expect(commands(playhouse.cliText('task', '--help')))
    .toContain('playhouse task create --title <title> --prompt <text> [--root <path>...] [--provider <codex|claude|opencode>]')
  expect(playhouse.cliText('task', 'pr', '--help')).toBe(playhouse.cliText('help', 'task', 'pr'))
  expect(commands(playhouse.cliText('help', 'task', 'pr')).every(line => line.startsWith('playhouse task pr '))).toBe(true)

  const chat = playhouse.cliText('help', '--for', 'chat')
  for (const line of ['playhouse task create --title <title> --prompt <text> [--root <path>...] [--provider <codex|claude|opencode>]',
    'playhouse schedule list', 'playhouse schedule clear|pause|resume|run-now <task-id>',
    'playhouse workspace repos list', 'playhouse plugin mode [--on|--off]'])
    expect(commands(chat), `The chat's help lists ${line}.`).toContain(line)
  expect(commands(chat).some(line => line.startsWith('playhouse schedule set <task-id> --prompt <text> --once '))).toBe(true)
  for (const hidden of ['schedule tick', 'task outcome', 'task progress publish', 'task pr autopilot', '--discard-changes', '(internal)', 'chat page new'])
    expect(chat, `The chat's help does not list ${hidden}.`).not.toContain(hidden)
  expect(playhouse.cliText('schedule', '--help', '--for', 'chat')).toBe(playhouse.cliText('help', 'schedule', '--for', 'chat'))
  expect(playhouse.cliText('help', 'schedule', '--for', 'chat')).not.toContain('schedule tick')

  const task = playhouse.cliText('help', '--for', 'task')
  for (const line of ['playhouse task outcome <task-id> <completed|waiting-response|blocked> [--reason <text>]',
    'playhouse task move <task-id> Done --discard-changes', 'playhouse task repository add <task-id> --repo <path>',
    'playhouse task repository add-worktree <task-id> --repo <path> [--branch <name>] [--branch-from <ref>]',
    'playhouse task pr link <task-id> (--worktree <path>|--repo <path>) --url <pr-url>'])
    expect(commands(task), `The task agent's help lists ${line}.`).toContain(line)
  expect(commands(task).some(line => line.startsWith('playhouse task progress publish '))).toBe(true)
  expect(commands(task).some(line => line.startsWith('playhouse task pr autopilot '))).toBe(true)
  expect(task).not.toContain('schedule tick')
  expect(task).not.toContain('(internal)')

  const side = new Set(commands(playhouse.cliText('help', '--for', 'side-chat'))
    .map(line => line.split(' <')[0].split(' --')[0].split(' [')[0]))
  expect([...side].sort()).toEqual([
    'playhouse conversation outline', 'playhouse conversation read',
    'playhouse help', 'playhouse task create', 'playhouse task get|show', 'playhouse task list', 'playhouse task prompt',
    'playhouse task rename', 'playhouse version', 'playhouse workspace repos list'
  ])
  expect(playhouse.cliText('help', '--for', 'side-chat'), 'A read-only side chat can\'t start a task.').not.toContain('--submitted')
  const editor = commands(playhouse.cliText('help', '--for', 'plugin-editor'))
  expect(editor.some(line => line.startsWith('playhouse plugin render ')), editor.join('\n')).toBe(true)
  expect(editor.some(line => line.startsWith('playhouse task ') || line.startsWith('playhouse schedule ')), editor.join('\n')).toBe(false)

  expect(refused(playhouse, 'help', 'nosuch')).toContain('Groups: help, status')
  expect(refused(playhouse, 'help', '--for', 'nobody')).toContain('chat, side-chat, task, plugin-editor')
  expect(refused(playhouse, 'task', 'bogus')).toContain('playhouse help task')
  expect(refused(playhouse, 'frobnicate')).toContain('playhouse help')

  // An agent that follows the chat's help can schedule a task for tomorrow at 09:00 (the profile's
  // CLI and daemon run in UTC).
  const once = commands(chat).find(line => line.startsWith('playhouse schedule set <task-id> --prompt <text> --once '))
  expect(once).toContain('--once <ISO8601>')
  const created = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Write the release notes', '--prompt',
    'Write the release notes for the next version.')
  const tomorrow = new Date()
  tomorrow.setUTCDate(tomorrow.getUTCDate() + 1)
  tomorrow.setUTCHours(9, 0, 0, 0)
  playhouse.cli('schedule', 'set', created.id, '--prompt', 'Write the release notes.', '--once', tomorrow.toISOString().replace('.000Z', 'Z'))
  const listed = playhouse.cli<{ tasks: { id: string; schedule?: { scheduledAt?: string } }[] }>('schedule', 'list').tasks
  expect(listed.map(entry => entry.id)).toEqual([created.id])
  expect(Date.parse(listed[0].schedule?.scheduledAt ?? '')).toBe(tomorrow.getTime())

  // The Scheduled Tasks popover lists it with its run time.
  const entry = page.getByTestId('plugin-entry-scheduled-tasks')
  await expect(entry).toBeVisible()
  await entry.click()
  const surface = page.getByTestId('plugin-surface-scheduled-tasks')
  await expect(page.getByTestId(`scheduled-task-row-${created.id}`), 'The scheduled task should be in the Scheduled Tasks popover.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId(`scheduled-task-title-${created.id}`)).toHaveText('Write the release notes')
  await expect(page.getByTestId(`scheduled-task-summary-${created.id}`)).toHaveText('Tomorrow 09:00')
  const directory = captureDirectory('test_cli_help_lists_commands_by_group_and_audience')
  await page.screenshot({ path: join(directory, 'a-task-scheduled-through-the-chats-help-is-in-scheduled-tasks.png') })
  await surface.screenshot({ path: join(directory, 'scheduled-tasks-popover-with-the-task-scheduled-for-tomorrow-at-0900.png') })
})
