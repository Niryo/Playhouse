import { existsSync, mkdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { agentWindow, closeAgentWindow, expectReadOnlyAgentWindow } from './support/b-conversation'
import { openMcpPage } from './support/mcp'
import { expect, test, type Playhouse } from './support/playhouse'
import { returnToBoard } from './support/transcript'
import { transcriptContains, transcriptMessage, until } from './support/transcript-live'
import { expandActivityDetails, frame, labelOf, openToolCallGroup, scrollTranscriptUntilExists } from './support/transcript-tools'
import {
  createOpenCodeTask, createSkillsTask, historyTexts, installOpenCodeFixture, jsonLines, killDaemon, makeSkillRepository, openCodeLaunches,
  openCodeManifests, openCodeServerManifest, openCodeSessions, openTaskFromAnywhere, processIsAlive, rawCLIWith, skillManifest, skillsCodexHome,
  skillsHome, transcriptMessages, useOpenCodeFixture, waitForOpenCodeTurn, writeInstalledPlugin, writeSkill, writeText
} from './support/transcript-opencode'

/**
 * OpenCode conversations (PlayhouseUITests+Cases36): turns on the one shared `opencode serve`,
 * their tool rows, resumed and recovered sessions, and what OpenCode's server reports.
 *
 * The native cases send from the composer, and so do these: its provider menu, model picker, Plan
 * toggle and Send drive the turns, and its error banner shows a failed turn's message. Sends the
 * native cases make with runCLI stay on the CLI.
 */

const resolved = (path: string) => { try { return realpathSync(path) } catch { return resolve(path) } }

const composer = (page: Page) => page.getByTestId('message-composer')
const picker = (page: Page) => page.getByTestId('model-picker-menu')

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/** setPlanMode: the Plan button turns plan mode on or off. */
async function setPlanMode(page: Page, on: boolean) {
  const plan = page.getByTestId('conversation-plan-button')
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  if ((await plan.getAttribute('data-accessibility-value') === 'On') !== on) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', on ? 'On' : 'Off', { timeout: 5_000 })
}

/** chooseModelOption: clicks a row of the open model popover and checks it is the one now checked. */
async function chooseModelOption(page: Page, id: string) {
  const option = page.getByTestId(`model-option-${id}`)
  await expect(option, `The model popover lists model-option-${id}.`).toBeVisible({ timeout: 10_000 })
  await option.click()
  await expect(option, `The click checks model-option-${id}, not a row beside it.`).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
}

/**
 * assertOpenCodeLaunchSharesGallery: Playhouse passes OpenCode none of the gallery for a turn sent
 * from the window: OpenCode uses what it finds in the task's working folder itself.
 */
async function assertOpenCodeLaunchSharesGallery(playhouse: Playhouse, page: Page, caseID: string, executable: string) {
  const root = join(playhouse.dataDirectory, 'opencode-shared')
  mkdirSync(join(root, '.opencode/agents'), { recursive: true })
  writeFileSync(join(root, '.mcp.json'), JSON.stringify({ mcpServers: { 'oc-stdio': { type: 'stdio', command: 'node', args: ['server.js'] } } }))
  writeFileSync(join(root, 'opencode.json'), JSON.stringify({ mcp: { 'oc-own': { type: 'local', command: ['node', 'own.js'] } } }))
  writeFileSync(join(root, '.opencode/agents/oc-planner.md'), '---\nname: oc-planner\ndescription: Plans with OpenCode\n---\n\nPlan.\n')
  writeText(join(skillsHome(playhouse), '.agents/AGENTS.md'), 'Shared OpenCode rule marker.\n')
  writeSkill(join(skillsCodexHome(playhouse), 'skills'), 'oc-codex-own', "A Codex skill OpenCode doesn't read")
  writeSkill(join(root, '.agents/skills'), 'oc-native', 'A skill OpenCode reads itself')
  writeSkill(join(root, '.claude/skills'), 'oc-off', 'A skill turned off in Playhouse')
  const taskID = createOpenCodeTask(playhouse, 'OpenCode shared gallery', [root])
  const catalog = playhouse.cli('skills', 'list', '--task', taskID)
  const skills: any[] = catalog.repositories?.[0]?.skills ?? []
  const offID = skills.find(skill => skill.name === 'oc-off')?.id
  expect(offID, 'The working folder lists the skill to turn off.').toBeTruthy()
  playhouse.cli('skills', 'disable', '--task', taskID, '--skill', offID)
  const mentions = playhouse.cli('mentions', 'list', '--task', taskID, '--query', 'oc-planner')
  const planner = (mentions.items ?? []).find((item: any) => item.id === 'agent:oc-planner')
  expect(planner, 'The @ mention menu lists the .opencode/agents agent.').toBeTruthy()
  expect(String(planner.reference ?? ''), JSON.stringify(planner)).toContain('the OpenCode agent `oc-planner`')
  await openTaskFromAnywhere(page, 'OpenCode shared gallery')
  await sendFromComposer(page, 'Use the gallery.')
  const turn = await waitForOpenCodeTurn(playhouse, page, executable, 'Use the gallery.')
  expect(String(turn.instructions ?? ''), "A rule OpenCode doesn't read itself isn't added.").not.toContain('Shared OpenCode rule marker.')
  expect((turn.permissions ?? []).length, 'A skill turned off in Playhouse adds no rule: OpenCode uses what it finds.').toBe(0)
  expect(turn.skills, "OpenCode finds the working folder's skills itself.").toEqual(['oc-native', 'oc-off'])
  expect(turn.mcp, "OpenCode runs the folder's own opencode.json servers, and none from .mcp.json.")
    .toEqual({ 'oc-own': { type: 'local', command: ['node', 'own.js'] } })
  expect(existsSync(join(playhouse.dataDirectory, 'opencode-runs/shared-config')), 'Playhouse writes no OpenCode config.').toBe(false)
  expect(await until(() => transcriptContains(page, 'OpenCode fixture answered in build mode'), 15_000), "The gallery turn's answer shows.").toBe(true)
  await attachScreenshot(page, caseID, 'opencode-3-gallery-turn')
}

const TOOLS = 'test_opencode_turn_runs_tools_and_resumes_session'

// case-contract: test_opencode_turn_runs_tools_and_resumes_session | An OpenCode task lists the models OpenCode's server offers the task's folder once its list settles, never the built-in models OpenCode lists briefly while it loads, after the picker's own Default, without creating a session, and its selected model and effort reach the session, with Extra High asking for the model's strongest variant, high. A turn runs on the one `opencode serve` every task shares, started on a loopback port behind a password with OpenCode's self-update turned off and no skill, rule or MCP configuration of Playhouse's (no inline config, no config file, its Claude Code compatibility left on): the session works in the task's working folder, the task's other roots are allowed to it as external directories, and Playhouse's task instructions reach OpenCode as a session instruction entry, writing nothing into the repository, while code mode adds no permission rules over the user's own. The turn's commentary, shell and edit tool rows, real file edit and final answer are recorded, and the tokens of every step are added to the task's usage. The task keeps the OpenCode session ID, a second turn prompts that same session on the same server without handoff context or a new session, and a plan-mode turn runs OpenCode's plan agent. With automatic compaction on, switching a large session's model compacts it first through OpenCode's own compaction, recorded as an automatic compaction row and as the compaction in the task's token map. Playhouse passes OpenCode none of the gallery: a global rule OpenCode doesn't read itself isn't added to the session's instructions, and a skill turned off in Playhouse or a repository's .mcp.json server adds no permission rule or server, while the skills and `opencode.json` MCP servers of the task's working folder are what OpenCode finds itself. The @ mention menu lists an agent from .opencode/agents as an OpenCode agent. In the window the composer offers OpenCode, its model picker lists OpenCode's models with its default shown and saves the one picked, the conversation shows the commentary, the shell and edit rows labelled with their command or file and Completed, and the final answer, the second and plan answers appear after them, and a turn sent from the window carries only Playhouse's task instructions.
test('test_opencode_turn_runs_tools_and_resumes_session', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-turns')
  // OpenCode's first model list names only its built-in models, as it does while it loads.
  const transient = executable + '.transient-models'
  writeFileSync(transient, '')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const primary = playhouse.repository('primary'), secondary = playhouse.repository('secondary')
  const taskID = createOpenCodeTask(playhouse, 'OpenCode tools', [primary, secondary])
  // The window warms every provider's model catalog once the daemon runs (warmModelCatalogs).
  await expect.poll(() => (playhouse.cli('conversation', 'models', taskID, '--cached').models ?? []).some((model: any) => model.id === 'fixture/fast'), {
    timeout: 15_000, message: 'Startup warms OpenCode models'
  }).toBe(true)
  await openTaskFromAnywhere(page, 'OpenCode tools')
  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu, "The composer names OpenCode as the task's provider.").toHaveAttribute('aria-label', /OpenCode/, { timeout: 10_000 })
  await providerMenu.click()
  const openCodeItem = page.getByTestId('conversation-provider-opencode')
  await expect(openCodeItem, 'The provider menu offers OpenCode.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, TOOLS, 'opencode-1-provider-menu')
  await attachElementScreenshot(openCodeItem, TOOLS, 'opencode-1-provider-menu-item')
  await page.keyboard.press('Escape')
  await expect(openCodeItem, 'Escape closes the provider menu.').toHaveCount(0, { timeout: 5_000 })

  // The model picker lists the models a new OpenCode session offers, OpenCode's own default checked.
  await expect(picker(page), "The picker shows OpenCode's default model.").toHaveAttribute('aria-label', /Fixture Fast/, { timeout: 15_000 })
  await picker(page).click()
  await expect(page.getByTestId('model-option-fixture/deep'), "The picker lists OpenCode's models.").toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('model-option-fixture/fast'), "The picker lists OpenCode's models.").toBeVisible()
  expect(existsSync(transient), 'OpenCode answered once with only its built-in models.').toBe(false)
  await expect(page.getByTestId('model-option-builtin/free'), "The list OpenCode answered while it loaded isn't shown.").toHaveCount(0)
  await attachScreenshot(page, TOOLS, 'opencode-1-model-picker')
  await chooseModelOption(page, 'fixture/deep')
  await picker(page).click()
  await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, { timeout: 10_000, message: 'Choosing a model in the picker saves it for the task.' })
    .toBe('fixture/deep')
  await expect(picker(page)).toHaveAttribute('aria-label', /Fixture Deep/, { timeout: 10_000 })

  const target = join(primary, 'opencode-fixture.txt')
  rmSync(target, { force: true })
  try {
    await sendFromComposer(page, '[[tools]] [[late-prompt-reply]] Update the fixture file.')
    const first = await waitForOpenCodeTurn(playhouse, page, executable, '[[tools]]')
    expect(first.model).toBe('fixture/deep')
    expect(new Set((first.additionalDirectories ?? []).map(resolved)), "The task's other roots are allowed to the session.").toEqual(new Set([resolved(secondary)]))
    expect(first.instructionKeys).toEqual(['playhouse'])
    expect(String(first.instructions ?? ''), 'The task instructions reach OpenCode as a session instruction entry.').toContain(taskID)
    const launches = openCodeLaunches(executable)
    const launch = launches[launches.length - 1]
    expect(launch?.arguments, 'The turn runs on `opencode serve`.').toEqual(['serve', '--hostname', '127.0.0.1', '--port', '0'])
    expect(launch?.hasPassword).toBe(true)
    expect(launch?.configFile ?? null, 'Playhouse gives the server no config file of its own.').toBeNull()
    expect(launch?.inlineConfig ?? null, 'Playhouse gives the server no inline config.').toBeNull()
    expect((first.permissions ?? []).every((rule: any) => rule.action === 'external_directory'), "Code mode keeps the user's own OpenCode permission rules.").toBe(true)
    expect(readFileSync(target, 'utf8')).toBe('Written by the OpenCode fixture.\n')
    await expect(transcriptMessage(page, 'OpenCode fixture edited opencode-fixture.txt.'), "The window shows OpenCode's final answer.").toBeAttached({ timeout: 15_000 })
    expect(await expandActivityDetails(page), "The settled turn's work opens.").toBe(true)
    expect(await until(() => transcriptContains(page, 'Looking at the repository first.'), 10_000), 'The window shows the commentary OpenCode wrote before its tools.').toBe(true)
    await openToolCallGroup(page, 'codex-activity-tool-group-call_shell')
    const shellRow = page.getByTestId('codex-activity-row-call_shell').first()
    const editRow = page.getByTestId('codex-activity-row-call_edit').first()
    await expect(shellRow, 'The shell tool call has its row.').toBeAttached({ timeout: 10_000 })
    await expect(editRow, 'The edit tool call has its row.').toBeAttached({ timeout: 10_000 })
    expect(await labelOf(shellRow), 'The shell row names its command and that it completed.').toBe('Running echo fixture-shell, Completed')
    expect(await labelOf(editRow), 'The edit row says it edited a file and completed.').toBe('Editing 1 file, Completed')
    await attachScreenshot(page, TOOLS, 'opencode-2-tools-turn')
    await attachElementScreenshot(shellRow, TOOLS, 'opencode-2-shell-row')
    const session: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
    expect(session, 'The task keeps its OpenCode session.').toBeTruthy()
    await expect(page.getByTestId('pause-response-button'), 'The first turn settled.').toHaveCount(0, { timeout: 10_000 })
    const serverTurns = openCodeServerManifest(playhouse)?.turns
    expect(serverTurns, 'The shared server has its manifest.').toBeTruthy()
    expect(serverTurns[session], 'The delayed prompt reply must not restore the finished turn.').toBeUndefined()

    await sendFromComposer(page, 'Anything else?')
    const second = await waitForOpenCodeTurn(playhouse, page, executable, 'Anything else?')
    expect(second.sessionId, 'The second turn resumes the same OpenCode session.').toBe(session)
    expect(String(second.prompt ?? '')).not.toContain('<playhouse-handoff-context>')
    await expect(transcriptMessage(page, 'OpenCode fixture answered in build mode with fixture/deep.')).toBeAttached({ timeout: 15_000 })

    await setPlanMode(page, true)
    await sendFromComposer(page, 'Plan the next change.')
    const planned = await waitForOpenCodeTurn(playhouse, page, executable, 'Plan the next change.')
    expect(planned.mode).toBe('plan')
    await expect(transcriptMessage(page, 'OpenCode fixture answered in plan mode with fixture/deep.'), 'The plan-mode answer appears after the earlier ones.')
      .toBeAttached({ timeout: 15_000 })
    await setPlanMode(page, false)
    await attachScreenshot(page, TOOLS, 'opencode-3-resumed-and-plan')

    // Switching a large session's model compacts it first, through OpenCode's own compaction.
    playhouse.cli('settings', 'set-auto-compaction', '--enabled', 'true', '--minimum', '10000')
    await picker(page).click()
    await chooseModelOption(page, 'fixture/fast')
    await picker(page).click()
    await expect(picker(page), 'The picker switches the task to Fixture Fast.').toHaveAttribute('aria-label', /Fixture Fast/, { timeout: 10_000 })
    await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, { timeout: 10_000, message: 'The task switches to Fixture Fast.' }).toBe('fixture/fast')
    await sendFromComposer(page, 'After the model switch.')
    await waitForOpenCodeTurn(playhouse, page, executable, 'After the model switch.')
    expect(jsonLines(executable + '.compactions').map(entry => entry?.sessionId)).toEqual([session])
    const switchedAnswer = transcriptMessage(page, 'OpenCode fixture answered in build mode with fixture/fast.')
    await expect(switchedAnswer).toBeAttached({ timeout: 15_000 })
    const compacted = playhouse.cli('task', 'token-waste', taskID)
    expect((compacted.agents ?? []).filter((agent: any) => agent.id === 'opencode').map((agent: any) => agent.compactions), "The token map shows OpenCode's compaction.")
      .toEqual([1])
    const compactionRow = page.locator('[data-testid^="context-compaction-row-"][aria-label*="Context compacted automatically"]').first()
    expect(await scrollTranscriptUntilExists(page, compactionRow), 'The window shows the automatic compaction row.').toBe(true)
    expect(await scrollTranscriptUntilExists(page, switchedAnswer), "The turn's answer renders with it.").toBe(true)
    const [rowBox, answerBox] = [await frame(compactionRow), await frame(switchedAnswer)]
    expect(rowBox && answerBox, 'The compaction row and the answer are laid out.').toBeTruthy()
    expect(rowBox!.y, "The compaction comes before the turn's answer.").toBeLessThan(answerBox!.y)
    await attachElementScreenshot(compactionRow, TOOLS, 'opencode-3-compaction-row')
    await attachScreenshot(page, TOOLS, 'opencode-3-compacted-on-model-switch')
    await assertOpenCodeLaunchSharesGallery(playhouse, page, TOOLS, executable)
  } finally {
    rmSync(target, { force: true })
  }
})

