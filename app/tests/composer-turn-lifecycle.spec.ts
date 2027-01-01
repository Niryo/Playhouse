import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { spawn, type ChildProcess } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, openSync, closeSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { deflateSync } from 'node:zlib'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { conversationTurnLock, isLockHeld } from './support/locks'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import {
  clickStop, conversationRows, isVisibleIn, openTask, ordinaryMessages, returnToBoard, revealWholeTranscript, wheel
} from './support/transcript'
import { conversationState, revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, noTurnIsRunning, renderedFrame, transcriptMessage, visibleText } from './support/transcript-live'
import { agentIsAlive, agentManifest, killDaemon, relaunch, waitForStatus } from './support/transcript-resume'
import { waitForFile } from './support/transcript-tools'
import { taskRecord } from './support/transcript-turns'

/**
 * Turn lifecycle around the composer (Electron 09): deleting a task while its turn is live, an
 * agent publishing an image during its turn, untracked agent processes stopped at startup, Stop on
 * a turn a fresh daemon reattached, compaction around model switches and cold resumes, and
 * earlier images deferred until the reader scrolls to them. Ports of PlayhouseUITestSupport01's
 * exerciseDeleteDuringLiveTurns and PlayhouseUITests+Cases12/16/17/26/32, with the same fixtures
 * by executable name and the same CLI/XPC checks.
 */

const composer = (page: Page) => page.getByTestId('message-composer')
const sendButton = (page: Page) => page.getByTestId('send-message-button')
const stopButton = (page: Page) => page.getByTestId('pause-response-button')

/** The composer's text (its `value`): the editor's whole document, which is its accessibility value. */
async function composerText(page: Page): Promise<string> {
  if (!(await composer(page).count())) return ''
  return await composer(page).first().getAttribute('data-accessibility-value') ?? ''
}

/** composer.click(); composer.typeText(text) */
async function typeInComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await composer(page).click()
  await page.keyboard.type(text)
}

/** Types and sends a message, once Send starts a new turn (Playwright is faster than a person). */
async function sendFromComposer(page: Page, text: string) {
  await typeInComposer(page, text)
  await expect(sendButton(page), 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await sendButton(page).click()
}

/** deleteTaskFromContextMenu */
async function deleteTaskFromContextMenu(page: Page, title: string) {
  const target = card(page, title)
  await expect(target).toBeVisible()
  await target.click({ button: 'right' })
  const action = page.getByTestId('delete-task-menu-item')
  await expect(action, 'The task context menu should offer Delete.').toBeVisible()
  await action.click()
}

/** XCTAssertFalse(waitUntil(condition)): the condition stays false for the whole period. */
async function staysFalse(condition: () => Promise<boolean> | boolean, milliseconds: number): Promise<boolean> {
  const end = Date.now() + milliseconds
  while (Date.now() < end) {
    if (await condition()) return false
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  return !(await condition())
}

/** clearReattachMarkers / clearLaunchMarkers: every `<executable>.<suffix>` file a fixture left behind. */
function clearMarkers(executable: string) {
  const folder = dirname(executable), name = basename(executable)
  for (const file of existsSync(folder) ? readdirSync(folder) : []) {
    if (file.startsWith(name + '.')) rmSync(join(folder, file), { force: true })
  }
}

const sameID = (a: unknown, b: string) => String(a ?? '').toUpperCase() === b.toUpperCase()

// MARK: PNG images

const crcTable = Array.from({ length: 256 }, (_, n) => {
  let c = n
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
  return c >>> 0
})
function crc32(data: Buffer): number {
  let c = 0xffffffff
  for (const byte of data) c = crcTable[(c ^ byte) & 0xff] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}
function chunk(type: string, data: Buffer): Buffer {
  const length = Buffer.alloc(4)
  length.writeUInt32BE(data.length)
  const body = Buffer.concat([Buffer.from(type, 'ascii'), data])
  const crc = Buffer.alloc(4)
  crc.writeUInt32BE(crc32(body))
  return Buffer.concat([length, body, crc])
}
/** A solid-color RGBA PNG, as the native cases' NSBitmapImageRep filled with one color. */
function solidPNG(size: number, [red, green, blue]: [number, number, number]): Buffer {
  const header = Buffer.alloc(13)
  header.writeUInt32BE(size, 0)
  header.writeUInt32BE(size, 4)
  header.set([8, 6, 0, 0, 0], 8)
  const row = Buffer.alloc(1 + size * 4)
  for (let x = 0; x < size; x++) row.set([Math.round(red * 255), Math.round(green * 255), Math.round(blue * 255), 255], 1 + x * 4)
  const raw = Buffer.concat(Array.from({ length: size }, () => row))
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', header), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))
  ])
}
/** Writes a PNG into the profile's data folder and returns its path. */
function writePNG(playhouse: Playhouse, name: string, size: number, color: [number, number, number]): string {
  const path = join(playhouse.dataDirectory, name)
  writeFileSync(path, solidPNG(size, color))
  return path
}

// MARK: Delete during live turns

/**
 * exerciseDeleteDuringLiveTurns: deletes a task while its turn waits on a question, then one while
 * its turn runs and ignores its interrupt. Each card leaves the board as soon as the delete is
 * confirmed, and the daemon stops the turn and deletes the task within seconds, without an error.
 */
