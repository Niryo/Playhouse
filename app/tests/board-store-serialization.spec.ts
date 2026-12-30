import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot, card, expectTaskIn } from './support/board'
import { holdLock, type HeldLock } from './support/locks'
import { expect, test } from './support/playhouse'
import { transcriptMessage } from './support/transcript-live'
import { assistantRows } from './support/transcript-resume'

const CASE = 'test_task_store_serializes_cross_process_writes'

// case-contract: test_task_store_serializes_cross_process_writes | If another process holds the shared task-store write lock when a Codex turn completes after an explicit completed outcome, final status persistence waits and then saves Review status and full history across fresh CLI/XPC reads. Correlated persistence diagnostics include task ID, store path, lock wait, attempts, and retry count; task reads correlate started and completed events by read ID and store path, while failed reads include store file and sidecar state. Reopening the conversation in the UI shows the saved exchange without a store error.
test('test_task_store_serializes_cross_process_writes', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('store-write-success-wait')
  expect(existsSync(executable), 'The store-write Codex fixture is installed.').toBe(true)
  const ready = `${executable}.resolve-ready`, continuation = `${executable}.resolve-continue`
  rmSync(ready, { force: true })
  rmSync(continuation, { force: true })

  const title = 'Store write contention'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--repo', playhouse.repository('primary')).id as string
  expect(taskID, 'The task is created.').toBeTruthy()
  // As the native case sets codexFixtureExecutable before it relaunches the app.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const prompt = 'Persist this completed turn.'
  const turn = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }, 'conversation', 'send', taskID, '--message', prompt)
  let barrier: HeldLock | undefined
  try {
    await expect.poll(() => existsSync(ready), { timeout: 25_000, message: 'The app-server fixture should pause during the active Codex turn.' }).toBe(true)
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    barrier = await holdLock(join(playhouse.dataDirectory, 'store-write.lock'))
    writeFileSync(continuation, 'Release the completed fixture turn.\n')
    await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'codex.turn.ended'
      && event.threadID === '00000000-0000-0000-0000-000000000001' && event.turnStatus === 'completed'),
    { timeout: 15_000, message: "Codex should finish before the task's final status save." }).toBe(true)
    await new Promise(resolve => setTimeout(resolve, 200))
    expect(turn.running, 'Final task status persistence should wait for the shared store write lock.').toBe(true)
    expect(playhouse.cli('task', 'get', taskID).status).toBe('In Progress')
  } finally {
    await barrier?.release()
  }
  const response = (await turn.finish()).response
  expect(response.ok).toBe(true)
  const finalTask = playhouse.cli('task', 'get', taskID)
  expect(finalTask.status).toBe('Review')
  expect(finalTask.pendingSubmittedPrompt ?? null).toBeNull()
  const history = playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }, 'conversation', 'history', taskID)
  const messages = history.messages as any[]
  expect(messages.some(message => message.role === 'user' && message.text === prompt)).toBe(true)
  expect(messages.some(message => message.role === 'assistant' && message.text === 'Answers received: Blue / fixture-secret.')).toBe(true)

  const storePath = playhouse.stored(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))
  const events = playhouse.diagnostics()
  const waitedWrite = events.find(event => event.taskID === taskID && event.event === 'persistence.write.lock_acquired'
    && Number(event.lockWaitMilliseconds ?? '0') > 0)
  expect(waitedWrite, 'The final task write should log its wait for the shared store lock.').toBeTruthy()
  expect(playhouse.stored(waitedWrite!.storePath), "The waited write names this profile's store.").toBe(storePath)
  expect(waitedWrite!.writeID, 'The waited write has a write ID.').toBeTruthy()
  const matchingWrite = events.find(event => event.taskID === taskID && event.event === 'persistence.write.succeeded' && event.writeID === waitedWrite!.writeID)
  expect(matchingWrite).toBeTruthy()
  expect(matchingWrite!.attemptCount).toBe('1')
  expect(matchingWrite!.retryCount).toBe('0')

  const reads = events.filter(event => event.taskID === taskID && event.operation === 'BoardTaskManager.requireTask'
    && ['persistence.read.started', 'persistence.read.succeeded'].includes(event.event))
  const successfulRead = reads.find(event => event.event === 'persistence.read.succeeded')
  expect(successfulRead).toBeTruthy()
  expect(successfulRead!.readID, 'The successful read has a read ID.').toBeTruthy()
  const readStart = reads.find(event => event.event === 'persistence.read.started' && event.readID === successfulRead!.readID)
  expect(readStart).toBeTruthy()
  for (const read of [readStart!, successfulRead!]) {
    expect(playhouse.stored(read.storePath)).toBe(storePath)
    for (const key of Object.keys(read)) {
      expect(['storeDirectory', 'storeFile', 'storeWAL', 'storeSHM'].some(prefix => key.startsWith(prefix)),
        `Successful read events should omit filesystem snapshot field ${key}.`).toBe(false)
    }
  }
  expect(successfulRead!.durationMilliseconds).toBeDefined()

  // The app opened afterwards shows the persisted status and conversation.
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expectTaskIn(page, title, 'Review')
  await card(page, title).click()
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('task-view-title')).toHaveText(title)
  await expect(page.getByTestId('conversation-status'), 'The reopened conversation shows the persisted Review status.').toContainText('Review')
  await expect(transcriptMessage(page, prompt), 'The saved user message should render after reopening the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(assistantRows(page, 'Answers received: Blue / fixture-secret.').first(),
    'The saved assistant reply should render after reopening the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.locator(`[data-testid^="user-message-"][aria-label=${JSON.stringify(prompt)}]`), 'The saved user message renders once.').toHaveCount(1)
  await expect(page.getByTestId('codex-chat-error'), 'A recovered store write must not leave a conversation error banner.').toHaveCount(0)
  await expect(page.getByRole('alert'), 'A recovered store write must not leave a conversation failure.').toHaveCount(0)
  await expect(page.getByRole('alertdialog'), 'A recovered store write must not raise an error alert.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'conversation-status-persists-after-store-contention')
})
