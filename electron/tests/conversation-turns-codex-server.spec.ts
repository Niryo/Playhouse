import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { transcriptMessage } from './support/transcript-live'
import { activityDetails, expandActivityDetails, reveal, touch } from './support/transcript-tools'
import {
  agentIsAlive, agentManifest, agentManifests, answerCount, cliResponse, createTask, historyMessages, historyTexts, jsonLines, killDaemon,
  liveCodexPIDs, pidIsRunning, recordedAppServers, recordedSocketServers, serviceName, taskRecord, taskStatus, windowShowsResponding
} from './support/transcript-turns'

/**
 * The one Codex app-server per Codex home that the window's and the CLI's requests share: Goal
 * calls, sends, history, usage and model reads all on one recorded server; a server left under
 * an earlier key retired by the next daemon; and a server that never listens replaced once.
 *
 * The window's requests reach the same daemon the CLI does, so what the native cases read from
 * the fixture's server log, the agent manifests and the daemon's runtime is read the same way
 * here. The native window sends from the composer, sets, pauses and clears the Goal with its Goal
 * controls and stops a turn with Stop: Electron 09 ports those, so the CLI makes the same calls
 * (each marked below) while the open window shows what they do to the transcript.
 */

/** A Codex fixture whose sidecars go in a state folder inside the data folder (codexFixtureStateDirectory). */
function codexFixtureWithState(playhouse: Playhouse, behavior: string, stateName: string) {
  const executable = playhouse.codexFixture(behavior)
  const stateDirectory = join(playhouse.dataDirectory, stateName)
  mkdirSync(stateDirectory, { recursive: true })
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_FIXTURE_STATE_DIRECTORY = stateDirectory
  return { executable, stateDirectory, fixtureName: `codex-fixture-${behavior}` }
}

const SHARED = 'test_codex_window_and_cli_share_one_app_server'