async function exerciseDeleteDuringLiveTurns(playhouse: Playhouse, caseID: string, provider: 'claude' | 'codex') {
  test.setTimeout(300_000)
  const display = provider === 'codex' ? 'Codex' : 'Claude'
  const scenarios = [
    { name: 'question', fixture: provider === 'codex' ? 'codex-fixture-progress-question' : 'claude-fixture-ui', message: 'Ask a structured question.' },
    { name: 'running', fixture: provider === 'codex' ? 'codex-fixture-hold-interrupt' : 'claude-fixture-ui', message: 'Hold until stopped.' }
  ]
  let app: ElectronApplication | undefined
  let page: Page | undefined
  for (const [index, scenario] of scenarios.entries()) {
    const executable = provider === 'codex'
      ? playhouse.codexFixture(scenario.fixture.replace(/^codex-fixture-/, ''))
      : playhouse.claudeFixture(scenario.fixture)
    for (const suffix of ['.interrupt-ready', '.interrupt-received', '.interrupt-release', '.turn-active', '.turn-release']) rmSync(executable + suffix, { force: true })
    if (provider === 'codex') {
      // Earlier cases share this fixture; its saved turns would renumber this turn's items.
      rmSync(executable + '.history', { force: true })
      // The Codex question fixture asks its question once this marker exists.
      if (scenario.name === 'question') writeFileSync(executable + '.turn-release', 'ask at once\n')
      playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
    } else {
      playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
    }
    if (index === 0) {
      app = await playhouse.launch()
      page = await app.firstWindow()
      page.on('pageerror', error => console.error(error))
    } else if (provider === 'codex') {
      ;({ app, page } = await relaunch(playhouse, app!))
    }
    const window = page!
    try {
      const title = `${display} delete during ${scenario.name}`
      const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
        '--repo', playhouse.repository('primary'), '--provider', provider).id
      await openTask(window, title)
      await expect(composer(window)).toBeVisible({ timeout: 10_000 })
      await sendFromComposer(window, scenario.message)
      if (scenario.name === 'question') {
        await expect.poll(() => taskRecord(playhouse, taskID).status, {
          timeout: 20_000, message: `The ${display} turn should wait on its question before the delete.`
        }).toBe('Waiting Response')
      } else {
        await waitForFile(executable + '.interrupt-ready', 20_000, `The ${display} turn should be running before the delete.`)
      }
      const live = taskRecord(playhouse, taskID)
      const worktreePath: string = live.repositoryWorktrees?.[0]?.worktreePath
      expect(worktreePath).toBeTruthy()
      expect(existsSync(worktreePath), "The turn should run in the task's own worktree.").toBe(true)
      expect(isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), `The live ${display} turn holds the task's turn reservation.`).toBe(true)
      await attachScreenshot(window, caseID, `${display} turn live (${scenario.name}) before the delete`)
      await window.getByTestId('back-to-board-button').click()
      await expect(window.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })
      const taskCard = card(window, title)
      await expect(taskCard).toBeVisible({ timeout: 5_000 })
      if (scenario.name === 'running') {
        // A follow-up queued behind the running turn is dropped with the task.
        playhouse.cli('conversation', 'queue', taskID, '--message', 'Queued before the delete.')
      }
      await deleteTaskFromContextMenu(window, title)
      const confirm = window.getByTestId('confirm-delete-task-button')
      await expect(confirm).toBeVisible({ timeout: 5_000 })
      await confirm.click()
      await expect(taskCard, 'The card should leave the board as soon as the delete is confirmed.').toHaveCount(0, { timeout: 2_000 })
      if (scenario.name === 'running') {
        expect(taskRecord(playhouse, taskID).id, 'The card leaves before the daemon has stopped a turn that ignores its interrupt.').toBe(taskID)
      }
      await attachScreenshot(window, caseID, `${display} card leaves the board at once (${scenario.name})`)
      await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'task.delete.succeeded' && sameID(event.taskID, taskID)), {
        timeout: 15_000, message: `Deleting a task with a live ${display} turn should finish within seconds instead of waiting for the agent.`
      }).toBe(true)
      const missing = playhouse.cliFailure('task', 'get', taskID)
      expect(missing.status).toBe(3)
      expect(missing.code).toBe('not_found')
      await expect.poll(() => existsSync(worktreePath), { timeout: 5_000, message: "The delete removes the turn's worktree." }).toBe(false)
      expect(isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), "The stopped turn gives up the task's turn reservation.").toBe(false)
      const events = playhouse.diagnostics().filter(event => sameID(event.taskID, taskID)).map(event => String(event.event))
      expect(events).toContain('task.delete.stopping_turn')
      expect(events).toContain('task.delete.turn_stopped')
      if (scenario.name === 'running') {
        expect(events, 'A turn that ignores its interrupt is force-stopped.').toContain('task.delete.turn_force_killed')
      } else {
        expect(events, 'Declining the question ends the turn without force.').not.toContain('task.delete.turn_force_killed')
      }
      expect(events).not.toContain('task.delete.failed')
      if (scenario.name === 'running') {
        expect(conversationState(playhouse, taskID)?.queuedMessages, 'Deleting the task removes its queued follow-ups.').toBeUndefined()
        expect(playhouse.diagnostics().filter(event => event.event === 'conversation.send.accepted' && sameID(event.taskID, taskID)).length,
          'The queued follow-up never runs as a turn of its own.').toBe(1)
      }
      // A spurious error from the stopped turn's teardown would arrive shortly after the delete.
      expect(await staysFalse(async () => await window.getByTestId('dismiss-delete-error-button').count() > 0, 2_000),
        'A delete that stopped the turn should not show an error.').toBe(true)
      await expect(window.getByRole('alertdialog'), 'A delete that stopped the turn should not show any error.').toHaveCount(0)
      await expect(taskCard, "The deleted task's card stays off the board.").toHaveCount(0)
      await attachScreenshot(window, caseID, `${display} task deleted (${scenario.name}) with no error`)
    } finally {
      writeFileSync(executable + '.interrupt-release', 'release\n')
    }
  }
}

// case-contract: test_claude_delete_stops_live_turn_immediately | Deleting a task whose Claude turn waits on an AskUserQuestion, and one whose Claude turn is running and ignores its interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Claude to interrupt a running turn, and force-stops the Claude Code process when the turn hasn't ended within the interrupt timeout, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the Claude process is gone, the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
test('test_claude_delete_stops_live_turn_immediately', async ({ playhouse }) => {
  await exerciseDeleteDuringLiveTurns(playhouse, 'test_claude_delete_stops_live_turn_immediately', 'claude')
})

// case-contract: test_codex_delete_stops_live_turn_immediately | Deleting a task whose Codex turn waits on a blocking question, and one whose Codex turn is running and ignores its turn/interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Codex to interrupt a running turn, and, when the turn hasn't ended within the interrupt timeout, fails the turn in Playhouse without waiting for the shared app-server, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back, even after the app-server ends the stopped turn. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
test('test_codex_delete_stops_live_turn_immediately', async ({ playhouse }) => {
  await exerciseDeleteDuringLiveTurns(playhouse, 'test_codex_delete_stops_live_turn_immediately', 'codex')
})

// MARK: Agent images during an active turn

const CLAUDE_IMAGE = 'test_claude_agent_image_published_during_active_turn'

// case-contract: test_claude_agent_image_published_during_active_turn | While a Claude Code turn is active in the app process, the agent's CLI/XPC image publication joins that active Claude transcript turn; after the provider finishes, history places the image before the later assistant answer, and reopening the conversation renders the exact published image. Codex records the same active-turn attribution in the shared store, covered by test_codex_agent_image_published_during_active_turn.
test('test_claude_agent_image_published_during_active_turn', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-active-image')
  const ready = executable + '.image-turn-ready', release = executable + '.image-turn-release'
  rmSync(ready, { force: true })
  rmSync(release, { force: true })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude active image', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const send = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Please publish-image-during-active-turn.')
  try {
    await waitForFile(ready, 15_000, 'The Claude fixture should hold the turn before the task opens.')

    await openTask(page, 'Claude active image')
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await composer(page).click()
    const draftPrefix = 'Initial draft while following Claude'
    await page.keyboard.type(draftPrefix)
    await expect.poll(() => taskRecord(playhouse, taskID).savedPrompt, { timeout: 10_000 }).toBe(draftPrefix)
    // A US keyboard dead key (Option-E) enters marked text before the next key commits it; here
    // the editor gets the same IME composition through the DevTools protocol.
    const devtools = await page.context().newCDPSession(page)
    await devtools.send('Input.imeSetComposition', { text: '´', selectionStart: 1, selectionEnd: 1 })
    const image = writePNG(playhouse, 'active-agent-image.png', 1, [1, 1, 1])
    const published = playhouse.cli('conversation', 'present-image', taskID, '--image', image, '--caption', 'During Claude turn')
    const imageID: string = published.id
    expect(imageID).toBeTruthy()
    // The turn ending while the editor holds the uncommitted accent re-renders the composer (it
    // stops responding); the composition must survive that update.
    writeFileSync(release, "Release Claude's turn.\n")
    const finished = await send.finish()
    expect(finished.status).toBe(0)
    await expect(visibleText(page, 'Claude answer after the image.')).toBeAttached({ timeout: 20_000 })
    // The native case reads AppKit's composer.editor diagnostic (marked text, first responder,
    // focus binding, backing match) to prove the turn-end update reached the editor while the
    // accent was marked. CodeMirror has no such window state; its composition surviving the
    // update is proven by the composed character landing in both the editor and the draft.
    await devtools.send('Input.insertText', { text: 'é' })
    const expectedDraft = draftPrefix + 'é'
    await expect.poll(async () => await composerText(page) === expectedDraft && taskRecord(playhouse, taskID).savedPrompt === expectedDraft, {
      timeout: 10_000, message: 'The composed character should reach both the editor and persisted draft.'
    }).toBe(true)

    const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages ?? []
    const imageIndex = messages.findIndex(message => message.id === imageID)
    const answerIndex = messages.findIndex(message => message.text === 'Claude answer after the image.')
    expect(imageIndex).toBeGreaterThanOrEqual(0)
    expect(answerIndex).toBeGreaterThanOrEqual(0)
    expect(imageIndex, "The active-turn image should precede Claude's answer in the durable transcript.").toBeLessThan(answerIndex)
    await returnToBoard(page)
    await openTask(page, 'Claude active image')
    await expect(page.getByTestId(`chat-image-${imageID}-0`), 'Reopening the Claude conversation should render the exact published image.')
      .toBeAttached({ timeout: 10_000 })
    await expect.poll(() => composerText(page), { timeout: 10_000 }).toBe(expectedDraft)
    await attachScreenshot(page, CLAUDE_IMAGE, 'Composed accent restored after an active Claude turn')
    await attachElementScreenshot(composer(page), CLAUDE_IMAGE, 'Restored composed accent')
  } finally {
    writeFileSync(release, '')
  }
})

