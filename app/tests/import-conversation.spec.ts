import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test, expect, type Playhouse } from './support/playhouse'
import { attachScreenshot } from "./support/board"
import { openTask } from "./support/transcript"
import { appPID, systemUI, chooseMenuItem } from './support/screen'
import { cancelPanel, chooseInPanel } from './support/systemPanels'

// case-contract: test_import_conversation_codex | Import Conversation links a Codex rollout to one Waiting Response task and preserves its thread ID.
test('test_import_conversation_codex', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  await checkImport(playhouse, 'codex')
})

// case-contract: test_import_conversation_claude | Import Conversation replays the Claude prompt and answer and preserves the session ID on the Waiting Response task.
test('test_import_conversation_claude', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  await checkImport(playhouse, 'claude')
})

// case-contract: test_import_conversation_invalid | Canceling Import Conversation or choosing an invalid session leaves the board unchanged. Invalid files report an error.
test('test_import_conversation_invalid', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  await checkImport(playhouse, 'invalid')
})

async function checkImport(playhouse: Playhouse, kind: 'codex' | 'claude' | 'invalid') {
  const identifier = kind + '-example'
  const file = join(playhouse.dataDirectory, 'session.jsonl')
  const records = kind === 'codex' ? [{ type: 'session_meta', payload: { id: identifier, cwd: playhouse.dataDirectory } }]
    : kind === 'claude' ? [
        { type: 'user', sessionId: identifier, cwd: playhouse.dataDirectory, message: { role: 'user', content: 'Imported question' } },
        { type: 'assistant', message: { role: 'assistant', id: 'answer', content: [{ type: 'text', text: 'Imported answer' }] } }
      ] : [{}]
  writeFileSync(file, records.map(record => JSON.stringify(record)).join('\n'))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const pid = await appPID(app)
  const panel = { title: 'Import Conversation', confirm: 'Open' }
  const open = () => chooseMenuItem(app, ['Debug', 'Import Conversation…'])
  const tasks = () => playhouse.cli<{ tasks: { id: string }[] }>('task', 'list').tasks
  if (kind === 'invalid') {
    await cancelPanel(app, panel, open)
    expect(tasks()).toEqual([])
  }
  await chooseInPanel(app, panel, file, open)
  const message = kind === 'invalid' ? "Couldn't import the conversation" : 'Conversation imported'
  await expect.poll(() => systemUI<boolean>('confirm-alert', pid, message), { timeout: 15000 }).toBe(true)
  if (kind === 'invalid') {
    expect(tasks()).toEqual([])
    return
  }
  const imported = tasks()
  expect(imported).toHaveLength(1)
  const id = imported[0].id
  const task = playhouse.cli<Record<string, string>>('task', 'get', id)
  expect(task[kind === 'codex' ? 'codexThreadID' : 'claudeSessionID']).toBe(identifier)
  expect(task.status).toBe('Waiting Response')
  await expect(page.getByTestId(`task-title-${id}`)).toHaveText('Imported: ' + identifier)
  await attachScreenshot(page, 'test_import_conversation_' + kind, 'Imported task')
  if (kind === 'claude') {
    await openTask(page, 'Imported: ' + identifier)
    await expect(page.getByText('Imported question', { exact: true }).first()).toBeVisible()
    await expect(page.getByText('Imported answer', { exact: true }).first()).toBeVisible()
    await attachScreenshot(page, 'test_import_conversation_claude', 'Replayed Claude session')
  }
}
