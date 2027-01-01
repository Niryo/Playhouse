import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import {
  alive, cliResponse, expectBoardCard, jsonLines, pluginState, pluginStateOrEmpty, serviceAgentPluginSource, serviceListenerPluginSource, sleep
} from './support/pluginServices'
import { openCodeTurns, useOpenCodeFixture } from './support/transcript-opencode'

/**
 * agent.run (PlayhouseUITests+Cases33/36): a plugin's non-persisted agent run in the daemon, on
 * Claude Code, a Codex ephemeral thread or an OpenCode session of its own, started from the
 * popover's Playhouse.agent.run or the CLI; only that plugin's background half hears
 * agent.finished, and its handler files the result on the board. The provider fixtures log each
 * run (`<executable>.agent-runs`, OpenCode's `.history`) and hold, fail or answer it on request.
 */

const schema = '{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}'
const code = (response: Record<string, any>) => response.error?.code as string | undefined
const finished = (playhouse: Playhouse) => pluginStateOrEmpty(playhouse, 'slack-dms').finished as Record<string, any> | undefined

/** The daemon's process ID from `status` (which starts one when none answers), or undefined while none can. */
function daemonPID(playhouse: Playhouse): number | undefined {
  const { status, response } = cliResponse(playhouse, ['status'])
  return status === 0 && typeof response.result?.processID === 'number' ? response.result.processID : undefined
}

async function openPopover(page: Page) {
  const entry = page.getByTestId('plugin-entry-slack-dms')
  await expect(entry, 'The popover plugin has its sidebar button.').toBeVisible({ timeout: 10_000 })
  await entry.click()
  const create = page.getByTestId('dm-create-U7')
  await expect(create).toBeVisible({ timeout: 10_000 })
  return { entry, create }
}

async function closePopover(page: Page) {
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('plugin-surface-slack-dms'), "Closing the popover doesn't stop the run.").toHaveCount(0, { timeout: 10_000 })
}