// case-contract: test_codex_agent_image_published_during_active_turn | While a Codex turn is active, CLI/XPC image publication avoids requesting provider history; the assistant image is tied to that turn, is recorded in Playhouse's store when published, so it follows the turn's prompt and precedes the answer that arrives later and the next turn in ordered history, as for Claude, and remains visible after reopening the conversation.
test('test_codex_agent_image_published_during_active_turn', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('image-serial-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const ready = executable + '.resolve-ready', release = executable + '.resolve-continue'
  const observeHistory = executable + '.observe-history-while-active', historyRead = executable + '.history-read-while-active'
  for (const marker of [ready, release, observeHistory, historyRead]) rmSync(marker, { force: true })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Codex active image', { roots: [playhouse.repository('primary')] })
  try {
    await openTask(page, 'Codex active image')
    await sendFromComposer(page, 'Please publish-image-during-active-turn.')
    await waitForFile(ready, 15_000, 'Codex should hold the active turn before its native response.')

    const image = writePNG(playhouse, 'active-codex-agent-image.png', 1, [1, 1, 1])
    writeFileSync(observeHistory, '')
    const published = playhouse.cli('conversation', 'present-image', taskID, '--image', image, '--caption', 'Generated while Codex was responding')
    const imageID: string = published.id
    const publishedTurnID: string = published.turnID
    expect(imageID).toBeTruthy()
    expect(publishedTurnID, 'The published image should carry the active Codex turn ID.').toBeTruthy()
    expect(existsSync(historyRead), 'Publishing during a Codex turn must not request its busy provider history.').toBe(false)
    rmSync(observeHistory)
    writeFileSync(release, "Release Codex's turn.\n")
    await expect(page.getByTestId(`chat-image-${imageID}-0`), 'The image returned during the active turn should render in the transcript.')
      .toBeAttached({ timeout: 20_000 })

    // The image arrives during the held turn. Wait for its answer before starting a new turn.
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 20_000 }).toBe(true)
    const followupText = 'Start a later turn after the generated image.'
    await sendFromComposer(page, followupText)
    const visibleImage = page.getByTestId(`chat-image-${imageID}-0`)
    const visibleFollowup = transcriptMessage(page, followupText)
    await expect(visibleFollowup, 'The later user turn should be visible in the transcript.').toBeAttached({ timeout: 10_000 })
    const [imageFrame, followupFrame] = await Promise.all([renderedFrame(visibleImage), renderedFrame(visibleFollowup)])
    expect(imageFrame && followupFrame && imageFrame.y < followupFrame.y, 'The rendered generated image should appear before the later user turn.').toBe(true)

    // The window shows the follow-up when it is sent, before the daemon records it.
    let messages: any[] = []
    await expect.poll(() => (messages = playhouse.cli('conversation', 'history', taskID).messages ?? [])
      .some((message: any) => message.role === 'user' && message.text === followupText), { timeout: 10_000, message: 'The later user turn is recorded.' }).toBe(true)
    const imageIndex = messages.findIndex(message => message.id === imageID)
    const answerIndex = messages.findIndex(message => message.text === 'Answers received: Blue / fixture-secret.')
    const followupIndex = messages.findIndex(message => message.role === 'user' && message.text === followupText)
    const promptIndex = messages.findIndex(message => message.role === 'user' && message.text === 'Please publish-image-during-active-turn.')
    for (const index of [imageIndex, answerIndex, followupIndex, promptIndex]) expect(index).toBeGreaterThanOrEqual(0)
    expect(imageIndex, 'The image should follow the prompt of the turn it was published in.').toBeGreaterThan(promptIndex)
    expect(imageIndex, 'Playhouse records the image when it is published, before the answer that arrives later.').toBeLessThan(answerIndex)
    expect(messages[answerIndex].turnID, "The published image should share the active Codex response's turn ID.").toBe(publishedTurnID)
    expect(messages[imageIndex].turnID, "History should preserve the published image's turn ID.").toBe(publishedTurnID)
    expect(imageIndex, 'The image should remain before the next Codex turn.').toBeLessThan(followupIndex)
    await returnToBoard(page)
    await openTask(page, 'Codex active image')
    await revealWholeTranscript(page)
    await page.getByTestId(`deferred-chat-image-${imageID}`).or(page.getByTestId(`chat-image-${imageID}-0`)).first().scrollIntoViewIfNeeded()
    await expect(page.getByTestId(`chat-image-${imageID}-0`), 'Reopening the Codex conversation should render the exact published image.')
      .toBeAttached({ timeout: 10_000 })
  } finally {
    writeFileSync(release, '')
  }
})

// MARK: Agent processes across daemons

// case-contract: test_untracked_agent_process_is_stopped_on_startup | On a daemon's first request for a data folder, a process whose standard streams point into the folder's Claude or Codex run directories but that no run or server manifest accounts for is stopped, while a process writing into a run or server whose spawn is still being recorded is left alone.
test('test_untracked_agent_process_is_stopped_on_startup', async ({ playhouse }) => {
  const runs = join(playhouse.dataDirectory, 'provider-runs')
  const codexRuns = join(playhouse.dataDirectory, 'codex-runs')
  for (const folder of ['stray', 'young']) mkdirSync(join(runs, folder), { recursive: true })
  mkdirSync(codexRuns, { recursive: true })
  // Each profile has its own bridge service (profile.mjs), so no private service is needed.
  const service = playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME
  expect(service).toBeTruthy()
  const sleepers: ChildProcess[] = []
  const sleeper = (output: string) => {
    const descriptor = openSync(output, 'w')
    const child = spawn('/bin/sleep', ['60'], { detached: true, stdio: ['ignore', descriptor, 'ignore'] })
    closeSync(descriptor)
    sleepers.push(child)
    return child
  }
  const isRunning = (child: ChildProcess) => child.exitCode === null && child.signalCode === null
  try {
    const stray = sleeper(join(runs, 'stray/agent.out'))
    const young = sleeper(join(runs, 'young/agent.out'))
    const codexStray = sleeper(join(codexRuns, 'stray.log'))
    const codexYoung = sleeper(join(codexRuns, 'young.log'))
    // Foundation's timeIntervalSinceReferenceDate: seconds since 2001-01-01.
    const createdAt = Date.now() / 1000 - 978_307_200
    // A spawn its daemon is still recording: a manifest with no identity yet.
    writeFileSync(join(runs, 'young/run.json'), JSON.stringify({
      version: 1, serviceName: service, sessionID: 'young', state: 'spawning', createdAt, mode: 'default',
      consumedOffset: 0, maxRequestID: 0, pendingRequestIDs: [], answeredRequestIDs: [], writeInProgress: false
    }))
    // The same for a Codex server: its log is named by the manifest's key hash.
    writeFileSync(join(codexRuns, 'young.json'), JSON.stringify({
      version: 1, serviceName: service, keyHash: 'young', keyParts: [], state: 'spawning', createdAt,
      socketPath: join(codexRuns, 'young.sock'), resolvedExecutablePath: '/usr/bin/true', flags: [], threads: {}
    }))
    // The window's first requests start the daemon, which sweeps the run folders.
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
    await expect.poll(() => isRunning(stray), { timeout: 20_000, message: 'A Claude run process no manifest accounts for is stopped.' }).toBe(false)
    await expect.poll(() => isRunning(codexStray), { timeout: 20_000, message: 'A Codex server process no manifest accounts for is stopped.' }).toBe(false)
    expect(isRunning(young), 'A Claude spawn still being recorded is left alone.').toBe(true)
    expect(isRunning(codexYoung), 'A Codex spawn still being recorded is left alone.').toBe(true)
  } finally {
    for (const child of sleepers) if (isRunning(child)) child.kill()
  }
})