// case-contract: test_codex_window_and_cli_share_one_app_server | A window and the CLI use one Codex app-server per Codex home. Every Codex request against one data folder (sends on two tasks, Goal set/get/pause/clear, history, usage and model-catalog refreshes, including the catalog refresh the app runs at launch, from the CLI and, in the UI, from an open window as well) runs on the same recorded server process, which listens on the shared unix socket with features.goals=true and the caller's CODEX_HOME and is the one live Codex manifest; it keeps running after every CLI Goal call, including a rejected blank objective, and a CLI call that spells the same CODEX_HOME differently reuses it. A send on the second task while the first task's Goal is active leaves that Goal active. The work turn Codex runs for the Goal is active and interruptible whether the window or the CLI set it; a history read, during it or after pausing the Goal ends it, and even with another model selected, never resumes the thread, because history is read from Playhouse's store. Each completed Goal commentary message appears in order in CLI history and the open conversation while the turn remains active, and reopening the task restores both messages during the turn. When pausing ends the turn, its final answer and terminal command activity join the existing commentary on the same provider turn exactly once and without a synthetic user message or a Codex thread read. Stop preserves a second turn's commentary and final item when the provider acknowledges interruption without a terminal event. A usage read the server never answers times out without stopping the server and keeps the last known Codex account, and the next refresh reads it again. In the UI, the window sets a Goal and follows the turn Codex starts for it, which stays active and interruptible while the CLI sends on the second task and ends when the window pauses the Goal; a Goal the CLI sets appears in the open window without reopening the task, the window's pause and clear reach the CLI's Goal reads, and the Agents info block shows the Codex account read through that server.
test('test_codex_window_and_cli_share_one_app_server', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const { executable, stateDirectory, fixtureName } = codexFixtureWithState(playhouse, 'single-server-goal-success', 'single-server-fixture-state')
  const codexHome = join(playhouse.dataDirectory, 'codex-home')
  mkdirSync(codexHome, { recursive: true })
  expect(playhouse.env.CODEX_HOME, "The window and the CLI run on the profile's Codex home.").toBe(codexHome)
  const launches = join(stateDirectory, `${fixtureName}.app-servers`)
  function assertOneLiveServer(context: string, expectedPID?: number): Record<string, any> {
    const servers = recordedAppServers(launches)
    expect(servers.length, `${context}: one app-server runs per Codex home, got ${JSON.stringify(servers)}`).toBe(1)
    const server = servers[0]
    const pid = Number(server.pid)
    expect(pidIsRunning(pid), `${context}: the shared app-server keeps running.`).toBe(true)
    expect(liveCodexPIDs(playhouse), `${context}: the one live Codex manifest is the recorded server.`).toEqual([pid])
    if (expectedPID !== undefined) expect(pid, `${context}: the same app-server serves the window and the CLI.`).toBe(expectedPID)
    return server
  }
  const cliGoal = (args: string[], environment: NodeJS.ProcessEnv = {}) => playhouse.cliWith(environment, 'conversation', 'goal', ...args)
  const runtime = () => playhouse.cli('conversation', 'runtime')
  const codexUsage = (environment: NodeJS.ProcessEnv = {}) =>
    (playhouse.cliWith(environment, 'usage', 'get', '--refresh').providers ?? []).find((provider: any) => provider.provider === 'codex')

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createTask(playhouse, 'Shared Codex server', '--root', playhouse.repository('primary'), '--provider', 'codex')
  await openTask(page, 'Shared Codex server')
  // CLI substitution for the window's composer send (Electron 09).
  playhouse.cli('conversation', 'send', taskID, '--message', 'Hello from the window.')
  await expect(transcriptMessage(page, 'Hello from the window.')).toBeAttached({ timeout: 15_000 })
  await expect.poll(() => windowShowsResponding(page), { timeout: 30_000, message: "The window's Codex turn should finish." }).toBe(false)
  const server = assertOneLiveServer("After the window's send")
  const pid = Number(server.pid)
  expect(String(server.listen ?? '').startsWith('unix://'), 'The shared app-server listens on its unix socket.').toBe(true)
  expect(server.arguments ?? [], 'The one app-server always enables Codex Goals.').toContain('features.goals=true')
  expect(server.codexHome, "The app-server runs on the window's and the CLI's Codex home.").toBe(codexHome)
  const threadID: string = taskRecord(playhouse, taskID).codexThreadID
  expect(threadID).toBeTruthy()
  const userMessageIDs = historyMessages(playhouse, taskID).filter(message => message.role === 'user').map(message => message.id)
  await attachScreenshot(page, SHARED, 'shared-codex-server-1-window-turn')

  // The window sets a Goal and follows the turn Codex starts for it.
  // CLI substitution for the window's Goal mode composer (Electron 09); the active-goal row it shows is Electron 09's too.
  const objective = 'Keep the shared server running.'
  expect(cliGoal([taskID, 'set', '--text', objective])?.objective).toBe(objective)
  // OUTSTANDING (Electron 09): the native case waits for the composer's stop control
  // (pause-response-button), which shows while the window follows any running turn. Until the
  // composer lands, the transcript's own busy state stands in for it: the window marks the
  // conversation busy while it follows a running turn (its Working disclosure stays hidden after
  // an earlier final answer, as natively), checked with the daemon's runtime state it follows.
  const goalWorking = async () => {
    const daemon = (playhouse.cli('conversation', 'runtime').activeTaskIDs ?? []).some((id: string) => id.toUpperCase() === taskID.toUpperCase())
    const window = await page.getByTestId('conversation-scroll-view').getAttribute('aria-busy').catch(() => null) === 'true'
    return daemon && window
  }
  const goalStopped = async () => {
    const daemon = (playhouse.cli('conversation', 'runtime').activeTaskIDs ?? []).some((id: string) => id.toUpperCase() === taskID.toUpperCase())
    const window = await page.getByTestId('conversation-scroll-view').getAttribute('aria-busy').catch(() => null) === 'true'
    return !daemon && !window
  }
  await expect.poll(goalWorking, { timeout: 30_000, message: "The window should follow the Goal's work turn." }).toBe(true)
  expect(cliGoal([taskID, 'get'])?.objective).toBe(objective)
  assertOneLiveServer("After the window's Goal set", pid)

  const firstProgress = 'Checking the shared server.'
  const secondProgress = 'Verified the shared server.'
  const goalReply = `Goal work: ${objective}`
  await expect(transcriptMessage(page, firstProgress), 'Completed commentary appears in the open conversation during the Goal turn.').toBeAttached({ timeout: 15_000 })
  const goalTurnID: string = historyMessages(playhouse, taskID).find(message => message.text === firstProgress)?.turnID
  expect(goalTurnID).toBeTruthy()
  function assertGoalMessages(expected: string[], turnID: string, checkGlobalCounts = true) {
    const messages = historyMessages(playhouse, taskID)
    const goalMessages = messages.filter(message => message.turnID === turnID)
    expect(goalMessages.map(message => message.text)).toEqual(expected)
    expect(goalMessages.map(message => message.role)).toEqual(expected.map(() => 'assistant'))
    expect(messages.filter(message => message.role === 'user').map(message => message.id)).toEqual(userMessageIDs)
    if (checkGlobalCounts) for (const text of expected) expect(messages.filter(message => message.text === text).length).toBe(1)
  }
  assertGoalMessages([firstProgress], goalTurnID)
  touch(join(stateDirectory, 'release-goal-progress'))
  cliGoal([taskID, 'get'])
  await expect(transcriptMessage(page, secondProgress), 'The next completed message appears before the Goal turn ends.').toBeAttached({ timeout: 15_000 })
  assertGoalMessages([firstProgress, secondProgress], goalTurnID)
  const firstTop = (await transcriptMessage(page, firstProgress).boundingBox())!.y
  const secondTop = (await transcriptMessage(page, secondProgress).boundingBox())!.y
  expect(firstTop).toBeLessThan(secondTop)
  expect(await goalWorking()).toBe(true)
  await attachScreenshot(page, SHARED, 'shared-codex-server-live-goal-commentary')
  await attachElementScreenshot(transcriptMessage(page, secondProgress), SHARED, 'shared-codex-server-live-goal-message')

  await returnToBoard(page)
  await openTask(page, 'Shared Codex server')
  await expect(transcriptMessage(page, firstProgress)).toBeAttached({ timeout: 15_000 })
  await expect(transcriptMessage(page, secondProgress)).toBeAttached()
  await expect.poll(goalWorking, { timeout: 15_000, message: 'Reopening restores the commentary while the Goal turn is still active.' }).toBe(true)
  await attachScreenshot(page, SHARED, 'shared-codex-server-reopened-live-goal')

  // A CLI send on another task, on the same server, leaves the followed Goal turn running.
  const otherID = createTask(playhouse, 'Second Codex task', '--root', playhouse.repository('primary'), '--provider', 'codex')
  playhouse.cli('conversation', 'send', otherID, '--message', 'Hello from the second task.')
  expect(taskRecord(playhouse, otherID).codexThreadID).not.toBe(threadID)
  const afterSend = runtime()
  expect(afterSend.activeThreadIDs ?? [], `The followed Goal turn stays active: ${JSON.stringify(afterSend)}`).toContain(threadID)
  expect(afterSend.interruptibleThreadIDs ?? [], `The followed Goal turn stays interruptible: ${JSON.stringify(afterSend)}`).toContain(threadID)
  expect(await goalWorking(), 'The window still shows the Goal working.').toBe(true)
  assertOneLiveServer('After a CLI send on the second task', pid)
  // A history read meanwhile, even with another model selected, never resumes the thread under the Goal's turn.
  const resumes = join(stateDirectory, `${fixtureName}.resumes`)
  const threadResumes = () => jsonLines(resumes).filter(record => record?.threadId === threadID)
  playhouse.cli('conversation', 'model', taskID, 'set', 'gpt-6-sol')
  const resumedBefore = threadResumes().length
  expect(historyTexts(playhouse, taskID)).toContain('Hello from the window.')
  expect(threadResumes().length, 'A history read never resumes a thread under its running Goal turn.').toBe(resumedBefore)
  expect(runtime().interruptibleThreadIDs ?? [], 'The Goal turn keeps running.').toContain(threadID)
  await attachScreenshot(page, SHARED, 'shared-codex-server-2-window-goal-working-after-cli-send')

  // Pausing the Goal ends its turn; a rejected CLI set leaves the server running.
  // CLI substitution for the window's Goal pause button (Electron 09); its "Paused goal" title is Electron 09's too.
  cliGoal([taskID, 'pause'])
  await expect.poll(() => cliGoal([taskID, 'get'])?.status, { timeout: 10_000, message: "The pause should reach the CLI's Goal read." }).toBe('paused')
  await expect.poll(() => (runtime().activeThreadIDs ?? []).includes(threadID), { timeout: 10_000, message: 'Pausing the Goal ends the turn the window followed.' }).toBe(false)
  await expect.poll(goalStopped, { timeout: 10_000, message: 'The window shows the followed turn ending.' }).toBe(true)
  const blank = playhouse.cliFailure('conversation', 'goal', taskID, 'set', '--text', '   ')
  expect(blank.status).toBe(2)
  expect(blank.code).toBe('invalid_argument')
  assertOneLiveServer('After a pause and a rejected CLI Goal set', pid)
  await attachScreenshot(page, SHARED, 'shared-codex-server-3-window-paused-goal')

  // CLI history, usage refreshes (one the server never answers) and a CLI call with CODEX_HOME spelled differently use the same server.
  expect(historyTexts(playhouse, taskID)).toContain('Hello from the window.')
  expect(threadResumes().length, "History is read from Playhouse's store, so it never resumes the thread, even once the turn ends.").toBe(resumedBefore)
  // The Goal's work turn, which no send streamed, is recorded once from its streamed items and shows in the window.
  await expect.poll(() => historyTexts(playhouse, taskID).includes(goalReply), { timeout: 15_000, message: 'The final answer is merged when the Goal turn ends.' }).toBe(true)
  assertGoalMessages([firstProgress, secondProgress, goalReply], goalTurnID)
  await expect(transcriptMessage(page, goalReply), 'The window shows the recorded Goal turn.').toBeAttached({ timeout: 15_000 })
  for (const text of [firstProgress, secondProgress, goalReply]) {
    await expect.poll(() => answerCount(page, text), { timeout: 5_000, message: `The completed Goal shows one row for ${text}` }).toBe(1)
  }
  expect(await expandActivityDetails(page), 'The finalized Goal shows its command activity.').toBe(true)
  const activity = activityDetails(page).getByTestId(`codex-activity-title-${goalTurnID}-check`)
  await expect(activity.first()).toBeAttached({ timeout: 10_000 })
  await expect(activity).toHaveCount(1)
  expect((await activity.first().getAttribute('aria-label')) ?? await activity.first().innerText()).toContain('echo goal-check')
  const requested = existsSync(`${executable}.methods`) ? readFileSync(`${executable}.methods`, 'utf8').split('\n') : []
  expect(requested, "The method log saw this case's Goal requests.").toContain('thread/goal/set')
  for (const method of ['thread/read', 'thread/turns/list', 'thread/items/list']) {
    expect(requested, `Recording the Goal turn never reads Codex's thread (${method}).`).not.toContain(method)
  }
  await reveal(transcriptMessage(page, goalReply))
  await attachScreenshot(page, SHARED, 'shared-codex-server-4-recorded-goal-turn')
  expect(codexUsage()?.account).toBe('codex-fixture@example.com')
  const hang = join(stateDirectory, `${fixtureName}.account-read-hang`)
  touch(hang)
  const readStarted = Date.now()
  const timedOut = codexUsage({ PLAYHOUSE_E2E_CODEX_ACCOUNT_READ_TIMEOUT_SECONDS: '2' })
  expect(Date.now() - readStarted, 'An unanswered usage read gives up after its timeout.').toBeLessThan(15_000)
  expect(existsSync(hang), 'The refresh asked the shared server for the account.').toBe(false)
  expect(timedOut?.account, 'A timed-out read keeps the last known account.').toBe('codex-fixture@example.com')
  assertOneLiveServer('After an unanswered usage read', pid)
  expect(codexUsage()?.account, 'The next refresh reads the account again.').toBe('codex-fixture@example.com')
  expect(cliGoal([taskID, 'get'], { CODEX_HOME: `${codexHome}/.` })?.status).toBe('paused')
  assertOneLiveServer('After CLI history, usage refreshes and a respelled CODEX_HOME', pid)

  // Clearing the Goal; the CLI reads that it is gone.
  // CLI substitution for the window's Goal clear button (Electron 09).
  cliGoal([taskID, 'clear'])
  await expect.poll(() => {
    const { status, response } = cliResponse(playhouse, {}, 'conversation', 'goal', taskID, 'get')
    return status === 0 && response.ok === true && (response.result === null || typeof response.result !== 'object')
  }, { timeout: 10_000, message: "The clear should reach the CLI's Goal read." }).toBe(true)
  assertOneLiveServer('After a Goal clear', pid)

  // A Goal the CLI sets on the shared server reaches the open window without reopening the task:
  // its turn's commentary streams into the open transcript. (The active-goal row and title the
  // native window shows for it are Electron 09's.)
  const cliObjective = 'Set from the command line.'
  expect(cliGoal([taskID, 'set', '--text', cliObjective])?.objective).toBe(cliObjective)
  assertOneLiveServer('After a CLI Goal set', pid)
  await expect.poll(() => answerCount(page, firstProgress), { timeout: 15_000, message: "The second Goal turn's commentary appears before Stop." }).toBe(2)
  await attachScreenshot(page, SHARED, 'shared-codex-server-4-cli-goal-in-window')
  const stopTurnID: string = historyMessages(playhouse, taskID).filter(message => message.text === firstProgress).at(-1)?.turnID
  expect(stopTurnID).toBeTruthy()
  assertGoalMessages([firstProgress], stopTurnID, false)
  // CLI substitution for the window's Stop button (Electron 09).
  playhouse.cli('conversation', 'stop', taskID)
  const stoppedReply = `Goal work: ${cliObjective}`
  await expect(transcriptMessage(page, stoppedReply), 'Stop preserves the last item without a terminal event.').toBeAttached({ timeout: 15_000 })
  assertGoalMessages([firstProgress, stoppedReply], stopTurnID, false)
  expect(await answerCount(page, firstProgress)).toBe(2)
  expect(await answerCount(page, stoppedReply)).toBe(1)
  await reveal(transcriptMessage(page, stoppedReply))
  await attachScreenshot(page, SHARED, 'shared-codex-server-stopped-goal')
  const cleared = cliResponse(playhouse, {}, 'conversation', 'goal', taskID, 'clear')
  expect(cleared.status).toBe(0)
  expect(cleared.response.result === null || cleared.response.result === undefined, 'Clearing returns no Goal.').toBe(true)

  // The board's Agents info block (agents-info-codex-account) is not ported yet; the account the
  // shared server read is checked through the CLI's usage read above.
  await returnToBoard(page)
  assertOneLiveServer('With the window and the CLI both done', pid)
  await attachScreenshot(page, SHARED, 'shared-codex-server-5-board')
})

