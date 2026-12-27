import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { attachScreenshot, card } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask } from './support/transcript'
import { transcriptMessage } from './support/transcript-live'
import {
  agentIsAlive, agentManifest, agentManifests, daemonLogPIDs, daemonPID, expectSettledTurnShowsOnce, historyTexts, killDaemon, processRunning,
  touch, waitForStatus
} from './support/transcript-resume'

/**
 * The bridge daemon's lifecycle and restarts around a running agent (PlayhouseUITests+Cases11/12):
 * the daemon a window starts on demand, keeps alive while it watches and lets go once it closes,
 * and the next daemon settling a turn whose agent finished, or died, while no daemon ran. Each
 * Electron test profile has its own bridge service and socket (profile.mjs), so a case may kill
 * or idle out its daemon without the private service the native cases create.
 */

/** The native PlayhouseUITests.restartMessage. */
const restartMessage = 'The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue.'

async function launchOnBoard(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** terminateAppAndWait: the window quits and the harness forgets it. */
async function quit(playhouse: Playhouse, app: ElectronApplication) {
  await app.close()
  playhouse.apps.splice(playhouse.apps.indexOf(app), 1)
}

/** sendFromComposer: types into the composer once it takes input, then sends. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/** clearReattachMarkers: removes every marker file a fixture left beside its executable. */
function clearMarkers(executable: string) {
  const folder = dirname(executable), name = basename(executable)
  for (const file of existsSync(folder) ? readdirSync(folder) : []) {
    if (file.startsWith(name + '.')) rmSync(join(folder, file), { force: true })
  }
}

const sameID = (a: unknown, b: string) => String(a ?? '').toUpperCase() === b.toUpperCase()

const runtime = (playhouse: Playhouse) => playhouse.cli('conversation', 'runtime')

const LIFECYCLE = 'test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle'

// case-contract: test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle | The bridge daemon starts on the first request, exactly once even when callers race to start it, serves later requests from the same process, and stays alive while any connection (such as a window's runtime or CPU usage watcher) is open. A watcher receives the daemon's runtime snapshots as a turn starts and stops, and the daemon exits by itself once the last connection closes and no request is running; the next request starts a fresh daemon on demand without any manual step.
test('test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle', async ({ playhouse }) => {
  test.setTimeout(240_000)
  // A short idle grace, as the native case gives its own daemon; the window and the CLI both start
  // the daemon with the profile's environment.
  playhouse.env.PLAYHOUSE_BRIDGE_IDLE_GRACE_SECONDS = '3'
  const executable = playhouse.codexFixture('hold-interrupt')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const ready = executable + '.interrupt-ready', received = executable + '.interrupt-received', release = executable + '.interrupt-release'
  for (const marker of [ready, received, release]) rmSync(marker, { force: true })
  expect(daemonLogPIDs(playhouse), 'No daemon has started for the fresh profile.').toEqual([])

  // The open window is a watcher: it starts the daemon and keeps it alive.
  let { app, page } = await launchOnBoard(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Daemon watcher', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id as string
  expect(taskID, 'The CLI creates the task through the window\'s daemon.').toBeTruthy()
  const firstPID = daemonPID(playhouse)!
  expect(firstPID, 'The daemon answers status.').toBeTruthy()
  expect(processRunning(firstPID), "The window's first request should have started a daemon.").toBe(true)
  // The window sends several requests at once on launch; racing to start the daemon, they start exactly one.
  expect(daemonLogPIDs(playhouse), 'Only one daemon should have been started.').toEqual([firstPID])
  expect(daemonPID(playhouse), 'Later requests should reuse the running daemon.').toBe(firstPID)
  await page.waitForTimeout(4_500)
  expect(processRunning(firstPID), 'An open window keeps the daemon alive past its idle grace.').toBe(true)
  expect(daemonPID(playhouse)).toBe(firstPID)
  expect(runtime(playhouse).activeThreadIDs, 'A daemon with no turns reports nothing active.').toEqual([])

  // The window sees the daemon's turn start and stop.
  await openTask(page, 'Daemon watcher')
  await sendFromComposer(page, 'Hold until stopped.')
  await expect.poll(() => existsSync(ready), { timeout: 15_000, message: 'The held turn should be thinking.' }).toBe(true)
  const threadID = playhouse.cli('task', 'get', taskID).codexThreadID as string
  expect(threadID, 'The running turn has a Codex thread.').toBeTruthy()
  const running = runtime(playhouse)
  expect(running.activeThreadIDs ?? []).toContain(threadID)
  expect(running.interruptibleThreadIDs ?? []).toContain(threadID)
  expect((running.activeTaskIDs ?? []).some((id: string) => sameID(id, taskID)), 'The runtime names the running task.').toBe(true)
  await expect(page.getByTestId('pause-response-button'), "The window should show Stop for the daemon's running turn.").toBeEnabled({ timeout: 15_000 })
  await attachScreenshot(page, LIFECYCLE, 'window-follows-the-daemons-running-turn')
  playhouse.cli('conversation', 'stop', taskID)
  await expect.poll(() => existsSync(received), { timeout: 10_000, message: 'The stop reaches the held turn.' }).toBe(true)
  writeFileSync(release, 'acknowledge interrupt\n')
  await expect(page.getByTestId('send-message-button'), 'The window should show the turn as paused once the daemon settles it.').toBeVisible({ timeout: 15_000 })
  await expect(page.getByTestId('pause-response-button'), 'Stop gives way once the daemon settles the turn.').toHaveCount(0)
  await expect.poll(() => {
    const stopped = runtime(playhouse)
    return !(stopped.activeThreadIDs ?? [threadID]).includes(threadID) && (stopped.interruptedThreadIDs ?? []).includes(threadID)
  }, { timeout: 10_000, message: 'The daemon reports the stopped turn as interrupted.' }).toBe(true)
  expect((runtime(playhouse).activeTaskIDs ?? []).some((id: string) => sameID(id, taskID)), 'The stopped task is no longer running.').toBe(false)
  await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 15_000, message: 'The stopped turn settles the task.' }).toBe('Waiting Response')
  await attachScreenshot(page, LIFECYCLE, 'window-shows-the-stopped-turn')

  // Closing the last connection lets the daemon go; the next request starts a new one.
  await quit(playhouse, app)
  await expect.poll(() => processRunning(firstPID), {
    timeout: 20_000, message: 'The daemon should exit by itself once its last connection closes and no request is running.'
  }).toBe(false)
  expect(daemonLogPIDs(playhouse), 'Nothing starts another daemon while no window or request needs one.').toEqual([firstPID])
  ;({ app, page } = await launchOnBoard(playhouse))
  const secondPID = daemonPID(playhouse)!
  expect(secondPID, 'The fresh daemon answers status.').toBeTruthy()
  expect(secondPID, 'The next request should start a fresh daemon on demand.').not.toBe(firstPID)
  expect(processRunning(secondPID)).toBe(true)
  expect(daemonPID(playhouse), 'Later requests reuse the fresh daemon.').toBe(secondPID)
  await expect(card(page, 'Daemon watcher'), 'The fresh daemon serves the saved board.').toBeVisible({ timeout: 10_000 })
  expect(daemonLogPIDs(playhouse).sort(), 'Exactly one more daemon started for the relaunched window.').toEqual([firstPID, secondPID].sort())
})