const REATTACHED_STOP = 'test_stop_kills_reattached_agent'

// case-contract: test_stop_kills_reattached_agent | Stop works on a turn a fresh daemon reattached: for Codex it sends turn/interrupt over the reconnected socket and leaves the shared server running; for Claude it sends the interrupt with a request number past the old daemon's and then kills the run by its verified process identity and removes its folder. Either way the task settles in Waiting Response without a restart notice.
test('test_stop_kills_reattached_agent', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executables = { codex: playhouse.codexFixture('reattach'), claude: playhouse.claudeFixture('claude-fixture-reattach') }
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executables.codex
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executables.claude
  for (const provider of ['codex', 'claude'] as const) {
    const executable = executables[provider]
    clearMarkers(executable)
    const title = `${provider} reattached stop`
    const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
      '--root', playhouse.repository('primary'), '--provider', provider).id
    let app = await playhouse.launch()
    let page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await openTask(page, title)
    // Sent from the composer, as the native case does: when the daemon dies, the window's send
    // follows the reattached turn on the fresh daemon (bridge.ts runTurn), so the composer shows
    // no error and offers Stop for it.
    await sendFromComposer(page, 'Run until stopped.')
    await waitForFile(executable + '.reattach-ready', 20_000, `The ${provider} turn should be running.`)
    const run = agentManifest(playhouse, provider)
    expect(run, `The ${provider} turn records its agent.`).toBeTruthy()
    const agent = run!.manifest.process
    expect(agent).toBeTruthy()
    await killDaemon(playhouse)
    app = await playhouse.launch()
    page = await app.firstWindow()
    await openTask(page, title)
    const stop = stopButton(page)
    await expect(stop, `The window offers Stop for the reattached ${provider} turn.`).toBeEnabled({ timeout: 30_000 })
    expect(taskRecord(playhouse, taskID).status).toBe('In Progress')
    await attachScreenshot(page, REATTACHED_STOP, `${provider}-reattached-turn-stop-offered`)
    await clickStop(stop)
    await waitForFile(executable + '.reattach-interrupted', 15_000, 'Stop reaches the reattached agent.')
    await expect(sendButton(page)).toBeAttached({ timeout: 20_000 })
    await waitForStatus(playhouse, taskID, 'Waiting Response')
    // assertSendOutlastsStoppedReattachedTurn
    const threadID = String(taskRecord(playhouse, taskID)[provider === 'codex' ? 'codexThreadID' : 'claudeSessionID'] ?? '')
    await expect.poll(() => {
      const runtime = playhouse.cli('conversation', 'runtime')
      return !(runtime.activeThreadIDs ?? [threadID]).includes(threadID) && (runtime.interruptedThreadIDs ?? []).includes(threadID)
    }, { timeout: 15_000, message: 'The daemon settles the stopped reattached turn as interrupted.' }).toBe(true)
    for (const deadline = Date.now() + 2_000; Date.now() < deadline;) {
      await expect(sendButton(page), "Send stays once the stopped reattached turn's send ends.").toBeAttached()
      await expect(page.getByTestId('continue-response-button'), 'Play stays absent.').toHaveCount(0)
      await page.waitForTimeout(250)
    }
    expect(String(taskRecord(playhouse, taskID).statusMessage ?? ''), 'A stopped reattached turn shows no restart notice.').not.toContain('restarting')
    await attachScreenshot(page, REATTACHED_STOP, `${provider}-reattached-turn-stopped-continue`)
    await attachElementScreenshot(sendButton(page), REATTACHED_STOP, `${provider}-reattached-turn-send-button`)
    if (provider === 'codex') {
      expect(agentIsAlive(agent), 'Codex stops the turn and keeps its shared server.').toBe(true)
    } else {
      const requestID = readFileSync(executable + '.reattach-interrupted', 'utf8')
      expect(Number(requestID.trim().split('-').pop()) || 0).toBeGreaterThanOrEqual(1001)
      await expect.poll(() => agentIsAlive(agent), { timeout: 15_000, message: 'The stopped Claude run is killed by its verified pid.' }).toBe(false)
      await expect.poll(() => existsSync(dirname(run!.path)), { timeout: 10_000 }).toBe(false)
    }
    await app.close()
  }
})

// MARK: Compaction around model switches

const CLAUDE_COMPACTION = 'test_claude_cold_resume_and_model_switch_compaction'
const rowsSelector = '[data-testid^="context-compaction-row-"]'
const compactionRow = (page: Page, label: string) => page.locator(`${rowsSelector}[aria-label*=${JSON.stringify(label)}]`).first()