const CASE = 'test_plugin_agent_run_finishes_and_recovers'
// case-contract: test_plugin_agent_run_finishes_and_recovers | agent.run (CLI agent run, Playhouse.agent.run from the popover, which fills pluginID from props and passes its model, allowed tools, JSON schema and context) starts a non-persisted Claude Code run in the daemon with the given prompt, model, allowed tools and JSON schema and returns its runID at once; agent runs lists it as running, and nothing is heard while it runs. As many further runs held at once as the machine has CPUs, from another plugin, all start and are listed running, and the bridge still answers other requests at once while they run. When it ends, only that plugin's background half hears agent.finished with {runID, status, result, error, context}, never another plugin that listens for agent.finished: done with the schema's structured output as result, which the plugin's handler uses to create a board task, failed with Claude Code's error or after the run timeout, or cancelled after agent cancel (an unknown run is not_found); the run then leaves agent runs. A run cut off by its daemon dying, which it outlives, is reported failed with the error "interrupted" by the next daemon, with its context intact, and its orphaned Claude Code process is stopped; deleting a plugin stops its runs with no event. agent.run is refused for a plugin that doesn't list agent.finished or a missing prompt (invalid_argument), an unknown plugin (not_found) and a disabled plugin (unavailable). In the window, another plugin being enabled or disabled leaves an open popover running.
test('test_plugin_agent_run_finishes_and_recovers', async ({ playhouse }) => {
  test.setTimeout(600_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-agent')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  writeFileSync(executable + '.agent-output', JSON.stringify({ title: 'Reply to Dana', prompt: "Answer Dana's question.", nothingNew: false }))
  const hold = executable + '.agent-hold'
  writeInstalledPlugin(playhouse, 'slack-dms', serviceAgentPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Slack DMs', icon: 'bubble.left.and.bubble.right', extra: { events: ['agent.finished'] } })
  writeInstalledPlugin(playhouse, 'deaf-plugin', serviceAgentPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Deaf Plugin', icon: 'ear', extra: { events: ['app.focus'] } })
  writeInstalledPlugin(playhouse, 'listener-plugin', serviceListenerPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['agent.finished'] } })
  writeInstalledPlugin(playhouse, 'burst-plugin', serviceAgentPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Burst Plugin', icon: 'bolt', extra: { events: ['agent.finished'] } })
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')
  const agentRuns = () => playhouse.cli<{ runs: Record<string, any>[] }>('agent', 'runs').runs
  const runs = (): Record<string, any>[] => jsonLines(executable + '.agent-runs').filter(run => run && typeof run === 'object')
  const run = (plugin: string, user: string, kind = 'slack-task', extra: NodeJS.ProcessEnv = {}) => cliResponse(playhouse, ['agent', 'run', '--plugin', plugin,
    '--prompt', `Draft a task for ${user}.`, '--model', 'opus', '--allowed-tool', 'mcp__claude_ai_Slack__slack_read_channel', '--json-schema', schema,
    '--context', JSON.stringify({ kind, userId: user })], extra)
  const started = (plugin: string, user: string, kind?: string, extra?: NodeJS.ProcessEnv): string => {
    const { status, response } = run(plugin, user, kind, extra)
    expect(status, JSON.stringify(response)).toBe(0)
    return response.result.runID
  }
  const deaf = run('deaf-plugin', 'U1')
  expect(deaf.status).toBe(2)
  expect(code(deaf.response), 'A plugin must list agent.finished to run an agent.').toBe('invalid_argument')
  const unknown = run('no-such-plugin', 'U1')
  expect(unknown.status).toBe(3)
  expect(code(unknown.response)).toBe('not_found')
  const blank = cliResponse(playhouse, ['agent', 'run', '--plugin', 'slack-dms', '--prompt', '  '])
  expect(blank.status).toBe(2)
  expect(code(blank.response), 'A prompt is required.').toBe('invalid_argument')
  // The popover's Playhouse.agent.run fills its plugin id and passes every option.
  const pressed = playhouse.cli<{ hostCalls: Record<string, any>[] }>('plugin', 'render', '--plugin', 'slack-dms', '--event', 'dm-create-U7:onPress', '--mock', 'agent.run={"runID":"run-popover"}')
  const popoverCall = pressed.hostCalls.find(call => call.name === 'agent.run')?.arguments as Record<string, any>
  expect(popoverCall?.pluginID).toBe('slack-dms')
  expect(popoverCall?.model).toBe('opus')
  expect(popoverCall?.allowedTools).toEqual(['mcp__claude_ai_Slack__slack_read_channel', 'mcp__claude_ai_Slack__slack_read_thread'])
  expect(popoverCall?.context?.userId).toBe('U7')
  expect(popoverCall?.jsonSchema?.required).toEqual(['title', 'prompt', 'nothingNew'])
  playhouse.cli('plugin', 'state', '--id', 'slack-dms', '--key', 'jobs', '--value', 'null')
  playhouse.cli('plugin', 'disable', '--id', 'deaf-plugin')
  const disabled = run('deaf-plugin', 'U1')
  expect(disabled.status).toBe(1)
  expect(code(disabled.response), "A disabled plugin can't run an agent.").toBe('unavailable')

  // The popover's button starts the run; its background half creates the task when it ends.
  writeFileSync(hold, '')
  const { entry, create } = await openPopover(page)
  // Another plugin's button coming and going rebuilds the sidebar's entries under the open popover.
  const mounted = (await create.elementHandle())!
  const assertStaysOpen = async (state: string) =>
    expect(await mounted.evaluate(button => button.isConnected), `The open popover keeps running ${state}.`).toBe(true)
  await expect(el('plugin-entry-deaf-plugin'), 'The disabled plugin has no button.').toHaveCount(0, { timeout: 10_000 })
  await assertStaysOpen("once the disabled plugin's button is gone")
  playhouse.cli('plugin', 'enable', '--id', 'deaf-plugin')
  await expect(el('plugin-entry-deaf-plugin'), 'The enabled plugin has its button again.').toBeVisible({ timeout: 10_000 })
  await assertStaysOpen('when another plugin is enabled')
  playhouse.cli('plugin', 'disable', '--id', 'deaf-plugin')
  await expect(el('plugin-entry-deaf-plugin')).toHaveCount(0, { timeout: 10_000 })
  await assertStaysOpen('when another plugin is disabled')
  await create.click()
  const job = el('dm-job')
  await expect.poll(() => pluginText(job), { timeout: 15_000, message: 'agent.run answers at once with its runID.' }).toBe('running')
  const listed = agentRuns()
  expect(listed.length).toBe(1)
  expect(listed[0]?.running).toBe(true)
  expect(listed[0]?.context?.userId).toBe('U7')
  const runID = listed[0]?.runID as string
  expect(runID).toBeTruthy()
  await expect.poll(() => runs().length, { timeout: 15_000, message: 'The agent started.' }).toBeGreaterThan(0)
  expect(finished(playhouse), 'Nothing is heard while the agent runs.').toBeUndefined()
  expect(runs().at(-1)?.model).toBe('opus')
  expect(runs().at(-1)?.allowedTools).toBe('mcp__claude_ai_Slack__slack_read_channel,mcp__claude_ai_Slack__slack_read_thread')
  expect(runs().at(-1)?.persisted).toBe(false)
  await attachElementScreenshot(el('plugin-surface-slack-dms'), CASE, 'The popover started an agent run, which is still running')
  await closePopover(page)
  // As many more held runs as CPUs, from another plugin, leave the bridge answering at once.
  const burst = availableParallelism()
  // A kind its service ignores, so the burst leaves nothing on the board.
  for (let index = 0; index < burst; index++) started('burst-plugin', `B${index}`, 'burst')
  await expect.poll(() => runs().length, { timeout: 120_000, message: 'Every held run started.' }).toBe(1 + burst)
  const statusStarted = Date.now()
  playhouse.cli('status')
  expect(Date.now() - statusStarted, `The bridge answers at once while ${1 + burst} agent runs are held.`).toBeLessThan(10_000)
  const held = agentRuns()
  expect(held.length).toBe(1 + burst)
  expect(held.every(entry => entry.running === true), JSON.stringify(held)).toBe(true)
  rmSync(hold, { force: true })
  await expect.poll(() => finished(playhouse)?.status, { timeout: 30_000, message: "The plugin's service hears agent.finished." }).toBe('done')
  expect(finished(playhouse)?.runID).toBe(runID)
  expect(finished(playhouse)?.title).toBe('Reply to Dana')
  await expectBoardCard(playhouse, page, 'Reply to Dana', 'The service created the task from the structured result, and it is on the board.')
  await entry.click()
  const result = el('dm-finished')
  await expect.poll(async () => (await result.count()) ? pluginText(result) : '', { timeout: 10_000, message: 'The reopened popover shows the result.' }).toBe('done U7 Reply to Dana')
  expect(await pluginText(job)).toBe('no job')
  await attachScreenshot(page, CASE, 'The agent\'s result created a task, and the popover shows it')
  await page.keyboard.press('Escape')
  await expect.poll(() => agentRuns().length, { timeout: 60_000, message: 'Every run leaves agent runs once it ends.' }).toBe(0)

  // Failed, cancelled, and cut off with the daemon.
  writeFileSync(executable + '.agent-fail', '')
  const failedID = started('slack-dms', 'U8')
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(failedID)
  expect(finished(playhouse)?.status).toBe('failed')
  expect(finished(playhouse)?.error).toBe('The fixture agent failed on purpose.')
  expect(playhouse.tasks().some(task => task.title === 'Slack task failed for U8: The fixture agent failed on purpose.'), 'The service files the failed run on the board.').toBe(true)
  rmSync(executable + '.agent-fail', { force: true })
  writeFileSync(hold, '')
  const cancelledID = started('slack-dms', 'U9')
  const nope = cliResponse(playhouse, ['agent', 'cancel', '--plugin', 'slack-dms', '--run', 'agent-run-nope'])
  expect(nope.status).toBe(3)
  expect(code(nope.response)).toBe('not_found')
  playhouse.cli('agent', 'cancel', '--plugin', 'slack-dms', '--run', cancelledID)
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(cancelledID)
  expect(finished(playhouse)?.status).toBe('cancelled')
  // Past its timeout, a run is stopped and fails.
  const timedID = started('slack-dms', 'U12', 'slack-task', { PLAYHOUSE_E2E_PLUGIN_AGENT_TIMEOUT_SECONDS: '1' })
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000, message: 'The timed-out run is reported.' }).toBe(timedID)
  expect(finished(playhouse)?.status).toBe('failed')
  expect(finished(playhouse)?.error).toBe("The agent didn't finish within 1 seconds.")
  expect(pluginState(playhouse, 'listener-plugin').finished, "Another plugin listening for agent.finished never hears slack-dms's runs.").toBeUndefined()
  const interruptedID = started('slack-dms', 'U10')
  const pidOf = (user: string) => runs().find(entry => String(entry.prompt ?? '').includes(user))?.pid as number | undefined
  await expect.poll(() => pidOf('U10'), { timeout: 15_000, message: 'The U10 agent started.' }).toBeTruthy()
  const orphan = pidOf('U10')!
  const firstPID = daemonPID(playhouse)!
  const closed = app.waitForEvent('close')
  process.kill(firstPID, 'SIGKILL')
  expect(alive(orphan), 'The agent outlives its daemon.').toBe(true)
  await closed
  page = await (await playhouse.launch()).firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible()
  await expect.poll(() => daemonPID(playhouse) ?? firstPID, { timeout: 20_000, message: 'A fresh daemon takes over.' }).not.toBe(firstPID)
  // The new daemon checks the store on its first event or listing.
  agentRuns()
  const interruptedTitle = 'Slack task failed for U10: interrupted'
  const interruptedCard = await expectBoardCard(playhouse, page, interruptedTitle, 'The next daemon reports the cut-off run, with its context, and the board shows it.', 30_000)
  expect(agentRuns().some(entry => entry.runID === interruptedID), 'The cut-off run left the list.').toBe(false)
  await expect.poll(() => alive(orphan), { timeout: 10_000, message: 'The orphaned agent is stopped.' }).toBe(false)
  await attachElementScreenshot(interruptedCard, CASE, 'A run cut off with its daemon is reported as interrupted')

  // Deleting the plugin stops its runs, with no event.
  started('slack-dms', 'U11')
  await expect.poll(() => pidOf('U11'), { timeout: 15_000, message: 'The U11 agent started.' }).toBeTruthy()
  const last = pidOf('U11')!
  playhouse.cli('plugin', 'delete', '--id', 'slack-dms')
  expect(agentRuns().length).toBe(0)
  await expect.poll(() => alive(last), { timeout: 10_000, message: "The deleted plugin's agent is stopped." }).toBe(false)
  await sleep(1_000)
  expect(playhouse.tasks().some(task => task.title === 'Slack task cancelled for U11: The run was cancelled.'), 'A deleted plugin hears nothing of its stopped run.').toBe(false)
  rmSync(hold, { force: true })
})