const LEGACY = 'test_codex_legacy_keyed_server_retires_after_restart'

// case-contract: test_codex_legacy_keyed_server_retires_after_restart | A Codex app-server started under the earlier shared-client key, which also held two goal flags, is retired by the next daemon. When its daemon dies and a fresh daemon starts for the data folder, it reconnects to the legacy server only to retire it: with no turn left to follow, the server is stopped and its manifest removed, and the next Codex send, from the CLI or, in the UI, from the window, runs on one new server under the current key (executable, Codex home, data folder), leaving one live Codex server.
test('test_codex_legacy_keyed_server_retires_after_restart', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const { stateDirectory, fixtureName } = codexFixtureWithState(playhouse, 'single-server-goal-success', 'legacy-server-fixture-state')
  const codexHome = join(playhouse.dataDirectory, 'codex-home')
  mkdirSync(codexHome, { recursive: true })
  const taskID = createTask(playhouse, 'Legacy Codex server', '--root', playhouse.repository('primary'), '--provider', 'codex')
  // The profile's daemon starts the server under the current key. (The profile is private to the
  // test, as the native case's restart service is, so its daemon may be killed.)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Legacy Codex server')
  // CLI substitution for the window's composer send (Electron 09).
  playhouse.cli('conversation', 'send', taskID, '--message', 'Before the upgrade.')
  await expect(transcriptMessage(page, 'Before the upgrade.')).toBeAttached({ timeout: 15_000 })
  await expect.poll(() => windowShowsResponding(page), { timeout: 30_000, message: 'The first turn should finish.' }).toBe(false)
  const current = agentManifest(playhouse, 'codex')
  expect(current, 'The current server recorded its manifest.').toBeTruthy()
  const { path, manifest } = current!
  const parts: string[] = manifest.keyParts
  expect(parts.length, "A current server's key is its executable, Codex home and data folder.").toBe(3)
  const legacyServer = manifest.process
  await app.close()
  await killDaemon(playhouse)
  expect(agentIsAlive(playhouse, legacyServer), 'The server outlives its daemon.').toBe(true)

  // Rename the manifest to the key a server started before one app-server served every caller
  // had: it also held the goal-feature and goal-runtime flags.
  const service: string = manifest.serviceName
  expect(service).toBe(serviceName(playhouse))
  const oldHash: string = manifest.keyHash
  const legacyParts = [parts[0], codexHome, 'false', 'false', parts[2]]
  const legacyHash = createHash('sha256').update([...legacyParts, service].join('\u0001')).digest().subarray(0, 12).toString('hex')
  const runs = dirname(path)
  renameSync(join(runs, `${oldHash}.log`), join(runs, `${legacyHash}.log`))
  rmSync(join(runs, `${oldHash}.owner.lock`), { force: true })
  rmSync(path)
  const legacyPath = join(runs, `${legacyHash}.json`)
  writeFileSync(legacyPath, JSON.stringify({ ...manifest, keyHash: legacyHash, keyParts: legacyParts }))

  // The window's first requests start a fresh daemon, which retires the legacy server. With a 30s
  // idle limit the watch checks every 7.5s: only retiring stops the server in time.
  playhouse.env.PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS = '30'
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect.poll(() => agentIsAlive(playhouse, legacyServer), { timeout: 20_000, message: 'The legacy-keyed server is retired once idle.' }).toBe(false)
  await expect.poll(() => existsSync(legacyPath), { timeout: 10_000, message: "The retired server's manifest is removed." }).toBe(false)

  await openTask(page, 'Legacy Codex server')
  // CLI substitution for the window's composer send (Electron 09); its success stands in for the
  // composer's absent error banner.
  const after = cliResponse(playhouse, {}, 'conversation', 'send', taskID, '--message', 'After the upgrade.')
  expect(after.status, `The send on the new server succeeds: ${JSON.stringify(after.response)}`).toBe(0)
  await expect(transcriptMessage(page, 'After the upgrade.')).toBeAttached({ timeout: 15_000 })
  await expect.poll(() => windowShowsResponding(page), { timeout: 30_000, message: 'The send should finish on the new server.' }).toBe(false)
  expect(taskStatus(playhouse, taskID), 'The send on the new server succeeds.').not.toBe('Blocked')
  expect(historyTexts(playhouse, taskID), 'The new server holds the conversation.').toContain('After the upgrade.')
  const live = agentManifests(playhouse).filter(entry => entry.kind === 'codex' && entry.manifest.serviceName === service && agentIsAlive(playhouse, entry.manifest.process))
  expect(live.length, `One live Codex server remains: ${JSON.stringify(live.map(entry => entry.manifest))}`).toBe(1)
  expect(live[0]?.manifest.keyParts?.length, 'The new server uses the current key.').toBe(3)
  const newPID = Number(live[0]?.manifest.process?.pid)
  expect(newPID).not.toBe(Number(legacyServer.pid))
  const running = recordedAppServers(join(stateDirectory, `${fixtureName}.app-servers`)).filter(record => pidIsRunning(Number(record.pid)))
  expect(running.map(record => Number(record.pid)), 'One app-server runs on the Codex home.').toEqual([newPID])
  await attachScreenshot(page, LEGACY, 'legacy-codex-server-retired-window-send-on-new-server')
})