// case-contract: test_claude_cold_resume_and_model_switch_compaction | A Claude session with more than the minimum context is compacted before the next real prompt after its cache has been idle for over 60 minutes, and again before a model switch. The cold-resume and model-switch triggers are persisted with context sizes, each `/compact` fixture turn precedes the real prompt, the visible maintenance rows precede their corresponding prompts, and a model switch runs `/compact` with the old model before the requested model starts. When the cache is expired and automatic compaction is disabled, the first resumed response with near-zero cache reads and a large cache write records one cache miss, visible in Token Stats. If Claude reports a failed maintenance turn without a compaction result, the failed maintenance row is recorded, the event is marked unsuccessful, and the user's prompt still runs and appears in history. Failed attempts are labelled as failures in the conversation and Token Stats. Stopping during compaction prevents the submitted work from starting.
test('test_claude_cold_resume_and_model_switch_compaction', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-resume-compaction')
  const environment: NodeJS.ProcessEnv = {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable,
    CLAUDE_CONFIG_DIR: join(playhouse.dataDirectory, 'claude-config'),
    PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME: '1'
  }
  Object.assign(playhouse.env, environment)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const cli = (env: NodeJS.ProcessEnv, ...args: string[]) => playhouse.cliWith(env, ...args)
  const createClaudeTask = (title: string): string => playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const fixtureTurns = (): any[] => fixtureHistory(executable).turns ?? []
  const userMessageRow = (taskID: string, text: string): Locator => {
    const message = (playhouse.cli('conversation', 'history', taskID).messages ?? []).find((candidate: any) => candidate.role === 'user' && candidate.text === text)
    expect(message?.id, `The prompt ${text} is in history.`).toBeTruthy()
    return page.getByTestId(`user-message-${message.id}`)
  }
  async function expectRowBeforePrompt(row: Locator, prompt: Locator, kind: string) {
    expect(await scrollTranscriptUntilExists(page, prompt), `The ${kind} prompt should be visible beside its compaction row.`).toBe(true)
    expect(await isVisibleIn(page, row), `The ${kind} row must remain visible beside the prompt.`).toBe(true)
    expect(await isVisibleIn(page, prompt), `The ${kind} prompt must be visible beside its compaction row.`).toBe(true)
    for (const element of [row, prompt]) await element.click({ trial: true, timeout: 5_000 })
    const [rowFrame, promptFrame] = await Promise.all([renderedFrame(row), renderedFrame(prompt)])
    expect(rowFrame && promptFrame && rowFrame.y < promptFrame.y, `The visible ${kind} compaction row must precede its prompt.`).toBe(true)
  }

  const coldTask = createClaudeTask('Cold resume')
  await expect(card(page, 'Cold resume')).toBeVisible({ timeout: 10_000 })
  cli(environment, 'conversation', 'send', coldTask, '--message', 'Hello.')
  cli(environment, 'conversation', 'send', coldTask, '--message', 'fill context to 180000 tokens 61 minutes ago')
  cli(environment, 'conversation', 'send', coldTask, '--message', 'Resume after cache expiry.')
  const coldUsage: any[] = playhouse.cli('task', 'token-usage', coldTask).contextCompactions ?? []
  expect(coldUsage.at(-1)?.trigger).toBe('cold-resume')
  const coldHistory = fixtureTurns()
  const coldPromptIndex = coldHistory.findIndex(turn => turn.userText === 'Resume after cache expiry.')
  expect(coldPromptIndex).toBeGreaterThan(0)
  expect(coldHistory[coldPromptIndex - 1].userText).toBe('/compact')
  await openTask(page, 'Cold resume')
  const coldRow = compactionRow(page, 'Context compacted automatically')
  expect(await scrollTranscriptUntilExists(page, coldRow), 'The cold-resume compaction row should be present in the conversation.').toBe(true)
  expect(await isVisibleIn(page, coldRow), 'The compaction row must be visible before its screenshot.').toBe(true)
  await coldRow.click({ trial: true, timeout: 5_000 })
  await expectRowBeforePrompt(coldRow, userMessageRow(coldTask, 'Resume after cache expiry.'), 'cold-resume')
  await attachScreenshot(page, CLAUDE_COMPACTION, 'Cold-resume compaction appears in the conversation')
  await attachElementScreenshot(coldRow, CLAUDE_COMPACTION, 'Cold-resume compaction timeline row')
  await returnToBoard(page)

  const switchTask = createClaudeTask('Model switch')
  cli(environment, 'conversation', 'send', switchTask, '--message', 'Hello.', '--model', 'claude-haiku-4-5')
  cli(environment, 'conversation', 'send', switchTask, '--message', 'fill context to 180000 tokens', '--model', 'claude-haiku-4-5')
  cli(environment, 'conversation', 'send', switchTask, '--message', 'Switch models now.', '--model', 'claude-sonnet-4-6')
  const switchUsage: any[] = playhouse.cli('task', 'token-usage', switchTask).contextCompactions ?? []
  expect(switchUsage.at(-1)?.trigger).toBe('model-switch')
  const switchHistory = fixtureTurns()
  const promptIndex = switchHistory.findIndex(turn => turn.userText === 'Switch models now.')
  expect(promptIndex).toBeGreaterThan(0)
  const compact = switchHistory[promptIndex - 1]
  expect(compact.userText).toBe('/compact')
  const compactArgs: string[] = compact.arguments ?? []
  expect(compactArgs[compactArgs.indexOf('--model') + 1]).toBe('claude-haiku-4-5')
  const promptArgs: string[] = switchHistory[promptIndex].arguments ?? []
  expect(promptArgs[promptArgs.indexOf('--model') + 1]).toBe('claude-sonnet-4-6')
  await openTask(page, 'Model switch')
  const switchRow = compactionRow(page, 'Context compacted automatically')
  expect(await scrollTranscriptUntilExists(page, switchRow), 'The model-switch compaction row should be present in the conversation.').toBe(true)
  expect(await isVisibleIn(page, switchRow), 'The compaction row must be visible before its screenshot.').toBe(true)
  await switchRow.click({ trial: true, timeout: 5_000 })
  await expectRowBeforePrompt(switchRow, userMessageRow(switchTask, 'Switch models now.'), 'model-switch')
  await attachScreenshot(page, CLAUDE_COMPACTION, 'Model-switch compaction row in conversation')
  await attachElementScreenshot(switchRow, CLAUDE_COMPACTION, 'Model-switch compaction timeline row')
  await returnToBoard(page)

  playhouse.cli('settings', 'set-auto-compaction', '--enabled', 'false')
  const cacheEnvironment = { ...environment, PLAYHOUSE_E2E_CLAUDE_FIXTURE_CACHE_MISS: '1' }
  const cacheTask = createClaudeTask('Resume cache miss')
  cli(cacheEnvironment, 'conversation', 'send', cacheTask, '--message', 'Hello.')
  cli(cacheEnvironment, 'conversation', 'send', cacheTask, '--message', 'fill context to 180000 tokens 61 minutes ago')
  cli(cacheEnvironment, 'conversation', 'send', cacheTask, '--message', 'Resume with a cold cache.')
  const cacheMisses: any[] = playhouse.cli('task', 'token-usage', cacheTask).promptCacheMisses ?? []
  expect(cacheMisses).toHaveLength(1)
  expect(cacheMisses[0]?.cacheReadTokens).toBe(0)
  expect(cacheMisses[0]?.cacheWriteTokens).toBe(250000)
  await openTask(page, 'Resume cache miss')
  await returnToBoard(page)
  await page.getByTestId(`task-token-usage-counter-${cacheTask}`).click()
  const cacheMissStat = page.getByTestId('token-stats-resume-cache-miss-0')
  await expect(cacheMissStat, 'Token Stats should expose the cold-resume cache miss.').toBeVisible({ timeout: 10_000 })
  const cacheMissStatText = (await cacheMissStat.innerText()).toLowerCase()
  expect(cacheMissStatText).toContain('resume cache miss')
  expect(cacheMissStatText).toContain('cache read 0 tokens')
  expect(cacheMissStatText, 'The full rewritten-token count should remain accessible.').toContain('250,000')
  await attachScreenshot(page, CLAUDE_COMPACTION, 'Token Stats records a resume cache miss')
  await attachElementScreenshot(cacheMissStat, CLAUDE_COMPACTION, 'Token Stats shows a resumed cache miss')
  await page.getByTestId('close-token-stats-button').click()
  await expect(cacheMissStat).toHaveCount(0, { timeout: 5_000 })

  playhouse.cli('settings', 'set-auto-compaction', '--enabled', 'true')
  const failureMarker = executable + '.compact-fail-without-result'
  writeFileSync(failureMarker, '')
  const failureTask = createClaudeTask('Failed Claude compaction')
  cli(environment, 'conversation', 'send', failureTask, '--message', 'Hello.')
  cli(environment, 'conversation', 'send', failureTask, '--message', 'fill context to 180000 tokens 61 minutes ago')
  cli(environment, 'conversation', 'send', failureTask, '--message', 'Continue after failed compaction.')
  rmSync(failureMarker, { force: true })
  const failedEvents: any[] = playhouse.cli('task', 'token-usage', failureTask).contextCompactions ?? []
  expect(failedEvents.at(-1)?.trigger).toBe('cold-resume')
  expect(failedEvents.at(-1)?.succeeded).toBe(false)
  const failedHistory = playhouse.cli('conversation', 'history', failureTask)
  const failedRow = (failedHistory.activities ?? []).find((activity: any) => activity.isContextCompaction === true)
  expect(failedRow).toBeTruthy()
  expect(failedRow.status).toBe('failed')
  expect((failedHistory.messages ?? []).some((message: any) => message.text === 'Continue after failed compaction.')).toBe(true)
  await openTask(page, 'Failed Claude compaction')
  const failedCompactionRow = compactionRow(page, 'Automatic context compaction failed')
  expect(await scrollTranscriptUntilExists(page, failedCompactionRow), 'The failed compaction row should be present in the conversation.').toBe(true)
  expect(await isVisibleIn(page, failedCompactionRow), 'The compaction row must be visible before its screenshot.').toBe(true)
  await failedCompactionRow.click({ trial: true, timeout: 5_000 })
  await attachScreenshot(page, CLAUDE_COMPACTION, 'Failed Claude compaction row in conversation')
  await attachElementScreenshot(failedCompactionRow, CLAUDE_COMPACTION, 'Failed automatic compaction timeline row')
  await returnToBoard(page)
  await page.getByTestId(`task-token-usage-counter-${failureTask}`).click()
  const failedStat = page.getByTestId('token-stats-compaction-0')
  await expect(failedStat).toBeVisible({ timeout: 10_000 })
  await expect(failedStat).toContainText('Compaction failed')
  await attachElementScreenshot(failedStat, CLAUDE_COMPACTION, 'Token Stats identifies a failed compaction')
  await page.getByTestId('close-token-stats-button').click()
  await expect(failedStat).toHaveCount(0, { timeout: 5_000 })

  cli(environment, 'conversation', 'send', failureTask, '--message', 'fill context to 180000 tokens 61 minutes ago')
  const hold = executable + '.compact-hold', ready = executable + '.compact-ready'
  writeFileSync(hold, '')
  try {
    const stoppedSend = playhouse.startCLI(environment, 'conversation', 'send', failureTask, '--message', 'Must not run after Stop.')
    await waitForFile(ready, 15_000, 'The fixture should hold its compaction.')
    cli(environment, 'conversation', 'stop', failureTask)
    expect((await stoppedSend.finish()).status).toBe(1)
    expect(fixtureTurns().some(turn => turn.userText === 'Must not run after Stop.')).toBe(false)
    expect(playhouse.cli('task', 'get', failureTask).status).toBe('Waiting Response')
  } finally {
    rmSync(hold, { force: true })
  }
})