const FINISHED = 'test_agent_finished_while_daemon_was_down_shows_result'

// case-contract: test_agent_finished_while_daemon_was_down_shows_result | A Claude Code turn that writes its result while no daemon is running is finished by the next daemon from the run's log: the task leaves In Progress through the normal outcome path without a restart notice, and the result written during the downtime appears exactly once.
test('test_agent_finished_while_daemon_was_down_shows_result', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  clearMarkers(executable)
  const title = 'Claude finished while down'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id as string
  let { app, page } = await launchOnBoard(playhouse)
  await openTask(page, title)
  await sendFromComposer(page, 'Finish while Playhouse is down.')
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: 'The Claude turn should be running.' }).toBe(true)
  const run = agentManifest(playhouse, 'claude')
  expect(run, 'The Claude turn records its run.').toBeTruthy()
  const agent = run!.manifest.process
  expect(agent, 'The Claude run records its process.').toBeTruthy()
  await quit(playhouse, app)
  await killDaemon(playhouse)
  touch(executable + '.reattach-release-quiet')
  const log = join(dirname(run!.path), 'agent.out')
  await expect.poll(() => {
    try { return readFileSync(log, 'utf8').includes('"type": "result"') } catch { return false }
  }, { timeout: 15_000, message: 'The run writes its result while no daemon is running.' }).toBe(true)

  ;({ app, page } = await launchOnBoard(playhouse))
  await openTask(page, title)
  await expect(transcriptMessage(page, 'Finish while Playhouse is down.'), 'The prompt sent before the restart is kept.').toBeVisible({ timeout: 30_000 })
  await expect(transcriptMessage(page, 'After restart.'), 'The result written during the restart is shown.').toBeVisible({ timeout: 30_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response', 40_000)
  expect(String(playhouse.cli('task', 'get', taskID).statusMessage ?? ''), 'The finished turn shows no restart notice.').not.toContain('restarting')
  expect(historyTexts(playhouse, taskID).filter(text => text === 'After restart.')).toHaveLength(1)
  await expectSettledTurnShowsOnce(page, ['After restart.'])
  await expect(page.getByTestId('conversation-status'), 'The window shows the settled status.').toContainText('Waiting Response')
  await expect(page.getByTestId('pause-response-button'), 'The window shows no running turn.').toHaveCount(0)
  await expect.poll(() => agentManifest(playhouse, 'claude'), { timeout: 30_000, message: "The finished run's folder is removed." }).toBeUndefined()
  await attachScreenshot(page, FINISHED, 'claude-finished-while-down')
})

