import type { Locator, Page } from '@playwright/test'
import { rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { decodePNG, pixel } from './support/pixels'
import { captureDirectory, expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, transcriptMessage } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'
import { waitForFile } from './support/transcript-tools'
import { taskRecord } from './support/transcript-turns'

/**
 * The composer's Optimized context toggle (Electron 09): an optimized follow-up starts a fresh,
 * seeded Claude session or Codex thread, a steer joins the running turn while queued follow-ups
 * each get a fresh session, and the mode is one setting shared by every board task. Ports of
 * PlayhouseUITests+Cases34's optimized context cases, with the same fixtures by executable name
 * and the same fixture-history and CLI/XPC checks.
 */

const OPTIMIZED = 'conversation-optimized-context-button'
const PLAN = 'conversation-plan-button'
const GOAL = 'conversation-goal-button'
const HANDOFF = '<playhouse-handoff-context>'

const el = (page: Page | Locator, id: string) => page.getByTestId(id)
const composer = (page: Page) => page.getByTestId('message-composer')

/** isModeOn: the Plan, Optimized context or Goal toggle reports itself on. */
const isModeOn = async (page: Page, id: string) => (await el(page, id).getAttribute('data-accessibility-value')) === 'On'

/** setPlanMode: the Plan button turns plan mode on or off. */
async function setPlanMode(page: Page, on: boolean) {
  const plan = el(page, PLAN)
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  if ((await isModeOn(page, PLAN)) !== on) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', on ? 'On' : 'Off', { timeout: 5_000 })
}

/** isOrangePixel (PlayhouseUITestSupport03): a mode button's highlight and icon. */
const isOrange = ([r, g, b]: number[]) => r / 255 > 0.45 && r / 255 > g / 255 + 0.08 && g / 255 > b / 255 + 0.08

/** modeHighlightPixels: orange pixels in a mode button. */
async function modeHighlightPixels(page: Page, id: string): Promise<number> {
  const bitmap = decodePNG(await el(page, id).screenshot({ scale: 'css', animations: 'disabled' }))
  let count = 0
  for (let y = 0; y < bitmap.height; y++) for (let x = 0; x < bitmap.width; x++) if (isOrange(pixel(bitmap, x, y))) count++
  return count
}

async function box(locator: Locator) {
  const frame = await locator.boundingBox()
  expect(frame, 'The element should have a frame.').toBeTruthy()
  return frame!
}

/** attachRegionScreenshot / attachScreenshot(named:around:): the window cropped to the elements' union, with a margin. */
async function attachRegionScreenshot(page: Page, locators: Locator[], caseID: string, name: string) {
  const frames = (await Promise.all(locators.map(locator => locator.boundingBox()))).filter(frame => !!frame)
  expect(frames.length, `The elements for ${name} are on screen.`).toBeGreaterThan(0)
  const margin = 12
  const x = Math.max(0, Math.min(...frames.map(frame => frame.x)) - margin)
  const y = Math.max(0, Math.min(...frames.map(frame => frame.y)) - margin)
  const width = Math.max(...frames.map(frame => frame.x + frame.width)) + margin - x
  const height = Math.max(...frames.map(frame => frame.y + frame.height)) + margin - y
  await page.screenshot({ path: join(captureDirectory(caseID), `${name}.png`), clip: { x, y, width, height }, animations: 'disabled' })
}

/** optimizedContextMode: the task's mode as conversation context-mode reports it. */
function contextMode(playhouse: Playhouse, taskID: string): string | undefined {
  try { return playhouse.cli('conversation', 'context-mode', taskID)?.mode } catch { return undefined }
}

const queueList = (playhouse: Playhouse, taskID: string): Record<string, any>[] => {
  try { return playhouse.cli<Record<string, any>[]>('conversation', 'queue-list', taskID) ?? [] } catch { return [] }
}

/** optimizedClaudeTurns: the Claude fixture's recorded turns, without the title requests. */
const claudeTurns = (executable: string): Record<string, any>[] =>
  ((fixtureHistory(executable).turns ?? []) as Record<string, any>[]).filter(turn => !String(turn.userText ?? '').startsWith('Write a concise task title'))

/** optimizedClaudeTurn: the last Claude turn whose prompt ends with `message`. */
function claudeTurn(executable: string, message: string): Record<string, any> {
  const turn = claudeTurns(executable).filter(candidate => String(candidate.userText ?? '').endsWith(message)).at(-1)
  expect(turn, `The Claude fixture never received a turn ending with ${message}.`).toBeTruthy()
  return turn!
}

/** optimizedInstructions: the turn's --append-system-prompt argument. */
function instructions(turn: Record<string, any>): string {
  const args: string[] = turn.arguments ?? []
  const index = args.indexOf('--append-system-prompt')
  return index >= 0 && index + 1 < args.length ? args[index + 1] : ''
}

/** waitForOptimizedTurn: the provider received the turn and the task settled after it (its nudge included). */
async function waitForClaudeTurn(playhouse: Playhouse, page: Page, executable: string, message: string, taskID: string) {
  await expect.poll(async () => claudeTurns(executable).some(turn => String(turn.userText ?? '').endsWith(message))
    && taskRecord(playhouse, taskID).status !== 'In Progress'
    && await page.getByTestId('pause-response-button').count() === 0, { timeout: 45_000, message: `The turn for ${message} should finish.` }).toBe(true)
}

/** createOptimizedTask: a task with the primary repository and the provider, shown on the board. */
async function createOptimizedTask(playhouse: Playhouse, page: Page, title: string, provider: 'claude' | 'codex'): Promise<string> {
  const created = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'), '--provider', provider)
  await expect(card(page, title), `The board shows ${title}.`).toBeVisible({ timeout: 10_000 })
  expect(created.id).toBeTruthy()
  return created.id
}

/** sendOptimizedComposerMessage: types into the composer and clicks Send. */
async function sendComposerMessage(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await composer(page).click()
  await page.keyboard.type(text)
  await page.getByTestId('send-message-button').click()
}

/** revealOptimizedTranscriptMessage: scrolls the virtualized transcript until the user message shows. */
const revealMessage = (page: Page, text: string) => scrollTranscriptUntilExists(page, transcriptMessage(page, text))

const counted = (value: unknown, noun: string) => {
  const number = typeof value === 'number' ? value : -1
  return `${number} ${noun}${number === 1 ? '' : 's'}`
}

async function launch(playhouse: Playhouse) {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

// MARK: Claude

const CLAUDE = 'test_claude_optimized_follow_up_starts_fresh_seeded_session'

// case-contract: test_claude_optimized_follow_up_starts_fresh_seeded_session | Code mode launches Claude with full access and no approval prompts. With optimized context on, a Claude task's follow-up starts a brand-new Claude session (launched with --session-id, never --resume) that becomes the task's session, while the first message, sent in Plan mode, started the conversation's original session. The fresh session's prompt begins with a Playhouse optimized context block, not part of the user's message, that maps the whole conversation by position (each turn's user message, agent message and tool-call counts, plan or final answer position), lists every message the user wrote in order with its position, leaves out the plan's text (the outline only gives its position), states the conversation's total messages, tool calls and turns, and ends with the user's new message; a later follow-up rotates again, lists both earlier user messages and the latest final answer but still not the plan, and never repeats the agent's commentary. Its system prompt says the task uses optimized context, that the block is a summary, and points the agent at conversation read and conversation outline. Playhouse's own outcome nudges keep the session they nudge. With the mode back on full, the next follow-up resumes the latest session without a context block. Every turn stays in the visible transcript, and the plan turn is still recorded as a plan in conversation outline.
test('test_claude_optimized_follow_up_starts_fresh_seeded_session', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-optimized-follow-up')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await launch(playhouse)
  const title = 'Optimized Claude follow-up'
  const taskID = await createOptimizedTask(playhouse, page, title, 'claude')
  await openTask(page, title)

  const optimizedButton = el(page, OPTIMIZED)
  await expect(optimizedButton, "A task's composer shows the Optimized context button.").toBeVisible({ timeout: 10_000 })
  const planFrame = await box(el(page, PLAN)), optimizedFrame = await box(optimizedButton)
  expect(planFrame.x + planFrame.width, 'The Optimized context button sits right after the Plan button.').toBeLessThanOrEqual(optimizedFrame.x + 1)
  expect(optimizedFrame.x - (planFrame.x + planFrame.width), 'The Optimized context button sits next to the Plan button.').toBeLessThan(30)
  expect(await isModeOn(page, OPTIMIZED), 'A task starts on full context.').toBe(false)
  expect(await modeHighlightPixels(page, OPTIMIZED), 'The button has no orange highlight while off.').toBeLessThan(5)

  const firstMessage = 'Inspect the readme and plan the change.'
  await setPlanMode(page, true)
  await sendComposerMessage(page, firstMessage)
  await waitForClaudeTurn(playhouse, page, executable, firstMessage, taskID)
  await expect(transcriptMessage(page, firstMessage)).toBeAttached({ timeout: 10_000 })
  const first = claudeTurn(executable, firstMessage)
  expect(first.arguments).not.toContain('--dangerously-skip-permissions')
  const originalSession: string = taskRecord(playhouse, taskID).claudeSessionID
  expect(originalSession).toBeTruthy()
  expect(first.sessionID).toBe(originalSession)
  expect(instructions(first)).not.toContain('This task uses optimized context')
  await setPlanMode(page, false)

  await optimizedButton.click()
  await expect(optimizedButton, 'Clicking the button turns optimized context on.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000, message: 'The task saves optimized context.' }).toBe('optimized')
  expect(await isModeOn(page, PLAN), 'Optimized context does not turn Plan mode on.').toBe(false)
  await expect.poll(() => modeHighlightPixels(page, OPTIMIZED), { timeout: 3_000, message: 'The button is highlighted orange while on.' }).toBeGreaterThan(20)
  await attachRegionScreenshot(page, [el(page, 'composer-attach-button'), optimizedButton], CLAUDE, 'Composer close-up: Optimized context on, next to Plan')
  await attachElementScreenshot(optimizedButton, CLAUDE, 'The Optimized context button while on')

  const secondMessage = 'Second request: keep the summary short.'
  await sendComposerMessage(page, secondMessage)
  await waitForClaudeTurn(playhouse, page, executable, secondMessage, taskID)
  const second = claudeTurn(executable, secondMessage)
  const secondSession: string = taskRecord(playhouse, taskID).claudeSessionID
  expect(secondSession).toBeTruthy()
  expect(secondSession, 'An optimized follow-up starts a session of its own.').not.toBe(originalSession)
  expect(second.arguments).toContain('--dangerously-skip-permissions')
  expect(second.sessionID).toBe(secondSession)
  expect(second.resumed, 'An optimized follow-up launches with --session-id, never --resume.').toBe(false)
  const prompt: string = second.userText
  expect(typeof prompt).toBe('string')
  expect(prompt.startsWith(HANDOFF)).toBe(true)
  expect(prompt).toContain("Playhouse optimized context, not part of the user's message.")
  expect(prompt).toContain(`Read anything else of task ${taskID.toUpperCase()} with conversation read`)
  expect(prompt, 'The seed points at help for the command\'s options instead of copying them.').toContain('run help conversation --for task for its options')
  expect(prompt, "The seed lists the user's messages with their positions.").toContain(`@1: ${firstMessage}`)
  expect(prompt).toContain('- Turn 1 (Plan mode): user @1; 1 agent message, 1 tool call; plan @3; ends @3')
  expect(prompt, 'The plan is not seeded; the outline gives its position.').not.toContain('Inspection done: the workspace is ready.')
  expect(prompt).not.toContain('The latest plan')
  expect(prompt, "The agent's commentary is read on demand, not seeded.").not.toContain("I'll inspect the workspace first.")
  expect(prompt.endsWith(`</playhouse-handoff-context>\n\n${secondMessage}`)).toBe(true)
  const secondInstructions = instructions(second)
  expect(secondInstructions).toContain('This task uses optimized context.')
  expect(secondInstructions).toContain('It is a summary, not the whole conversation')
  expect(secondInstructions).toContain(' conversation read ')
  expect(secondInstructions).toContain(' conversation outline ')
  const nudges = claudeTurns(executable).filter(turn => String(turn.userText ?? '').toLowerCase().includes('playhouse internal outcome nudge:'))
  expect(nudges.length, "Turns that report no outcome get Playhouse's nudge.").toBeGreaterThan(0)
  for (const nudge of nudges) {
    expect(nudge.resumed, 'A Playhouse nudge resumes the session it nudges.').toBe(true)
    expect([originalSession, secondSession]).toContain(nudge.sessionID ?? '')
  }

  const thirdMessage = 'Third request: list the next steps.'
  const beforeThird = playhouse.cli('conversation', 'outline', taskID)
  await sendComposerMessage(page, thirdMessage)
  await waitForClaudeTurn(playhouse, page, executable, thirdMessage, taskID)
  const third = claudeTurn(executable, thirdMessage)
  const thirdSession: string = taskRecord(playhouse, taskID).claudeSessionID
  expect(thirdSession).toBeTruthy()
  expect([originalSession, secondSession], 'Every optimized follow-up rotates the session.').not.toContain(thirdSession)
  const outline = playhouse.cli('conversation', 'outline', taskID)
  const outlineTurns: Record<string, any>[] = outline.turns ?? []
  const secondPositions: string[] | undefined = outlineTurns.find(turn => turn.startedBy === 'user' && (turn.turn ?? 0) > 1)?.userPositions
  expect(secondPositions).toBeTruthy()
  const secondPosition = secondPositions![0] ?? ''
  const thirdPrompt: string = third.userText
  expect(typeof thirdPrompt).toBe('string')
  expect(thirdPrompt).toContain(`@1: ${firstMessage}`)
  expect(thirdPrompt).toContain(`@${secondPosition}: ${secondMessage}`)
  expect(thirdPrompt, 'Later follow-ups never carry the plan either.').not.toContain('Inspection done: the workspace is ready.')
  expect(thirdPrompt).toContain('The latest final answer (@')
  expect(thirdPrompt, "The seed states the conversation's total messages, tool calls and turns.").toContain(
    `Conversation outline: ${counted(beforeThird.totalMessages, 'message')} and ${counted(beforeThird.totalToolCalls, 'tool call')} in ${counted(beforeThird.totalTurns, 'turn')}.`)
  expect(outlineTurns[0]?.plan, 'The Plan mode turn stays recorded as a plan.').toBe(true)
  expect(outlineTurns.filter(turn => turn.freshSession === true).length).toBe(2)

  await optimizedButton.click()
  await expect(optimizedButton, 'Clicking again turns optimized context off.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
  await expect.poll(() => modeHighlightPixels(page, OPTIMIZED), { timeout: 3_000, message: 'The button loses its highlight when turned off.' }).toBeLessThan(5)
  await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000 }).toBe('full')
  const fourthMessage = 'Fourth request: wrap up.'
  await sendComposerMessage(page, fourthMessage)
  await waitForClaudeTurn(playhouse, page, executable, fourthMessage, taskID)
  const fourth = claudeTurn(executable, fourthMessage)
  expect(fourth.arguments).toContain('--dangerously-skip-permissions')
  expect(fourth.resumed, 'Back on full context, a follow-up resumes the latest session.').toBe(true)
  expect(fourth.sessionID).toBe(thirdSession)
  expect(String(fourth.userText ?? '')).not.toContain(HANDOFF)

  for (const message of [firstMessage, secondMessage, thirdMessage, fourthMessage]) {
    expect(await revealMessage(page, message), `Rotating sessions never hides a turn from the transcript: ${message}`).toBe(true)
  }
  await expect(page.getByRole('group', { name: HANDOFF }), 'The transcript shows what the user typed, not the seed.').toHaveCount(0)
  await attachScreenshot(page, CLAUDE, 'Claude optimized context: every follow-up stays in the transcript')
})

// MARK: Codex

const CODEX = 'test_codex_optimized_follow_up_starts_fresh_seeded_session'

// case-contract: test_codex_optimized_follow_up_starts_fresh_seeded_session | Code mode launches Codex with full access and no approval prompts. With optimized context on, a Codex task's follow-up starts a new Codex thread with thread/start instead of resuming the old one with thread/resume, runs its turn/start on that new thread, and the task's Codex thread ID follows it. The new thread's developer instructions carry the optimized-context guidance, and the turn's input begins with the Playhouse optimized context block listing the earlier user messages and the Plan mode turn's plan by position only, without the plan's text, followed by the user's new message; the Plan mode turn's commentary, command and plan are numbered as for Claude, so conversation read at 2.1 returns the command. While a Codex goal is set, a follow-up keeps the goal's thread with no context block and no thread/start, and once the goal is cleared the next follow-up rotates again. A follow-up sent with the mode back on full resumes the latest thread with thread/resume and no context block. With the mode on again, switching the task to Claude gives Claude's first session the optimized seed, listing the messages Codex answered, instead of the full provider-switch handoff.
test('test_codex_optimized_follow_up_starts_fresh_seeded_session', async ({ playhouse }) => {
  // Seven turns across a goal, both context modes and a switch to Claude, each with its outcome nudge.
  test.setTimeout(480_000)
  const executable = playhouse.codexFixture('optimized-goal-fresh-threads-unique-turns-success')
  const claudeExecutable = playhouse.claudeFixture('claude-fixture-ui-optimized-after-switch')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claudeExecutable
  const { page } = await launch(playhouse)
  const title = 'Optimized Codex follow-up'
  const taskID = await createOptimizedTask(playhouse, page, title, 'codex')
  await openTask(page, title)
  const history = () => fixtureHistory(executable)
  const turns = (): Record<string, any>[] => history().turns ?? []
  const threadStarts = (): Record<string, any>[] | undefined => history().threadStarts
  const turn = (message: string) => {
    const found = turns().filter(candidate => String(candidate.userMessage ?? '').endsWith(message)).at(-1)
    expect(found, `The Codex fixture never received a turn ending with ${message}.`).toBeTruthy()
    return found!
  }
  const waitForTurn = (message: string) => expect.poll(() => turns().some(candidate => String(candidate.userMessage ?? '').endsWith(message))
    && taskRecord(playhouse, taskID).status !== 'In Progress', { timeout: 30_000, message: `The Codex turn for ${message} should finish.` }).toBe(true)

  const optimizedButton = el(page, OPTIMIZED)
  const planButton = el(page, PLAN)
  const goalButton = el(page, GOAL)
  await expect(optimizedButton).toBeVisible({ timeout: 10_000 })
  await expect(goalButton).toBeVisible({ timeout: 10_000 })
  const planFrame = await box(planButton), optimizedFrame = await box(optimizedButton), goalFrame = await box(goalButton)
  expect(planFrame.x + planFrame.width, 'Optimized context sits right after Plan.').toBeLessThanOrEqual(optimizedFrame.x + 1)
  expect(optimizedFrame.x + optimizedFrame.width, 'Goal follows Optimized context.').toBeLessThanOrEqual(goalFrame.x + 1)

  const firstMessage = 'Draft the rollout plan. Run one command first.'
  await setPlanMode(page, true)
  await sendComposerMessage(page, firstMessage)
  await waitForTurn(firstMessage)
  const originalThread: string = taskRecord(playhouse, taskID).codexThreadID
  expect(originalThread).toBeTruthy()
  expect(turn(firstMessage).turnThreadID).toBe(originalThread)
  const fullAccess = { sandboxPolicy: { type: 'dangerFullAccess' }, approvalPolicy: 'never' }
  expect(turn(firstMessage).sandboxPolicy).toBeNull()
  await expect.poll(() => turns().find(t => t.userMessage?.includes('Playhouse internal outcome nudge:'))).toMatchObject(fullAccess)
  const startsBefore = threadStarts()?.length ?? 0
  await setPlanMode(page, false)

  await optimizedButton.click()
  await expect(optimizedButton).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000 }).toBe('optimized')
  expect(await isModeOn(page, OPTIMIZED) && !(await isModeOn(page, GOAL)), 'Optimized context is independent of Goal.').toBe(true)
  await attachRegionScreenshot(page, [planButton, goalButton], CODEX, 'Codex composer: Plan, Optimized context (on) and Goal')

  const secondMessage = 'Now estimate the rollout effort.'
  await sendComposerMessage(page, secondMessage)
  await waitForTurn(secondMessage)
  const newThread: string = taskRecord(playhouse, taskID).codexThreadID
  expect(newThread).toBeTruthy()
  expect(newThread, 'An optimized follow-up starts a new Codex thread.').not.toBe(originalThread)
  const starts = threadStarts()
  expect(starts).toBeTruthy()
  expect(starts!.length, 'The follow-up sent thread/start once.').toBe(startsBefore + 1)
  expect(starts!.at(-1)).toMatchObject({ sandbox: 'danger-full-access', approvalPolicy: 'never' })
  expect(starts!.at(-1)?.threadID).toBe(newThread)
  expect(String(starts!.at(-1)?.developerInstructions ?? '')).toContain('This task uses optimized context.')
  // The window then loads the new thread itself to follow it (a thread/resume of its own), so
  // the fresh start is proven by thread/start and the turn's thread, not by resume counts.
  const second = turn(secondMessage)
  expect(second).toMatchObject(fullAccess)
  expect(second.turnThreadID, 'turn/start runs on the new thread.').toBe(newThread)
  const prompt: string = second.userMessage
  expect(typeof prompt).toBe('string')
  expect(prompt.startsWith(HANDOFF)).toBe(true)
  expect(prompt).toContain(`@1: ${firstMessage}`)
  expect(prompt, `Codex's commentary, command and plan are numbered the same way as Claude's: ${prompt}`)
    .toContain('- Turn 1 (Plan mode): user @1; 1 agent message, 1 tool call; plan @3; ends @3')
  const command: Record<string, any>[] = playhouse.cli('conversation', 'read', taskID, '--at', '2.1')?.entries
  expect(command).toBeTruthy()
  expect(command[0]?.kind, 'The Codex command follows its commentary, message 2.').toBe('tool')
  expect(`${command[0]?.title ?? ''} ${command[0]?.text ?? ''}`).toContain('git status')
  expect(prompt, 'The plan is not seeded; the outline gives its position.').not.toContain('The latest plan')
  const planEntries: Record<string, any>[] = playhouse.cli('conversation', 'read', taskID, '--at', '3')?.entries
  expect(planEntries).toBeTruthy()
  const plan = planEntries[0]
  expect(plan?.kind).toBe('plan')
  expect(typeof plan?.text).toBe('string')
  expect(prompt, "The Codex plan's text is not seeded either.").not.toContain(plan.text)
  expect(prompt.endsWith(`</playhouse-handoff-context>\n\n${secondMessage}`)).toBe(true)
  await expect(transcriptMessage(page, secondMessage), 'The transcript shows the typed message.').toBeAttached({ timeout: 10_000 })

  // A Codex goal belongs to its thread, so while one is set a follow-up keeps that thread.
  playhouse.cli('conversation', 'goal', taskID, 'set', '--text', 'Ship the rollout.')
  const goalMessage = 'Keep going toward the goal.'
  await sendComposerMessage(page, goalMessage)
  await waitForTurn(goalMessage)
  expect(taskRecord(playhouse, taskID).codexThreadID, 'A follow-up keeps the thread that holds the goal.').toBe(newThread)
  expect(turn(goalMessage).turnThreadID).toBe(newThread)
  expect(String(turn(goalMessage).userMessage ?? '')).not.toContain(HANDOFF)
  expect(threadStarts()?.length, 'No thread starts while the goal is set.').toBe(startsBefore + 1)
  playhouse.cli('conversation', 'goal', taskID, 'clear')
  const clearedMessage = 'The goal is done; summarize the rollout.'
  await sendComposerMessage(page, clearedMessage)
  await waitForTurn(clearedMessage)
  const clearedThread: string = taskRecord(playhouse, taskID).codexThreadID
  expect(clearedThread).toBeTruthy()
  expect(clearedThread, 'Once the goal is cleared, follow-ups rotate again.').not.toBe(newThread)
  expect(String(turn(clearedMessage).userMessage ?? '').startsWith(HANDOFF)).toBe(true)

  await optimizedButton.click()
  await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000 }).toBe('full')
  const thirdMessage = 'Confirm the estimate.'
  await sendComposerMessage(page, thirdMessage)
  await waitForTurn(thirdMessage)
  expect(taskRecord(playhouse, taskID).codexThreadID, 'Back on full context, the task keeps its latest thread.').toBe(clearedThread)
  expect(turn(thirdMessage)).toMatchObject(fullAccess)
  expect(turn(thirdMessage).turnThreadID).toBe(clearedThread)
  expect((history().threadResumes ?? []) as string[], 'A full-context follow-up resumes the latest thread.').toContain(clearedThread)
  expect(String(turn(thirdMessage).userMessage ?? '')).not.toContain(HANDOFF)

  // A provider's first session in an optimized task gets the optimized seed, not the full handoff.
  await optimizedButton.click()
  await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000 }).toBe('optimized')
  await el(page, 'conversation-provider-menu').click()
  const claudeChoice = el(page, 'conversation-provider-claude')
  await expect(claudeChoice).toBeVisible({ timeout: 5_000 })
  await claudeChoice.click()
  await expect.poll(() => taskRecord(playhouse, taskID).conversationProvider, { timeout: 10_000 }).toBe('claude')
  const switchMessage = 'Claude, take over from here.'
  await sendComposerMessage(page, switchMessage)
  await waitForClaudeTurn(playhouse, page, claudeExecutable, switchMessage, taskID)
  const switched = claudeTurn(claudeExecutable, switchMessage)
  const switchedPrompt = String(switched.userText ?? '')
  expect(switched.resumed).toBe(false)
  expect(switchedPrompt.startsWith(`${HANDOFF}\nPlayhouse optimized context`), "The new provider's first session gets the optimized seed.").toBe(true)
  expect(switchedPrompt).toContain(`@1: ${firstMessage}`)
  expect(switchedPrompt, 'The seed lists the messages Codex answered.').toContain(`: ${thirdMessage}`)
  expect(switchedPrompt, 'The optimized seed replaces the full provider-switch handoff.').not.toContain('continued with another assistant while you were not active')
  for (const message of [firstMessage, secondMessage, goalMessage, clearedMessage, thirdMessage, switchMessage]) {
    expect(await revealMessage(page, message), `Every Codex turn stays in the transcript: ${message}`).toBe(true)
  }
  await attachScreenshot(page, CODEX, 'Codex optimized context: the follow-ups after a fresh thread')
})