const CODEX = 'test_plugin_agent_run_codex'
// case-contract: test_plugin_agent_run_codex | agent.run with provider codex (CLI agent run --provider codex, Playhouse.agent.run from the popover with the plugin's provider) starts one turn on an ephemeral, read-only Codex thread of the shared app-server with no approvals, the prompt, the model and the JSON schema as outputSchema, and returns its runID at once; agent runs lists it as a running Codex run, and its thread is released (thread/unsubscribe) when the turn ends. When it ends, only that plugin's background half hears agent.finished: done with the final message parsed as the schema's structured output, which the plugin's handler uses to create a board task, failed with Codex's error, when the message isn't JSON for the schema, or after the run timeout, or cancelled after agent cancel, which interrupts the turn. A run cut off by its daemon dying is reported failed with the error "interrupted" by the next daemon, which also interrupts the orphaned turn on the app-server that outlived it. With no Codex installed, agent.run with provider codex is unavailable.
test('test_plugin_agent_run_codex', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.codexFixture('ui-agent')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const output = executable + '.agent-output'
  const answer = JSON.stringify({ title: 'Reply to Omri', prompt: "Answer Omri's question.", nothingNew: false })
  writeFileSync(output, answer)
  const hold = executable + '.agent-hold'
  writeInstalledPlugin(playhouse, 'slack-dms', serviceAgentPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Slack DMs', icon: 'bubble.left.and.bubble.right', extra: { events: ['agent.finished'] } })
  writeInstalledPlugin(playhouse, 'listener-plugin', serviceListenerPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['agent.finished'] } })
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')
  const runs = (): Record<string, any>[] => jsonLines(executable + '.agent-runs').filter(run => run && typeof run === 'object')
  const interrupts = () => {
    try { return readFileSync(executable + '.methods', 'utf8').split('\n').filter(line => line === 'turn/interrupt').length } catch { return 0 }
  }
  const run = (user: string, extra: NodeJS.ProcessEnv = {}): string => {
    const { status, response } = cliResponse(playhouse, ['agent', 'run', '--plugin', 'slack-dms', '--provider', 'codex', '--prompt', `Draft a task for ${user}.`,
      '--model', 'gpt-5.5', '--json-schema', schema, '--context', JSON.stringify({ kind: 'slack-task', userId: user })], extra)
    expect(status, JSON.stringify(response)).toBe(0)
    return response.result.runID
  }

  // The popover's button runs the agent on the plugin's provider; its background half creates the task.
  playhouse.cli('plugin', 'state', '--id', 'slack-dms', '--key', 'provider', '--value', '"codex"')
  writeFileSync(hold, '')
  const { entry, create } = await openPopover(page)
  await create.click()
  const job = el('dm-job')
  await expect.poll(() => pluginText(job), { timeout: 15_000, message: 'agent.run answers at once with its runID.' }).toBe('running')
  const listed = playhouse.cli<{ runs: Record<string, any>[] }>('agent', 'runs').runs
  expect(listed[0]?.provider).toBe('codex')
  expect(listed[0]?.running).toBe(true)
  const runID = listed[0]?.runID as string
  expect(runID).toBeTruthy()
  await expect.poll(() => runs().length, { timeout: 15_000, message: 'The Codex turn started.' }).toBeGreaterThan(0)
  expect(runs().at(-1)?.model).toBe('gpt-5.5')
  expect(runs().at(-1)?.sandbox).toBe('readOnly')
  expect(runs().at(-1)?.approvalPolicy).toBe('never')
  expect(runs().at(-1)?.outputSchema?.required).toEqual(['title', 'prompt', 'nothingNew'])
  expect(String(runs().at(-1)?.threadId ?? '').startsWith('ephemeral-'), 'The run has an ephemeral thread of its own.').toBe(true)
  expect(finished(playhouse), 'Nothing is heard while the agent runs.').toBeUndefined()
  await attachElementScreenshot(el('plugin-surface-slack-dms'), CODEX, 'The popover started a Codex agent run, which is still running')
  await closePopover(page)
  rmSync(hold, { force: true })
  await expect.poll(() => finished(playhouse)?.status, { timeout: 30_000, message: "The plugin's service hears agent.finished." }).toBe('done')
  expect(finished(playhouse)?.runID).toBe(runID)
  expect(finished(playhouse)?.title).toBe('Reply to Omri')
  await expectBoardCard(playhouse, page, 'Reply to Omri', 'The new task is on the board.')
  const runThread = runs()[0]?.threadId as string
  await expect.poll(() => jsonLines(executable + '.unsubscribed').some(line => line?.threadId === runThread), { timeout: 15_000, message: "The finished run's thread is released." }).toBe(true)
  await entry.click()
  const result = el('dm-finished')
  await expect.poll(async () => (await result.count()) ? pluginText(result) : '', { timeout: 10_000, message: 'The reopened popover shows the result.' }).toBe('done U7 Reply to Omri')
  await attachScreenshot(page, CODEX, "The Codex agent's result created a task, and the popover shows it")
  await page.keyboard.press('Escape')

  // Failed, unparsable, cancelled and timed out.
  writeFileSync(executable + '.agent-fail', '')
  const failedID = run('U8')
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(failedID)
  expect(finished(playhouse)?.status).toBe('failed')
  expect(finished(playhouse)?.error).toBe('The fixture agent failed on purpose.')
  rmSync(executable + '.agent-fail', { force: true })
  writeFileSync(output, 'not json')
  const unparsedID = run('U9')
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(unparsedID)
  expect(finished(playhouse)?.status).toBe('failed')
  expect(finished(playhouse)?.error).toBe('Codex returned no structured output for the JSON schema.')
  writeFileSync(output, answer)
  writeFileSync(hold, '')
  let before = interrupts()
  const cancelledID = run('U10')
  playhouse.cli('agent', 'cancel', '--plugin', 'slack-dms', '--run', cancelledID)
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(cancelledID)
  expect(finished(playhouse)?.status).toBe('cancelled')
  expect(interrupts(), 'Cancelling interrupts the Codex turn.').toBeGreaterThan(before)
  const timedID = run('U11', { PLAYHOUSE_E2E_PLUGIN_AGENT_TIMEOUT_SECONDS: '1' })
  await expect.poll(() => finished(playhouse)?.runID, { timeout: 30_000 }).toBe(timedID)
  expect(finished(playhouse)?.status).toBe('failed')
  expect(finished(playhouse)?.error).toBe("The agent didn't finish within 1 seconds.")
  expect(pluginState(playhouse, 'listener-plugin').finished, "Another plugin never hears slack-dms's runs.").toBeUndefined()

  // Cut off with its daemon; the app-server outlives it, and the next daemon interrupts the orphaned turn.
  before = interrupts()
  run('U12')
  await expect.poll(() => runs().some(entry => String(entry.prompt ?? '').includes('U12')), { timeout: 15_000, message: 'The U12 turn started.' }).toBe(true)
  const firstPID = daemonPID(playhouse)!
  const closed = app.waitForEvent('close')
  process.kill(firstPID, 'SIGKILL')
  await closed
  page = await (await playhouse.launch()).firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible()
  await expect.poll(() => daemonPID(playhouse) ?? firstPID, { timeout: 20_000, message: 'A fresh daemon takes over.' }).not.toBe(firstPID)
  playhouse.cli('agent', 'runs')
  const interruptedTitle = 'Slack task failed for U12: interrupted'
  const interruptedCard = await expectBoardCard(playhouse, page, interruptedTitle, 'The next daemon reports the cut-off run, and the board shows it.', 30_000)
  await expect.poll(interrupts, { timeout: 15_000, message: 'The next daemon interrupts the orphaned Codex turn.' }).toBeGreaterThan(before)
  await attachElementScreenshot(interruptedCard, CODEX, 'A Codex run cut off with its daemon is reported as interrupted')
  const missing = cliResponse(playhouse, ['agent', 'run', '--plugin', 'slack-dms', '--provider', 'codex', '--prompt', 'Go.'], { PLAYHOUSE_E2E_CODEX_EXECUTABLE: 'none' })
  expect(missing.status).toBe(1)
  expect(code(missing.response)).toBe('unavailable')
  rmSync(hold, { force: true })
})