const DIED = 'test_agent_died_without_result_is_marked_interrupted'

// case-contract: test_agent_died_without_result_is_marked_interrupted | When a Codex app-server or a Claude Code run exits without finishing its turn while no daemon is connected, the next daemon settles the task as Waiting Response with 'The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue.', keeps the conversation up to the restart, and removes the dead agent's files.
test('test_agent_died_without_result_is_marked_interrupted', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executables = { codex: playhouse.codexFixture('reattach'), claude: playhouse.claudeFixture('claude-fixture-reattach') }
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executables.codex
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executables.claude
  for (const [provider, marker] of [['codex', '.reattach-die'], ['claude', '.reattach-exit']] as const) {
    const executable = executables[provider]
    clearMarkers(executable)
    const title = `${provider} agent died`
    const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
      '--root', playhouse.repository('primary'), '--provider', provider).id as string
    let { app, page } = await launchOnBoard(playhouse)
    await openTask(page, title)
    await sendFromComposer(page, 'Die while Playhouse is down.')
    await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: `The ${provider} turn should be running.` }).toBe(true)
    const run = agentManifest(playhouse, provider)
    expect(run, `The ${provider} turn records its agent.`).toBeTruthy()
    const agent = run!.manifest.process
    expect(agent, `The ${provider} agent records its process.`).toBeTruthy()
    await quit(playhouse, app)
    await killDaemon(playhouse)
    touch(executable + marker)
    await expect.poll(() => agentIsAlive(agent), { timeout: 15_000, message: `The ${provider} agent exits without a result.` }).toBe(false)

    ;({ app, page } = await launchOnBoard(playhouse))
    await waitForStatus(playhouse, taskID, 'Waiting Response')
    // The relaunched window may already have started a fresh Codex server (its usage read); the
    // dead agent's own manifest is what must be gone.
    expect(agentManifests(playhouse).some(entry => entry.kind === provider
      && entry.manifest.process?.pid === agent.pid && entry.manifest.process?.startTime === agent.startTime),
    "The dead agent's files are removed.").toBe(false)
    if (provider === 'claude') {
      // A Codex server's manifest is named by its launch key, which a fresh server can reuse; a
      // Claude run's folder is its own.
      await expect.poll(() => existsSync(dirname(run!.path)), { timeout: 10_000, message: "The dead Claude run's folder is removed." }).toBe(false)
    }
    // Opening the task comes after: Codex then starts a fresh server to read its saved thread.
    await openTask(page, title)
    expect(playhouse.cli('task', 'get', taskID).statusMessage).toBe(restartMessage)
    await expect(transcriptMessage(page, 'Die while Playhouse is down.'), 'The conversation up to the restart is kept.').toBeVisible({ timeout: 10_000 })
    if (provider === 'codex') {
      await expect(transcriptMessage(page, 'Before restart.'), 'Codex keeps the output its thread saved before the agent died.').toBeVisible({ timeout: 10_000 })
    }
    await expect(page.getByTestId('conversation-status'), 'The window shows the task waiting for a follow-up.').toContainText('Waiting Response')
    await expect(page.getByTestId('pause-response-button'), 'The window shows no running turn.').toHaveCount(0)
    await attachScreenshot(page, DIED, `${provider}-agent-died-interrupted`)
    await quit(playhouse, app)
  }
})