/** The plugin that records its background agent's end (the CLI case's OPENCODE_AGENT_LISTENER). */
const AGENT_LISTENER = 'Playhouse.service.on("agent.finished", function (e) { return Playhouse.setState("finished", { status: e.status, result: e.result, error: e.error }); });\n'

/**
 * assertOpenCodeServerFeatures: what OpenCode's server reports reaches Playhouse: MCP status and
 * its OAuth sign-in, and a plugin's background agent; an out-of-turn MCP call is refused.
 */
async function assertOpenCodeServerFeatures(playhouse: Playhouse, page: Page, executable: string) {
  const root = join(playhouse.dataDirectory, 'opencode-mcp')
  mkdirSync(root, { recursive: true })
  // The page lists the servers Claude and Codex read; OpenCode runs the same ones from the
  // folder's own opencode.json, which it reads itself.
  writeFileSync(join(root, '.mcp.json'), JSON.stringify({ mcpServers: {
    'oc-local': { type: 'stdio', command: 'node', args: ['server.js'] },
    'oc-remote': { type: 'http', url: 'https://example.test/mcp' }
  } }))
  writeFileSync(join(root, 'opencode.json'), JSON.stringify({ mcp: {
    'oc-local': { type: 'local', command: ['node', 'server.js'] },
    'oc-remote': { type: 'remote', url: 'https://example.test/mcp' }
  } }))
  const mcpTask = createOpenCodeTask(playhouse, 'OpenCode MCP', [root])
  const statuses = (): Record<string, any> => Object.fromEntries((playhouse.cli('mcp', 'status', '--task', mcpTask, '--provider', 'opencode').opencode ?? [])
    .filter((entry: any) => typeof entry.name === 'string').map((entry: any) => [entry.name, entry]))
  const before = statuses()
  expect(before['oc-local']?.status).toBe('connected')
  expect(before['oc-remote']?.needsSignIn, JSON.stringify(before)).toBe(true)
  // The MCP page marks the server OpenCode can't start without a sign-in with an OpenCode badge.
  const openCodeBadge = (server: string) => page.locator(`[data-testid^="mcp-signin-"][data-testid$="-opencode"][data-testid*="${server}"]`).first()
  await openTaskFromAnywhere(page, 'OpenCode MCP')
  await openMcpPage(page)
  await expect(openCodeBadge('oc-remote'), 'The server that needs a sign-in has an OpenCode badge.').toBeVisible({ timeout: 30_000 })
  await expect(openCodeBadge('oc-local'), 'A connected server has no sign-in badge.').toHaveCount(0)
  await attachElementScreenshot(openCodeBadge('oc-remote'), RECOVERY, 'opencode-10-mcp-signin-badge')
  await attachElementScreenshot(page.getByTestId('skills-page'), RECOVERY, 'opencode-10-mcp-page')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('skills-page'), 'Escape closes the page.').toHaveCount(0, { timeout: 5_000 })
  const started = playhouse.cli('mcp', 'authenticate', '--provider', 'opencode', '--name', 'oc-remote', '--task', mcpTask)
  expect(String(started.authorizationUrl ?? ''), JSON.stringify(started)).toMatch(/^https:\/\/example\.test\/oauth\/mcp-oc-remote\?attempt=/)
  writeFileSync(executable + '.oauth-complete', '')
  const finished = playhouse.cli('mcp', 'authenticate-wait', '--provider', 'opencode', '--name', 'oc-remote', '--task', mcpTask)
  expect(finished.signedIn).toBe(true)
  expect(statuses()['oc-remote']?.needsSignIn, 'The finished sign-in no longer needs one.').toBe(false)
  await openMcpPage(page)
  await expect(page.getByTestId('mcp-checking-status'), 'The page finishes checking.').toHaveCount(0, { timeout: 30_000 })
  await expect(openCodeBadge('oc-remote'), 'The signed-in server no longer has a sign-in badge.').toHaveCount(0)
  await attachElementScreenshot(page.getByTestId('skills-page'), RECOVERY, 'opencode-10-mcp-signed-in')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  await openTaskFromAnywhere(page, 'OpenCode recovery')
  const call = rawCLIWith(playhouse, {}, 'mcp', 'call', '--tool', 'mcp__docs__search', '--provider', 'opencode')
  expect(call.status, call.text).toBe(1)
  expect(call.response.error?.code).toBe('unavailable')
  writeInstalledPlugin(playhouse, 'oc-agent', AGENT_LISTENER, { placement: 'composerActions', presentation: 'headless', extra: { events: ['agent.finished'] } })
  playhouse.cli('agent', 'run', '--plugin', 'oc-agent', '--provider', 'opencode', '--prompt', 'Summarize the board.')
  let agentFinished: any
  expect(await until(() => {
    agentFinished = playhouse.cli('plugin', 'state', '--id', 'oc-agent')?.state?.finished
    return !!agentFinished
  }, 30_000, 250), 'The plugin hears its OpenCode agent finish.').toBe(true)
  expect(agentFinished?.status, JSON.stringify(agentFinished)).toBe('done')
  expect(agentFinished?.result).toBe('OpenCode fixture answered in build mode with fixture/fast.')
}