const OPENCODE = 'test_plugin_agent_run_opencode_json_schema'
// case-contract: test_plugin_agent_run_opencode_json_schema | agent.run with provider opencode and a JSON schema (CLI agent run --provider opencode --json-schema, Playhouse.agent.run from the popover with the plugin's provider) sends the plugin's prompt with the schema and an instruction to answer with only matching JSON to a read-only OpenCode session of its own. An answer whose JSON matches the schema, inside a Markdown code block or not, is the run's structured result, which the plugin's handler uses to create a board task. An answer that isn't JSON or doesn't match is asked for once more in the same session, naming what was wrong, and a matching second answer is the result; a second mismatch fails the run with an error saying OpenCode's answer didn't match the JSON schema and why, which the plugin files on the board. Each run's session is removed when it ends. In the window the popover's run on OpenCode creates the task from the corrected answer and shows its result, and a run that never matched shows on the board as a failed task.
test('test_plugin_agent_run_opencode_json_schema', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-json')
  const answers = executable + '.json-answers'
  const corrected = '```json\n' + '{"title": "Reply to Omri", "prompt": "Answer Omri\'s question.", "nothingNew": false}' + '\n```'
  writeFileSync(answers, JSON.stringify(["I'll draft the task for Dana.", corrected]))
  writeInstalledPlugin(playhouse, 'slack-dms', serviceAgentPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Slack DMs', icon: 'bubble.left.and.bubble.right', extra: { events: ['agent.finished'] } })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')
  playhouse.cli('plugin', 'state', '--id', 'slack-dms', '--key', 'provider', '--value', '"opencode"')
  const liveSessions = (): Set<string> => {
    try { return new Set(Object.keys(JSON.parse(readFileSync(executable + '.sessions.json', 'utf8')))) } catch { return new Set() }
  }

  // The popover runs the agent on OpenCode; its first answer isn't JSON, so it is asked again.
  const { entry, create } = await openPopover(page)
  await create.click()
  await expect.poll(() => finished(playhouse)?.status, { timeout: 30_000, message: 'The plugin hears the OpenCode agent finish.' }).toBe('done')
  expect(finished(playhouse)?.title).toBe('Reply to Omri')
  const turns = openCodeTurns(executable)
  expect(turns.length, "The answer that wasn't JSON is asked for once more.").toBe(2)
  const first = String(turns[0]?.prompt ?? '')
  expect(first.startsWith('Read the DMs of U7 and draft a task.\n\nAnswer with only a JSON value that matches this JSON Schema'), first).toBe(true)
  expect(first, "The prompt carries the plugin's schema.").toContain('"nothingNew"')
  expect(turns[0]?.sessionId, 'The correction goes to the same session.').toBe(turns.at(-1)?.sessionId)
  expect(String(turns.at(-1)?.prompt ?? '').startsWith("Your answer didn't match the JSON Schema: the answer isn't JSON."), String(turns.at(-1)?.prompt)).toBe(true)
  expect(turns.at(-1)?.model).toBe('fixture/fast')
  expect((turns[0]?.permissions ?? []).some((rule: Record<string, string>) => rule.action === 'edit' && rule.resource === '*' && rule.effect === 'deny'),
    "The run's session is read-only.").toBe(true)
  expect(liveSessions().has(String(turns[0]?.sessionId ?? '')), "The run's session is removed when it ends.").toBe(false)
  const replyCard = await expectBoardCard(playhouse, page, 'Reply to Omri', 'The task from the corrected answer is on the board.')
  const result = el('dm-finished')
  await expect.poll(() => pluginText(result), { timeout: 10_000, message: 'The popover shows the result.' }).toBe('done U7 Reply to Omri')
  await attachElementScreenshot(el('plugin-surface-slack-dms'), OPENCODE, "The OpenCode agent's corrected answer created a task")
  await page.keyboard.press('Escape')
  await attachElementScreenshot(replyCard, OPENCODE, "The task from the OpenCode agent's structured answer")

  // Two answers that don't match fail the run, and the plugin files it on the board.
  writeFileSync(answers, JSON.stringify(['{"title": "Only a title"}', '{"title": "Still", "prompt": "No flag."}']))
  playhouse.cli('plugin', 'state', '--id', 'slack-dms', '--key', 'finished', '--value', 'null')
  await entry.click()
  await expect(create).toBeVisible({ timeout: 10_000 })
  await create.click()
  await expect.poll(() => finished(playhouse)?.status, { timeout: 30_000, message: 'The run fails after a second mismatch.' }).toBe('failed')
  const reason = 'OpenCode\'s answer didn\'t match the JSON schema: $ is missing the required property "nothingNew".'
  expect(finished(playhouse)?.error).toBe(reason)
  await page.keyboard.press('Escape')
  const failedTitle = `Slack task failed for U7: ${reason}`
  const failedCard = await expectBoardCard(playhouse, page, failedTitle, 'The failed run is on the board.')
  await attachElementScreenshot(failedCard, OPENCODE, 'An OpenCode run that never matched the schema is filed as failed')
  expect(openCodeTurns(executable).length).toBe(4)
  const sessions = liveSessions()
  expect(openCodeTurns(executable).every(turn => !sessions.has(String(turn.sessionId))), 'Every run\'s session is removed.').toBe(true)
})