const STALLED = 'test_codex_app_server_that_never_listens_is_replaced_once'

// case-contract: test_codex_app_server_that_never_listens_is_replaced_once | A Codex app-server Playhouse just started that keeps running but never listens on its socket within the connect window is stopped, its socket and manifest are removed, and one replacement is started: the send that hit it completes on the replacement, which is the one live Codex manifest and serves the next send without another launch, and the conversation shows the reply with no error. When the replacement never listens either, the send fails saying the app-server never started listening, both servers are stopped, and no Codex manifest is left behind.
test('test_codex_app_server_that_never_listens_is_replaced_once', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // Installs a fixture whose first socket server (or, for `-always`, every one) runs without ever
  // listening, and returns readers for its hung and recorded socket servers.
  function useStallingFixture(behavior: string) {
    const { stateDirectory, fixtureName } = codexFixtureWithState(playhouse, behavior, `codex-fixture-${behavior}-state`)
    const stalled = () => {
      const file = join(stateDirectory, `${fixtureName}.stalled`)
      return existsSync(file) ? readFileSync(file, 'utf8').split('\n').map(line => Number.parseInt(line, 10)).filter(Number.isFinite) : []
    }
    const sockets = () => recordedSocketServers(join(stateDirectory, `${fixtureName}.app-servers`))
    return { stalled, sockets }
  }
  const codexManifestPaths = () => agentManifests(playhouse).filter(entry => entry.kind === 'codex').map(entry => entry.path).sort()
  // No periodic usage refresh: a refresh is one more read that would start servers of its own.
  playhouse.env.PLAYHOUSE_E2E_CODEX_SERVER_CONNECT_SECONDS = '5'
  playhouse.env.PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS = '3600'

  const { stalled, sockets } = useStallingFixture('single-server-stall-listen-success')
  const taskID = createTask(playhouse, 'Stalled Codex server', '--root', playhouse.repository('primary'), '--provider', 'codex')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Stalled Codex server')
  // CLI substitution for the window's composer send (Electron 09); its success stands in for the
  // composer's absent error banner.
  const first = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Reach a listening server.')
  await expect(transcriptMessage(page, 'Reach a listening server.')).toBeAttached({ timeout: 15_000 })
  expect((await first.finish(60_000)).response.ok, 'The send that hit the hung server succeeds on the replacement.').toBe(true)
  await expect.poll(async () => sockets().length === 2 && !(await windowShowsResponding(page)), {
    timeout: 40_000, message: `The send should finish on the replacement: ${JSON.stringify(sockets())}`
  }).toBe(true)
  const servers = sockets()
  expect(servers.length, `The server that never listened is replaced once: ${servers}`).toBe(2)
  const [hung, replacement] = [servers[0], servers[servers.length - 1]]
  expect(stalled(), 'The first server Playhouse started never listened.').toEqual([hung])
  await expect.poll(() => pidIsRunning(hung), { timeout: 10_000, message: 'The server that never listened is stopped.' }).toBe(false)
  expect(pidIsRunning(replacement), 'The replacement keeps running.').toBe(true)
  expect(liveCodexPIDs(playhouse), 'The replacement is the one live Codex manifest.').toEqual([replacement])
  const messages = historyMessages(playhouse, taskID)
  expect(messages.some(message => message.text === 'Reach a listening server.')).toBe(true)
  const reply: string | undefined = messages.filter(message => message.role === 'assistant').at(-1)?.text
  expect(reply, 'The replacement answered.').toBeTruthy()
  expect(reply!.trim().length, "The replacement's reply has text.").toBeGreaterThan(0)
  await expect(transcriptMessage(page, reply!), "The window shows the replacement's reply.").toBeAttached({ timeout: 10_000 })
  expect(taskStatus(playhouse, taskID), 'The send did not fail.').not.toBe('Blocked')
  await attachScreenshot(page, STALLED, 'stalled-codex-server-1-window-send-on-replacement')

  const assistantReplies = () => historyMessages(playhouse, taskID).filter(message => message.role === 'assistant').length
  // The first turn may also have answered Playhouse's outcome reminder, so the next send is
  // answered once the count grows past what it is now.
  const repliesBefore = assistantReplies()
  // CLI substitution for the window's composer send (Electron 09).
  const next = cliResponse(playhouse, {}, 'conversation', 'send', taskID, '--message', 'Reuse the replacement.')
  expect(next.status, `The next send succeeds: ${JSON.stringify(next.response)}`).toBe(0)
  await expect(transcriptMessage(page, 'Reuse the replacement.')).toBeAttached({ timeout: 15_000 })
  await expect.poll(async () => assistantReplies() > repliesBefore && !(await windowShowsResponding(page)), {
    timeout: 30_000, message: 'The next send should be answered.'
  }).toBe(true)
  expect(sockets().length, 'The next send reuses the replacement without another launch.').toBe(2)

  // Every server the next fixture starts hangs: the send fails saying why.
  await app.close()
  const earlierManifests = codexManifestPaths()
  const { stalled: allStalled, sockets: allSockets } = useStallingFixture('single-server-stall-listen-always-success')
  const failingID = createTask(playhouse, 'Codex server that never listens', '--root', playhouse.repository('primary'), '--provider', 'codex')
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Codex server that never listens')
  // Opening the window reads Codex too (usage, models), and each read that finds no server makes
  // its own attempt: a server and one replacement. Let those reads fail first and count only the
  // send's servers. An odd count means the hung server is stopped but its replacement has not
  // recorded itself yet.
  let launchServers: number[] = []
  let unchangedSince = Date.now()
  await expect.poll(() => {
    const current = allSockets()
    if (JSON.stringify(current) !== JSON.stringify(launchServers)) { launchServers = current; unchangedSince = Date.now() }
    return current.length % 2 === 0 && current.every(pid => !pidIsRunning(pid)) && Date.now() - unchangedSince >= 2_000
  }, { timeout: 30_000, intervals: [250], message: `The window's own Codex reads finish before the send: ${JSON.stringify(allSockets())}` }).toBe(true)
  expect([0, 2], `The window's reads share one attempt: ${launchServers}`).toContain(launchServers.length)
  // CLI substitution for the window's composer send (Electron 09): the CLI's error carries the
  // reason the native window shows in its error banner (codex-chat-error).
  const failed = cliResponse(playhouse, {}, 'conversation', 'send', failingID, '--message', 'Never reaches a server.')
  expect(failed.status, 'The send fails.').not.toBe(0)
  const errorText = `${failed.response.error?.message ?? ''}`
  expect(errorText, errorText).toContain('never started listening')
  const failedServers = allSockets().filter(pid => !launchServers.includes(pid))
  expect(failedServers.length, `Playhouse starts one replacement and no more: ${failedServers}`).toBe(2)
  expect(allStalled(), 'No server ever listened.').toEqual(allSockets())
  for (const pid of failedServers) {
    await expect.poll(() => pidIsRunning(pid), { timeout: 10_000, message: 'Every server that never listened is stopped.' }).toBe(false)
  }
  expect(codexManifestPaths(), 'No Codex manifest is left behind.').toEqual(earlierManifests)
  await attachScreenshot(page, STALLED, 'stalled-codex-server-2-window-after-never-listening-send')
})