// MARK: Steer and queue

const STEER = 'test_optimized_context_steer_and_queued_follow_ups'

// case-contract: test_optimized_context_steer_and_queued_follow_ups | With optimized context on, a steer joins the running turn in that turn's own session instead of starting a new one, and follow-ups queued while the turn runs are each delivered afterwards in a fresh seeded session of their own, including the second one, which was queued against a session the first follow-up replaced, so no queued follow-up is stranded. The queued follow-ups are listed while they wait. The context mode is one setting shared by every board task, reported by task get and conversation context-mode: turning it on in one task turns it on in another task, including one created afterwards, turning it off there turns it off in the first task too, and it survives a restart (of the daemon from the CLI, of the app in the window, where the button is still on in both tasks); an unknown mode is rejected, and the standalone chat, which pages its own context, has no context mode to set and no Optimized context button in its composer.
test('test_optimized_context_steer_and_queued_follow_ups', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-optimized-steer-queue')
  const marker = (suffix: string) => `${executable}.${suffix}`
  for (const suffix of ['steer-answer-pause', 'steer-ready', 'steer-answer-ready', 'steer-answer-release']) rmSync(marker(suffix), { force: true })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  let { app, page } = await launch(playhouse)
  const title = 'Optimized steer and queue'
  const taskID = await createOptimizedTask(playhouse, page, title, 'claude')
  try {
    const rejected = playhouse.cliFailure('conversation', 'context-mode', taskID, 'set', 'compact')
    expect(rejected.status).toBe(2)
    expect(rejected.code).toBe('invalid_argument')
    expect(rejected.message ?? '').toContain('full, optimized')
    expect(taskRecord(playhouse, taskID).conversationContextMode).toBe('full')
    const chatID: string = playhouse.cli('chat', 'open')?.id
    expect(chatID).toBeTruthy()
    const chatRejected = playhouse.cliFailure('conversation', 'context-mode', chatID, 'set', 'optimized')
    expect(chatRejected.status).toBe(2)
    expect(chatRejected.code).toBe('invalid_argument')
    expect(chatRejected.message ?? '').toContain('already splits its context into pages')

    await openTask(page, title)
    await sendComposerMessage(page, 'Start the conversation.')
    await waitForClaudeTurn(playhouse, page, executable, 'Start the conversation.', taskID)
    const optimizedButton = el(page, OPTIMIZED)
    await optimizedButton.click()
    await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000 }).toBe('optimized')
    expect(taskRecord(playhouse, taskID).conversationContextMode).toBe('optimized')

    const heldMessage = 'Hold for a steer while optimized.'
    writeFileSync(marker('steer-answer-pause'), 'Hold the steered answer.\n')
    await sendComposerMessage(page, heldMessage)
    await waitForFile(marker('steer-ready'), 30_000, 'The held turn waits for a steer.')
    const heldSession: string = taskRecord(playhouse, taskID).claudeSessionID
    expect(heldSession).toBeTruthy()
    const steerText = 'Steer: keep it short.'
    await composer(page).click()
    await page.keyboard.type(steerText)
    await page.keyboard.press('Enter')
    await expect(transcriptMessage(page, steerText), "The steer joins the running turn's transcript.").toBeAttached({ timeout: 10_000 })
    await waitForFile(marker('steer-answer-ready'), 30_000, 'The steer reached the held turn.')
    for (const text of ['First queued follow-up.', 'Second queued follow-up.']) {
      await composer(page).click()
      await page.keyboard.type(text)
      await el(page, 'composer-queue-message-button').click()
    }
    await expect.poll(() => queueList(playhouse, taskID).length, { timeout: 10_000, message: 'The Queue button queues both follow-ups.' }).toBe(2)
    const queued = queueList(playhouse, taskID)
    for (const text of ['First queued follow-up.', 'Second queued follow-up.']) {
      const id: string | undefined = queued.find(row => row.text === text)?.id
      expect(id).toBeTruthy()
      const row = el(page, `queued-message-text-${id}`)
      await expect(row, `The window lists the queued follow-up: ${text}`).toBeVisible({ timeout: 10_000 })
      await expect(row).toHaveText(text)
    }
    await attachScreenshot(page, STEER, 'Optimized context: a steer in the running turn and two queued follow-ups')
    writeFileSync(marker('steer-answer-release'), 'Release.\n')
    await expect.poll(() => queueList(playhouse, taskID).length, { timeout: 60_000, message: 'Every queued follow-up is delivered, none stranded on a replaced session.' }).toBe(0)
    await waitForClaudeTurn(playhouse, page, executable, 'Second queued follow-up.', taskID)

    const held = claudeTurn(executable, heldMessage)
    expect(held.sessionID).toBe(heldSession)
    // A seed legitimately repeats the steer; what matters is that no turn was sent for it.
    expect(claudeTurns(executable).every(turn => (String(turn.userText ?? '').split('</playhouse-handoff-context>').at(-1) ?? '').trim() !== steerText),
      'The steer is never sent as a turn of its own.').toBe(true)
    const first = claudeTurn(executable, 'First queued follow-up.')
    const second = claudeTurn(executable, 'Second queued follow-up.')
    expect(new Set([heldSession, first.sessionID ?? '', second.sessionID ?? '']).size, 'Each queued follow-up starts its own fresh session.').toBe(3)
    for (const turn of [first, second]) {
      expect(turn.resumed).toBe(false)
      expect(String(turn.userText ?? ''), 'The seed lists the earlier user messages.').toContain(heldMessage)
    }
    expect(String(second.userText ?? ''), 'The seed marks a steer the user sent.').toContain(`(steer): ${steerText}`)
    expect(String(second.userText ?? '')).toContain('First queued follow-up.')
    expect(taskRecord(playhouse, taskID).claudeSessionID).toBe(second.sessionID)
    for (const text of [heldMessage, steerText, 'First queued follow-up.', 'Second queued follow-up.']) {
      expect(await revealMessage(page, text), `The transcript keeps ${text}`).toBe(true)
    }
    await attachScreenshot(page, STEER, 'Optimized context: both queued follow-ups delivered after the steered turn')

    ;({ app, page } = await relaunch(playhouse, app))
    await openTask(page, title)
    await expect(el(page, OPTIMIZED)).toBeVisible({ timeout: 10_000 })
    await expect(el(page, OPTIMIZED), "The task's optimized context stays on after the app restarts.").toHaveAttribute('data-accessibility-value', 'On', { timeout: 10_000 })
    await attachElementScreenshot(el(page, OPTIMIZED), STEER, 'Optimized context stays on after relaunch')

    // One setting shared by every board task: a task created afterwards opens with it on,
    // and turning it off there turns it off in the first task as well.
    await returnToBoard(page)
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 15_000 })
    const otherTitle = 'Optimized shared by another task'
    const otherID = await createOptimizedTask(playhouse, page, otherTitle, 'claude')
    expect(contextMode(playhouse, otherID)).toBe('optimized')
    await openTask(page, otherTitle)
    const otherButton = el(page, OPTIMIZED)
    await expect(otherButton).toBeVisible({ timeout: 10_000 })
    await expect(otherButton, 'Optimized context is on in another task once turned on in one.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 10_000 })
    await attachScreenshot(page, STEER, 'Optimized context is already on in a task created afterwards')
    await attachRegionScreenshot(page, [otherButton, composer(page)], STEER, 'Optimized context button on in the task created afterwards')
    await otherButton.click()
    await expect(otherButton, 'Clicking turns optimized context off.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await expect.poll(() => contextMode(playhouse, taskID), { timeout: 10_000, message: 'Turning optimized context off in one task turns it off in every task.' }).toBe('full')
    await returnToBoard(page)
    await openTask(page, title)
    await expect(el(page, OPTIMIZED)).toBeVisible({ timeout: 10_000 })
    await expect(el(page, OPTIMIZED), "The first task's button is off after it was turned off in the other task.").toHaveAttribute('data-accessibility-value', 'Off', { timeout: 10_000 })
    expect(taskRecord(playhouse, taskID).conversationContextMode).toBe('full')
    await attachScreenshot(page, STEER, 'Optimized context off in the first task after turning it off in the other')
    await attachRegionScreenshot(page, [el(page, OPTIMIZED), composer(page)], STEER, 'Optimized context button off in the first task')

    // The standalone chat pages its own context, so its composer has no Optimized context button.
    // Its sidebar opens from the board.
    await returnToBoard(page)
    await expect(el(page, 'chat-sidebar-button')).toBeVisible({ timeout: 15_000 })
    await el(page, 'chat-sidebar-button').click()
    const chatSidebar = el(page, 'chat-sidebar')
    await expect(chatSidebar).toBeVisible({ timeout: 10_000 })
    await expect(el(chatSidebar, 'message-composer'), 'The chat sidebar shows its composer.').toBeVisible({ timeout: 15_000 })
    await expect(el(chatSidebar, OPTIMIZED), "The standalone chat's composer has no Optimized context button.").toHaveCount(0)
    await attachScreenshot(page, STEER, 'The standalone chat composer has no Optimized context button')
  } finally {
    writeFileSync(marker('steer-answer-release'), 'Release.\n')
  }
})