const RECOVERY = 'test_opencode_missing_session_and_unavailable_provider'

// case-contract: test_opencode_missing_session_and_unavailable_provider | When OpenCode no longer has a task's session after a daemon restart, the next turn starts a new OpenCode session seeded with Playhouse's own transcript of the conversation and the task keeps the new session ID. A prompt OpenCode can't run for want of a model provider fails with a message naming `opencode auth login`, an OpenCode release older than the minimum (OpenCode 1) is reported as too old, and a missing CLI reports OpenCode wasn't found. Providers list reports OpenCode with its product name, installed state and official OpenCode 2 curl installer. MCP status for OpenCode lists the servers OpenCode's server runs for the task from the folder's own opencode.json, with the one that needs a sign-in marked, and status for every provider includes them; signing in to that server starts OpenCode's own OAuth for its integration, returns its link, and waits for OpenCode to finish it, after which the server needs no sign-in. An out-of-turn MCP tool call is refused because OpenCode has no API for it. A plugin's background agent runs on OpenCode in a read-only session of its own that is removed when it ends, and its plugin hears its answer. An OpenCode subagent shows as a completed agent row whose history opens from its own child session. Usage reports OpenCode installed and signed out with no connected model provider, and once one is connected (as `opencode auth login`, which runs in Terminal, leaves it) a refresh shows it as OpenCode's account, with no plan. In the window the recovered answer appears after the earlier conversation, the failed turn shows its sign-in error, the MCP page marks the server that needs a sign-in with an OpenCode badge that is gone once it is signed in, the subagent row shows and opens its history, and the Agents info section shows an OpenCode block offering Log in until a model provider is connected, which then shows as its account.
test('test_opencode_missing_session_and_unavailable_provider', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-recovery')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode recovery', [playhouse.repository('primary')])
  await openTaskFromAnywhere(page, 'OpenCode recovery')
  await sendFromComposer(page, 'Remember the word lantern.')
  await waitForOpenCodeTurn(playhouse, page, executable, 'lantern')
  const lost: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
  expect(lost).toBeTruthy()
  const sessions = openCodeSessions(executable)
  delete sessions[lost]
  writeFileSync(executable + '.sessions.json', JSON.stringify(sessions))
  // The native case quits the app and kills the daemon, then relaunches.
  await app.close()
  await killDaemon(playhouse)
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await openTaskFromAnywhere(page, 'OpenCode recovery')
  await sendFromComposer(page, 'What word?')
  const recovered = await waitForOpenCodeTurn(playhouse, page, executable, 'What word?')
  expect(String(recovered.prompt ?? ''), 'The new session starts with the earlier conversation.').toContain('Remember the word lantern.')
  const replaced: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
  expect(replaced).toBeTruthy()
  expect(replaced).not.toBe(lost)
  expect(await until(() => transcriptContains(page, 'Remember the word lantern.'), 10_000)).toBe(true)
  expect(historyTexts(playhouse, taskID).filter(text => text.startsWith('OpenCode fixture answered')).length, 'The recovered answer follows the earlier one.').toBe(2)
  const recoveredHistory = playhouse.cli('conversation', 'history', taskID)
  const recoveredReply = [...(recoveredHistory.messages ?? [])].reverse().find((message: any) => message.role === 'assistant')
  expect(recoveredReply?.id).toBeTruthy()
  const recoveredAnswer = page.getByTestId(`assistant-message-${recoveredReply.id}`)
  const recoveringMessage = transcriptMessage(page, 'What word?')
  await expect(recoveredAnswer, 'The window shows the recovered answer.').toBeAttached({ timeout: 15_000 })
  await expect(recoveringMessage, 'The window shows the message that recovered it.').toBeAttached()
  expect(await scrollTranscriptUntilExists(page, recoveredAnswer)).toBe(true)
  const [answerBox, messageBox] = [await frame(recoveredAnswer), await frame(recoveringMessage)]
  expect(answerBox && messageBox, 'Both rows are laid out.').toBeTruthy()
  expect(answerBox!.y, 'The recovered answer follows the message that recovered it.').toBeGreaterThan(messageBox!.y)
  await attachScreenshot(page, RECOVERY, 'opencode-9-recovered-session')

  await sendFromComposer(page, '[[auth]] Try.')
  const authError = page.getByTestId('codex-chat-error')
  await expect(authError, 'The failed turn shows how to give OpenCode a model provider.').toContainText('opencode auth login', { timeout: 20_000 })
  await attachScreenshot(page, RECOVERY, 'opencode-10-auth-error')
  await attachElementScreenshot(authError, RECOVERY, 'opencode-10-auth-error-detail')
  await assertOpenCodeServerFeatures(playhouse, page, executable)
  // The refused sign-in turn may have returned its prompt to the composer; start from an empty one.
  await composer(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await sendFromComposer(page, '[[subagent]] Look around.')
  await waitForOpenCodeTurn(playhouse, page, executable, '[[subagent]]')
  await expect(transcriptMessage(page, "OpenCode fixture's explore agent reported back.")).toBeAttached({ timeout: 15_000 })
  expect(await expandActivityDetails(page), "The turn's work opens.").toBe(true)
  const subagentTurn = playhouse.cli('conversation', 'history', taskID)
  const agentActivity = (subagentTurn.activities ?? []).find((activity: any) => activity.agentPath === 'explore')
  expect(agentActivity, 'The explore agent is an activity.').toBeTruthy()
  const child: string = agentActivity.childThreadID
  expect(child).toBeTruthy()
  const parent: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
  expect(openCodeSessions(executable)[child]?.parentID, "The row stands for the subagent's child session.").toBe(parent)
  const agentRow = page.getByTestId(`codex-subagent-row-${child}`).first()
  await expect(agentRow, "OpenCode's explore agent shows under Agents used.").toBeAttached({ timeout: 10_000 })
  const agentLabel = await labelOf(agentRow)
  expect(agentLabel.startsWith('Explore'), `The row names the agent: ${agentLabel}`).toBe(true)
  expect(agentLabel, 'The finished agent shows as completed.').toBe('Explore finished working')
  await expect(page.getByText('Agents used', { exact: true }).first(), 'Finished agents are listed under Agents used.').toBeAttached()
  await attachElementScreenshot(agentRow, RECOVERY, 'opencode-10-subagent-row')
  // The row opens the subagent's own work, read from its child session.
  await agentRow.getByTestId('subagent-row-chevron').click()
  await expect(agentWindow(page), "The row's arrow opens the subagent panel.").toBeVisible({ timeout: 10_000 })
  await expect(agentWindow(page).locator('[data-testid^="assistant-message-"][aria-label="The README is at the repository root."]').first(),
    "The subagent panel loads its history from the child session and shows its answer.").toBeVisible({ timeout: 20_000 })
  await expect(agentWindow(page).getByText('Loading agent conversation…'), "The subagent panel finished loading.").toHaveCount(0)
  await expectReadOnlyAgentWindow(page)
  await expect(agentWindow(page)).toHaveAccessibleName(/Explore.* conversation/i)
  await attachScreenshot(page, RECOVERY, 'opencode-10-subagent-history')
  const subagent = playhouse.cli('conversation', 'subagent-history', taskID, '--activity', JSON.stringify(agentActivity))
  const subagentMessages: any[] = subagent.messages ?? []
  expect(subagentMessages[subagentMessages.length - 1]?.text).toBe('The README is at the repository root.')

  await closeAgentWindow(page)

  // Agents info, at the bottom of the board's sidebar, shows OpenCode with the model providers it
  // is connected to as its account. The usage it shows is also read as the paired CLI case reads it.
  await returnToBoard(page)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  const block = page.getByTestId('agents-info-opencode'), login = page.getByTestId('agents-info-login-opencode')
  await expect(block, 'The installed OpenCode has an Agents info block.').toBeVisible({ timeout: 40_000 })
  await expect(login, 'OpenCode with no connected model provider offers Log in.').toBeVisible({ timeout: 40_000 })
  await attachElementScreenshot(block, RECOVERY, 'opencode-11-agents-info-signed-out')
  const usage = () => Object.fromEntries((playhouse.cli('usage', 'get', '--refresh').providers ?? []).map((entry: any) => [entry.provider, entry]))
  const signedOut = usage().opencode
  expect(signedOut?.installed, 'Usage reports OpenCode installed.').toBe(true)
  expect(signedOut?.loggedIn, 'OpenCode with no connected model provider reads as signed out.').toBe(false)
  // Log in opens `opencode auth login` in Terminal, which the test can't drive; it connects a
  // model provider the way that login would leave it, and the open window follows the refresh.
  writeFileSync(executable + '.auth.json', JSON.stringify([{ integrationID: 'anthropic', type: 'api' }]))
  const signedIn = usage().opencode
  expect(signedIn?.loggedIn, 'A connected model provider signs OpenCode in.').toBe(true)
  expect(signedIn?.account, "A connected model provider shows as OpenCode's account.").toBe('anthropic')
  expect(signedIn?.plan ?? null, 'OpenCode reports no plan.').toBeNull()
  await expect.poll(async () => await login.count() === 0 && await block.getByTestId('agents-info-opencode-account').count() > 0 &&
    await labelOf(block.getByTestId('agents-info-opencode-account')) === 'anthropic', {
    timeout: 40_000, message: "A connected model provider shows as OpenCode's account."
  }).toBe(true)
  await attachElementScreenshot(block, RECOVERY, 'opencode-11-agents-info-connected')
  const providers: any[] = playhouse.cli('providers', 'list')
  const opencode = providers.find(entry => entry.provider === 'opencode')
  expect(opencode?.productName).toBe('OpenCode')
  expect(opencode?.isInstalled).toBe(true)
  expect(opencode?.installCommand).toBe('curl -fsSL https://opencode.ai/v2/install | bash')
  const missing = rawCLIWith(playhouse, { PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: 'none' }, 'conversation', 'send', taskID, '--message', 'Hello?')
  expect(missing.status, missing.text).toBe(1)
  expect(missing.text).toContain("OpenCode wasn't found")
  const old = installOpenCodeFixture(playhouse, 'opencode-fixture-ui-old')
  const tooOld = rawCLIWith(playhouse, { PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: old }, 'conversation', 'send', taskID, '--message', 'Hello?')
  expect(tooOld.status, tooOld.text).toBe(1)
  expect(tooOld.text.includes('too old for Playhouse') && tooOld.text.includes('2.4.0'), tooOld.text).toBe(true)
})