const CODEX_COMPACTION = 'test_codex_context_compaction_native_and_model_switch'

// case-contract: test_codex_context_compaction_native_and_model_switch | With a 150,000-token minimum, a Codex task reporting 900,000 context tokens runs its next same-model prompt without calling thread/compact/start or recording a compaction event, leaving the large context to Codex's native auto-compaction, and Playhouse passes no model_auto_compact_token_limit in its thread config. After a same-model turn records 220,000 context tokens, switching models compacts through the RPC first, records the old model and model-switch trigger, and waits for the matching successful terminal notification before turn/start. A failure after the initial acknowledgment is recorded as unsuccessful while the prompt still runs. If the app-server rejects compaction, Playhouse records a failed activity and event but continues the prompt. Codex uses reported context and model changes; its path does not depend on Claude's prompt-cache TTL or warm-idle scheduler.
test('test_codex_context_compaction_native_and_model_switch', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.codexFixture('ui-native-compaction')
  const environment: NodeJS.ProcessEnv = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable, PLAYHOUSE_E2E_CODEX_CONTEXT_TOKENS: '900000' }
  Object.assign(playhouse.env, environment)
  const contextTokensFile = executable + '.context-tokens'
  writeFileSync(contextTokensFile, '900000')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  playhouse.cli('settings', 'set-auto-compaction', '--minimum', '150000')
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Codex native compaction', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  const cli = (...args: string[]) => playhouse.cliWith(environment, ...args)
  const rpcMethods = (): string[] => (fixtureHistory(executable).rpcOrder ?? []).map((entry: any) => String(entry.method ?? ''))
  const compactions = (): any[] => playhouse.cli('task', 'token-usage', taskID).contextCompactions ?? []
  const promptRow = (text: string): Locator => {
    const prompt = (playhouse.cli('conversation', 'history', taskID).messages ?? []).find((message: any) => message.role === 'user' && message.text === text)
    expect(prompt?.id, `The prompt ${text} is in history.`).toBeTruthy()
    return page.getByTestId(`user-message-${prompt.id}`)
  }
  try {
    await expect(card(page, 'Codex native compaction')).toBeVisible({ timeout: 10_000 })
    cli('conversation', 'send', taskID, '--message', 'First Codex turn.', '--model', 'gpt-6-sol')
    cli('conversation', 'send', taskID, '--message', 'Continue with a large context.', '--model', 'gpt-6-sol')
    expect(compactions(), "A large Codex context with no model switch is left to Codex's native auto-compaction.").toHaveLength(0)
    const nativeOrder = fixtureHistory(executable)
    expect(rpcMethods(), 'Playhouse must not compact a same-model Codex turn on context size.').toEqual(['turn/start', 'turn/start'])
    expect(nativeOrder.threadStartConfig, 'The fixture must record the thread config Playhouse sent.').toBeDefined()
    expect(JSON.stringify(nativeOrder.threadStartConfig ?? {}),
      "The thread config must leave Codex's model_auto_compact_token_limit to the user's config or Codex's default.").not.toContain('auto_compact')
    const launchArguments: string[] = JSON.parse(readFileSync(join(dirname(executable), basename(executable) + '.launch-args'), 'utf8'))
    expect(launchArguments.some(argument => argument.includes('auto_compact')), JSON.stringify(launchArguments)).toBe(false)
    const nativeHistory = playhouse.cli('conversation', 'history', taskID)
    expect((nativeHistory.activities ?? []).some((activity: any) => activity.isContextCompaction === true)).toBe(false)
    await openTask(page, 'Codex native compaction')
    const nativePromptRow = promptRow('Continue with a large context.')
    expect(await scrollTranscriptUntilExists(page, nativePromptRow), 'The large-context Codex prompt should be visible in the conversation.').toBe(true)
    await expect(page.locator(rowsSelector), 'No Playhouse compaction row precedes a same-model Codex prompt.').toHaveCount(0)
    await attachScreenshot(page, CODEX_COMPACTION, 'Codex large-context prompt runs without a Playhouse compaction')
    await attachElementScreenshot(nativePromptRow, CODEX_COMPACTION, 'Codex large-context prompt row')
    await returnToBoard(page)

    writeFileSync(contextTokensFile, '220000')
    cli('conversation', 'send', taskID, '--message', 'Grow context before switching models.', '--model', 'gpt-6-sol')
    const switchOrderCount = rpcMethods().length
    cli('conversation', 'send', taskID, '--message', 'Switch to Luna.', '--model', 'gpt-6-luna')
    const switchEvents = compactions()
    expect(switchEvents.at(-1)?.trigger).toBe('model-switch')
    expect(switchEvents.at(-1)?.model).toBe('gpt-6-sol')
    expect(switchEvents.at(-1)?.preTokens).toBe(220000)
    const methods = rpcMethods()
    expect(methods.slice(switchOrderCount)).toEqual(['thread/compact/start', 'compaction/completed', 'turn/start'])
    await openTask(page, 'Codex native compaction')
    const switchRow = compactionRow(page, 'Model switch')
    expect(await scrollTranscriptUntilExists(page, switchRow), 'The model-switch compaction row should be present in the conversation.').toBe(true)
    expect(await isVisibleIn(page, switchRow), 'The compaction row must be visible before its screenshot.').toBe(true)
  await switchRow.click({ trial: true, timeout: 5_000 })
    const switchPromptRow = promptRow('Switch to Luna.')
    expect(await scrollTranscriptUntilExists(page, switchPromptRow), 'The Codex model-switch prompt should be visible beside its compaction row.').toBe(true)
    expect(await isVisibleIn(page, switchRow), 'The Codex model-switch row must remain visible beside the prompt.').toBe(true)
    expect(await isVisibleIn(page, switchPromptRow), 'The Codex model-switch prompt must be visible beside its compaction row.').toBe(true)
    const [rowFrame, promptFrame] = await Promise.all([renderedFrame(switchRow), renderedFrame(switchPromptRow)])
    expect(rowFrame && promptFrame && rowFrame.y < promptFrame.y, 'The visible Codex model-switch row must precede its prompt.').toBe(true)
    await attachScreenshot(page, CODEX_COMPACTION, 'Codex model-switch compaction row in conversation')
    await attachElementScreenshot(switchRow, CODEX_COMPACTION, 'Codex model-switch compaction row')
    await returnToBoard(page)

    const failureMarker = executable + '.compact-fail'
    writeFileSync(failureMarker, '')
    const failureOrderCount = methods.length
    cli('conversation', 'send', taskID, '--message', 'Continue after failed compaction.', '--model', 'gpt-6-sol')
    rmSync(failureMarker, { force: true })
    const failureEvents = compactions()
    expect(failureEvents.at(-1)?.succeeded).toBe(false)
    const failureHistory = playhouse.cli('conversation', 'history', taskID)
    const failureActivity = (failureHistory.activities ?? []).find((activity: any) =>
      activity.title === 'Automatic context compaction failed' && activity.status === 'failed')
    expect(failureActivity).toBeTruthy()
    expect(failureActivity.status).toBe('failed')
    expect((failureHistory.messages ?? []).some((message: any) => message.text === 'Continue after failed compaction.')).toBe(true)
    expect(rpcMethods().slice(failureOrderCount)).toEqual(['thread/compact/start', 'turn/start'])
    await openTask(page, 'Codex native compaction')
    const failureRow = compactionRow(page, 'Automatic context compaction failed')
    expect(await scrollTranscriptUntilExists(page, failureRow), 'The failed Codex compaction row should be present in the conversation.').toBe(true)
    expect(await isVisibleIn(page, failureRow), 'The compaction row must be visible before its screenshot.').toBe(true)
    await attachScreenshot(page, CODEX_COMPACTION, 'Codex failed compaction row in conversation')
    await attachElementScreenshot(failureRow, CODEX_COMPACTION, 'Codex compaction failure timeline row')
    const terminalFailure = executable + '.compact-terminal-fail'
    writeFileSync(terminalFailure, '')
    try {
      cli('conversation', 'send', taskID, '--message', 'Continue after asynchronous failure.', '--model', 'gpt-6-luna')
      const terminalEvents = compactions()
      expect(terminalEvents).toHaveLength(failureEvents.length + 1)
      expect(terminalEvents.at(-1)?.succeeded).toBe(false)
      const terminalHistory = playhouse.cli('conversation', 'history', taskID)
      expect((terminalHistory.messages ?? []).some((message: any) => message.text === 'Continue after asynchronous failure.')).toBe(true)
    } finally {
      rmSync(terminalFailure, { force: true })
    }
  } finally {
    rmSync(contextTokensFile, { force: true })
  }
})

// MARK: Deferred images

const DEFERRED = 'test_conversation_history_defers_earlier_images'

// case-contract: test_conversation_history_defers_earlier_images | A reader that asks history to defer images (--defer-images, as the app does) gets image data only for the newest turn the user started: earlier messages with images come back marked imagesDeferred with no image data, on the newest page, on an earlier --before page, where every image waits, and in the history a send returns, while plain history stays complete and never carries the mark, and the mark is never stored. conversation images returns the exact stored images of the named messages and nothing for a message without images; in a Codex conversation, whose user images Playhouse stores the same way, an earlier image is deferred the same way and read back from the store. Naming no message fails with invalid_argument and an unknown task fails with not_found. Reopening the conversation in the visible UI reads no image data until the reader scrolls up: each earlier image then loads when its message comes into view and is shown, and a turn sent afterwards from the composer keeps the loaded images without reading them again.
test('test_conversation_history_defers_earlier_images', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-deferred-images')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('image-serial-success')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const firstImage = writePNG(playhouse, 'first-turn.png', 48, [0.1, 0.6, 0.7])
  const secondImage = writePNG(playhouse, 'second-turn.png', 48, [0.9, 0.5, 0.1])
  const result = (...args: string[]) => playhouse.cli(...args)
  const messagesOf = (history: any): any[] => history?.messages ?? []
  const imageURLs = (message: any): string[] => message?.imageDataURLs ?? []
  const imageMessages = (history: any) => messagesOf(history).filter(message => imageURLs(message).length > 0 || message.imagesDeferred === true)
  /** Each message holding or deferring images, as "id:image count:deferred". */
  const imageStates = (history: any) => imageMessages(history).map(message => `${message.id ?? ''}:${imageURLs(message).length}:${message.imagesDeferred === true}`)
  const reads = (event: string, taskID: string) => playhouse.diagnostics().filter(entry => entry.event === event && entry.taskID === taskID.toUpperCase())

  const taskID: string = result('task', 'create', '--title', 'Claude deferred images', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  result('conversation', 'send', taskID, '--message', 'Say hello.', '--image', firstImage)
  const second = result('conversation', 'send', taskID, '--message', 'Long history turn 2.', '--image', secondImage, '--defer-images')
  const full = result('conversation', 'history', taskID)
  const fullImageMessages = imageMessages(full)
  expect(fullImageMessages.map(message => message.text)).toEqual(['Say hello.', 'Long history turn 2.'])
  const [firstMessage, secondMessage] = fullImageMessages
  const firstID: string = firstMessage.id, secondID: string = secondMessage.id
  expect(firstID).toBeTruthy()
  expect(secondID).toBeTruthy()
  expect(fullImageMessages.every(message => imageURLs(message).length === 1 && imageURLs(message)[0].startsWith('data:image/png;base64,'))).toBe(true)
  expect(imageURLs(firstMessage)).not.toEqual(imageURLs(secondMessage))
  expect(messagesOf(full).every(message => message.imagesDeferred === undefined), 'Plain history is complete and unmarked.').toBe(true)

  const expectFirstDeferred = (history: any, context: string) => {
    expect(imageStates(history), context).toEqual([`${firstID}:0:true`, `${secondID}:1:false`])
    expect(imageMessages(history).at(-1), `${context}: the newest turn keeps its image and is not marked.`).toEqual(secondMessage)
  }
  expectFirstDeferred(second, "The history a send returns defers the earlier turn's image")
  const deferred = result('conversation', 'history', taskID, '--defer-images')
  expectFirstDeferred(deferred, "Complete history defers the earlier turn's image")
  const withoutImages = (history: any) => messagesOf(history).map(message => {
    const { imagesDeferred: _, ...rest } = message
    return { ...rest, imageDataURLs: [] }
  })
  expect(withoutImages(deferred), 'Deferring changes nothing but the image data.').toEqual(withoutImages(full))
  const newestPage = result('conversation', 'history', taskID, '--limit', '80', '--defer-images')
  expectFirstDeferred(newestPage, "The newest page defers the earlier turn's image")
  expect(newestPage.earlierMessageCount).toBe(0)
  const newestRead = reads('conversation.history.read', taskID).at(-1)
  expect(['source', 'deferredImageMessageCount', 'hydratedImageMessageCount'].map(key => newestRead?.[key])).toEqual(['stored-page', '1', '1'])
  const earlier = result('conversation', 'history', taskID, '--limit', '80', '--before', secondID, '--defer-images')
  expect(imageStates(earlier), 'An earlier page defers every image it holds.').toEqual([`${firstID}:0:true`])
  const earlierRead = reads('conversation.history.read', taskID).at(-1)
  expect(['deferredImageMessageCount', 'hydratedImageMessageCount'].map(key => earlierRead?.[key])).toEqual(['1', '0'])
  const plainReadCount = reads('conversation.history.read', taskID).length
  result('conversation', 'history', taskID, '--limit', '80')
  const plainRead = reads('conversation.history.read', taskID)[plainReadCount]
  expect(['deferredImageMessageCount', 'hydratedImageMessageCount'].map(key => plainRead?.[key])).toEqual(['0', '2'])

  const imageless: string = messagesOf(full).find(message => message.role === 'assistant')?.id
  expect(imageless).toBeTruthy()
  const images = (...args: string[]): any[] => playhouse.cli('conversation', 'images', ...args)
  const read = images(taskID, '--message', secondID, '--message', imageless, '--message', firstID)
  expect(Object.fromEntries(read.map(message => [message.id ?? '', imageURLs(message)])),
    "The named messages' exact images are returned, and nothing for a message without images.")
    .toEqual({ [firstID]: imageURLs(firstMessage), [secondID]: imageURLs(secondMessage) })
  expect(Object.fromEntries(read.map(message => [message.id ?? '', message.turnID])))
    .toEqual({ [firstID]: firstMessage.turnID, [secondID]: secondMessage.turnID })
  const imagesRead = reads('conversation.images.read', taskID).at(-1)
  expect(['requestedMessageCount', 'returnedMessageCount'].map(key => imagesRead?.[key])).toEqual(['3', '2'])
  expect(images(taskID, '--message', imageless, '--message', 'no-such-message')).toHaveLength(0)
  const unnamed = playhouse.cliFailure('conversation', 'images', taskID)
  expect(unnamed.status).toBe(2)
  expect(unnamed.code).toBe('invalid_argument')
  const unknown = playhouse.cliFailure('conversation', 'images', randomUUID().toUpperCase(), '--message', firstID)
  expect(unknown.status).toBe(3)
  expect(unknown.code).toBe('not_found')

  const third = result('conversation', 'send', taskID, '--message', 'Say hello.', '--defer-images')
  expect(imageStates(third), 'Once a later turn starts, both earlier images are deferred.').toEqual([`${firstID}:0:true`, `${secondID}:0:true`])
  expect(reads('conversation.history.read', taskID).at(-1)?.deferredImageMessageCount).toBe('2')
  const payloads = conversationRows(playhouse, `SELECT payload FROM conversation_messages WHERE task_id = '${taskID.toUpperCase()}'`)
    .map(row => row[0]).filter((payload): payload is string => typeof payload === 'string')
  expect(payloads.length).toBeGreaterThan(0)
  expect(payloads.some(payload => payload.includes('imagesDeferred')), 'The mark describes one read and is never stored.').toBe(false)
  const resumed = result('conversation', 'history', taskID)
  expect(imageMessages(resumed), 'Plain history still carries every image after deferred reads.').toEqual([firstMessage, secondMessage])

  // A Codex user's images are stored by Playhouse too, so a deferred one is read back from the store.
  const codexTask: string = result('task', 'create', '--title', 'Codex deferred images', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  result('conversation', 'send', codexTask, '--image', firstImage)
  result('conversation', 'send', codexTask, '--message', 'Continue using the earlier image as context.')
  const codexImageMessages = imageMessages(result('conversation', 'history', codexTask))
  expect(codexImageMessages.map(message => message.role)).toEqual(['user'])
  const codexImageID: string = codexImageMessages[0]?.id
  expect(codexImageID).toBeTruthy()
  expect(imageStates(result('conversation', 'history', codexTask, '--defer-images')), "A Codex thread's earlier image is deferred too.")
    .toEqual([`${codexImageID}:0:true`])
  const codexImages = images(codexTask, '--message', codexImageID)
  expect(codexImages.map(message => message.id)).toEqual([codexImageID])
  expect(imageURLs(codexImages[0])).toEqual(imageURLs(codexImageMessages[0]))
  expect(reads('conversation.images.read', codexTask).at(-1)?.returnedMessageCount, "A Codex image is read from Playhouse's store.").toBe('1')
  const storedCodexImages = conversationRows(playhouse,
    `SELECT image_data_urls FROM conversation_messages WHERE task_id = '${codexTask.toUpperCase()}' AND id = '${codexImageID}'`)
  expect(storedCodexImages, 'A Codex user image is stored with its message.').toHaveLength(1)
  expect(storedCodexImages[0]?.[0]).not.toBeNull()

  // The app defers images itself: opening the conversation reads none of the earlier ones.
  const latestQuestionID: string = messagesOf(third).filter(message => message.role === 'user' && message.text === 'Say hello.').at(-1)?.id
  expect(latestQuestionID).toBeTruthy()
  const historyReadsBeforeOpen = reads('conversation.history.read', taskID).length
  const imageReadsBeforeOpen = reads('conversation.images.read', taskID).length
  const imageReadsSinceOpen = () => reads('conversation.images.read', taskID).slice(imageReadsBeforeOpen)
  await openTask(page, 'Claude deferred images')
  const latestQuestion = page.getByTestId(`user-message-${latestQuestionID}`)
  await expect.poll(() => isVisibleIn(page, latestQuestion), { timeout: 20_000, message: 'The latest question is visible on open.' }).toBe(true)
  await expect.poll(() => reads('conversation.history.read', taskID).slice(historyReadsBeforeOpen).some(entry =>
    entry.deferredImageMessageCount === '2' && entry.hydratedImageMessageCount === '0'), {
    timeout: 10_000, message: 'Opening reads the newest page with both earlier images deferred.'
  }).toBe(true)
  const firstChatImage = page.getByTestId(`chat-image-${firstID}-0`)
  const secondChatImage = page.getByTestId(`chat-image-${secondID}-0`)
  expect(await firstChatImage.count() + await secondChatImage.count(), 'No earlier image is shown before the reader scrolls up.').toBe(0)
  expect(imageReadsSinceOpen(), 'Opening the conversation reads no deferred image data.').toHaveLength(0)
  await attachScreenshot(page, DEFERRED, 'Deferred images: conversation opens on the latest turn without reading earlier images')

  /** scrollUp(until:): wheels the transcript up, giving each step up to a second to satisfy `condition`. */
  async function scrollUp(condition: () => Promise<boolean>) {
    for (let step = 0; step < 60; step++) {
      if (await condition()) return
      await wheel(page, -400)
      const deadline = Date.now() + 1_000
      while (Date.now() < deadline && !(await condition())) await page.waitForTimeout(50)
    }
  }
  const visible = (locator: Locator) => () => isVisibleIn(page, locator)
  expect(imageReadsSinceOpen(), 'No image data is read while the reader stays on the latest turn.').toHaveLength(0)
  await scrollUp(visible(secondChatImage))
  await expect.poll(visible(secondChatImage), { timeout: 10_000, message: "The second turn's image loads once its message scrolls into view." }).toBe(true)
  await expect(page.getByTestId(`deferred-chat-image-${secondID}`), 'The loaded image replaces its placeholder.').toHaveCount(0)
  await expect.poll(async () => (await secondChatImage.boundingBox())?.width).toBeGreaterThanOrEqual(219)
  expect(await revealInConversation(page, secondChatImage)).toBe(true)
  await attachScreenshot(page, DEFERRED, "Deferred images: the second turn's image loaded on scroll")
  await scrollUp(visible(firstChatImage))
  await expect.poll(visible(firstChatImage), { timeout: 10_000, message: "The first turn's image loads once its message scrolls into view." }).toBe(true)
  await attachScreenshot(page, DEFERRED, "Deferred images: the first turn's image loaded on scroll")
  const loaded = imageReadsSinceOpen()
  expect(loaded.map(entry => Number(entry.returnedMessageCount ?? 0)).reduce((sum, count) => sum + count, 0),
    'Each earlier image is read once, when its message comes into view.').toBe(2)

  // A turn sent from the composer brings back history with the images deferred again; the loaded ones stay.
  const historyReadsBeforeSend = reads('conversation.history.read', taskID).length
  await sendFromComposer(page, 'Say hello again.')
  const sentTurnAnswered = () => {
    try {
      const ordinary = ordinaryMessages(messagesOf(result('conversation', 'history', taskID)))
      return ordinary.at(-2)?.text === 'Say hello again.' && ordinary.at(-1)?.role === 'assistant'
    } catch { return false }
  }
  await expect.poll(async () => sentTurnAnswered() && await noTurnIsRunning(playhouse, page), {
    timeout: 60_000, message: 'The new turn and its status nudges should finish.'
  }).toBe(true)
  // The test's own polls read complete history without a limit; only the window reads the newest 80.
  await expect.poll(() => reads('conversation.history.read', taskID).slice(historyReadsBeforeSend).some(entry =>
    entry.messageLimit === '80' && entry.deferredImageMessageCount === '2' && entry.hydratedImageMessageCount === '0'), {
    timeout: 10_000, message: 'The history the window receives for the completed turn defers the earlier images again.'
  }).toBe(true)
  expect(reads('conversation.history.read', taskID).slice(historyReadsBeforeSend).some(entry =>
    entry.messageLimit === '80' && entry.hydratedImageMessageCount !== '0'), 'No history the window receives after the send carries earlier image data.').toBe(false)
  await scrollUp(visible(secondChatImage))
  await expect.poll(visible(secondChatImage), { timeout: 10_000, message: "The second turn's image stays loaded after a later turn." }).toBe(true)
  await scrollUp(visible(firstChatImage))
  await expect.poll(visible(firstChatImage), { timeout: 10_000, message: "The first turn's image stays loaded after a later turn." }).toBe(true)
  expect(imageReadsSinceOpen(), 'Images already loaded are not read again after a later turn.').toHaveLength(loaded.length)
  await expect.poll(async () => (await firstChatImage.boundingBox())?.width).toBeGreaterThanOrEqual(219)
  expect(await revealInConversation(page, firstChatImage)).toBe(true)
  await attachScreenshot(page, DEFERRED, 'Deferred images: loaded images kept after a later turn')
})