const SHARED = 'test_opencode_tasks_share_one_server_with_native_discovery'

// case-contract: test_opencode_tasks_share_one_server_with_native_discovery | Tasks on different repositories run on the one `opencode serve` every task shares, which Playhouse starts once with no skill, rule or MCP configuration of its own; a model catalog refresh, which the app runs at launch, racing the first turn uses that same server. Each task's turn sees only what OpenCode finds in its own working folder: that folder's committed .agents and .claude skills and the MCP servers of its own `opencode.json`, never the other task's, and OpenCode's MCP status for each task lists only its folder's servers. A global MCP server added in Playhouse writes no OpenCode configuration and starts no server. When the server process stops, the next turn starts one new server and continues the task's session, and the folder's skills and servers are there again with nothing for Playhouse to restore. In the window, the answers to the turns sent from the composer of each task, and after the server stopped, show in the conversation.
test('test_opencode_tasks_share_one_server_with_native_discovery', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-shared')
  const first = makeSkillRepository(playhouse, 'oc-shared-first', {
    '.agents/skills/oc-first-skill/SKILL.md': skillManifest('oc-first-skill', "The first repository's skill"),
    'opencode.json': '{"mcp": {"oc-first-mcp": {"type": "local", "command": ["node", "first.js"]}}}'
  })
  const second = makeSkillRepository(playhouse, 'oc-shared-second', {
    '.claude/skills/oc-second-skill/SKILL.md': skillManifest('oc-second-skill', "The second repository's skill"),
    'opencode.json': '{"mcp": {"oc-second-mcp": {"type": "remote", "url": "https://example.test/mcp"}}}'
  })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  // The window runs a model catalog refresh as its daemon starts (warmModelCatalogs), which races
  // the first turn on the same shared server.
  const firstID = createSkillsTask(playhouse, 'OpenCode shared first', [first], 'opencode')
  const secondID = createSkillsTask(playhouse, 'OpenCode shared second', [second], 'opencode')
  const answer = 'OpenCode fixture answered in build mode with fixture/fast.'
  await openTaskFromAnywhere(page, 'OpenCode shared first')
  await sendFromComposer(page, 'First repository.')
  const firstTurn = await waitForOpenCodeTurn(playhouse, page, executable, 'First repository.')
  await expect(transcriptMessage(page, answer), "The first task's answer shows.").toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, SHARED, 'opencode-13-first-task-turn')
  await openTaskFromAnywhere(page, 'OpenCode shared second')
  await sendFromComposer(page, 'Second repository.')
  const secondTurn = await waitForOpenCodeTurn(playhouse, page, executable, 'Second repository.')
  await expect(transcriptMessage(page, answer), "The second task's answer shows.").toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, SHARED, 'opencode-13-second-task-turn')
  expect(firstTurn.cwd, "Each session works in its own task's folder.").not.toBe(secondTurn.cwd)
  expect(firstTurn.skills).toEqual(['oc-first-skill'])
  expect(firstTurn.mcp).toEqual({ 'oc-first-mcp': { type: 'local', command: ['node', 'first.js'] } })
  expect(secondTurn.skills, "The second task sees its own folder's skills, not the first's.").toEqual(['oc-second-skill'])
  expect(secondTurn.mcp).toEqual({ 'oc-second-mcp': { type: 'remote', url: 'https://example.test/mcp' } })
  const launches = openCodeLaunches(executable)
  expect(launches.length, 'Both tasks run on one server.').toBe(1)
  expect(launches[0]?.configFile ?? null).toBeNull()
  expect(launches[0]?.inlineConfig ?? null).toBeNull()
  expect(openCodeManifests(playhouse).length).toBe(1)
  for (const [task, name] of [[firstID, 'oc-first-mcp'], [secondID, 'oc-second-mcp']]) {
    const report = playhouse.cli('mcp', 'status', '--task', task, '--provider', 'opencode')
    expect((report.opencode ?? []).map((entry: any) => entry.name), "OpenCode reports the task's own folder's servers.").toEqual([name])
  }

  // A global server added in Playhouse changes nothing on OpenCode.
  playhouse.cli('mcp', 'create', '--scope', 'global', '--name', 'oc-global-tool', '--command', 'node', '--arg', 'global.js')
  expect(existsSync(join(playhouse.dataDirectory, 'opencode-runs/shared-config')), 'Playhouse writes no OpenCode config.').toBe(false)
  await openTaskFromAnywhere(page, 'OpenCode shared first')
  await sendFromComposer(page, 'After the global change.')
  const changed = await waitForOpenCodeTurn(playhouse, page, executable, 'After the global change.')
  expect(changed.mcp?.['oc-global-tool']).toBeUndefined()
  expect(openCodeLaunches(executable).length, 'The change starts no server.').toBe(1)
  expect(await until(async () => await transcriptMessages(page, answer) >= 2, 15_000), 'The answer after the global change shows.').toBe(true)

  // The server process stops: the next turn starts one new server, with nothing to restore.
  const session: string = playhouse.cli('task', 'get', firstID).openCodeSessionID
  expect(session).toBeTruthy()
  const manifest = openCodeServerManifest(playhouse)
  const serverProcess = manifest?.process
  const pid = Number(serverProcess?.pid)
  expect(pid, 'The server manifest records its process.').toBeGreaterThan(0)
  process.kill(pid, 'SIGKILL')
  await expect.poll(() => processIsAlive(serverProcess), { timeout: 15_000, message: 'The OpenCode server process is gone.' }).toBe(false)
  await sendFromComposer(page, 'After the server stopped.')
  const after = await waitForOpenCodeTurn(playhouse, page, executable, 'After the server stopped.')
  expect(openCodeLaunches(executable).length, 'The next turn starts one new server.').toBe(2)
  expect(after.sessionId, "The task continues its OpenCode session on the new server.").toBe(session)
  expect(after.skills).toEqual(['oc-first-skill'])
  expect(after.mcp, "The folder's servers are there again with nothing restored.").toEqual(firstTurn.mcp)
  expect(await until(async () => await transcriptMessages(page, answer) >= 3, 15_000), 'The answer after the server stopped shows.').toBe(true)
  await attachScreenshot(page, SHARED, 'opencode-14-after-server-stopped')
})
