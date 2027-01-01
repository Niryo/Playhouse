import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { bubbleButton, bubbleClose, chatElement, chatSidebar, historyTexts, parallelBubbles, sendInParallelFromChat, fixtureTurns } from './support/chat'
import { closeHeldChatTurn, launchRestartFixtureChat, openChatSidebar, startRestartChatTurn, typeAndSendInChat } from './support/chatTurns'
import { expect, test, type Playhouse } from './support/playhouse'
import { jsonLines, killDaemon } from './support/transcript-resume'
import { waitForStableFrame } from './support/transcript-live'

/** The standalone chat's provider and model change while its turn runs, for parallel pages and the next turn. */

const saladPrompt = 'Suggest a quick salad lunch.', saladAnswer = 'A Greek salad takes ten minutes.'
const soupPrompt = 'Suggest a quick soup supper.'
const tacoPrompt = 'Suggest a quick taco breakfast.', tacoAnswer = 'Egg tacos take five minutes.'

const providerMenu = (page: Page) => chatElement(page, 'conversation-provider-menu')
const runningIDs = (playhouse: Playhouse): string[] => playhouse.cli('conversation', 'runtime').activeTaskIDs ?? []
const waitForFile = (path: string, message: string) => expect.poll(() => existsSync(path), { timeout: 30_000, message }).toBe(true)

async function chooseProvider(page: Page, provider: 'claude' | 'codex') {
  await expect(chatElement(page, 'pause-response-button'), 'The chat is still answering.').toBeVisible({ timeout: 10_000 })
  await expect(providerMenu(page), 'The provider menu stays enabled while the chat answers.').toBeEnabled({ timeout: 10_000 })
  await providerMenu(page).click()
  await page.getByTestId(`conversation-provider-${provider}`).click()
  await expect(providerMenu(page)).toHaveAttribute('data-accessibility-value', provider, { timeout: 10_000 })
}

async function chooseModel(page: Page, id: string) {
  const picker = chatElement(page, 'model-picker-menu')
  await expect(picker, 'The model picker stays enabled while the chat answers.').toBeEnabled()
  await picker.click()
  const option = page.getByTestId(`model-option-${id}`)
  await expect(option).toBeVisible({ timeout: 15_000 })
  expect(await waitForStableFrame(option)).toBe(true)
  await option.click()
  await expect(option).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  await picker.click()
  await expect(page.getByTestId('model-picker-popover')).toHaveCount(0, { timeout: 5_000 })
}

/** The chat's messages as [provider, text], and its dividers as [provider, text they follow]. */
function chatRecord(playhouse: Playhouse, id: string) {
  const history = playhouse.cli('conversation', 'history', id)
  const messages = history.messages as any[]
  return {
    messages: messages.map(message => [message.provider, message.text]),
    boundaries: (history.providerBoundaries as any[]).map(item => [item.provider, messages.find(message => message.id === item.afterMessageID)?.text])
  }
}

/** The provider's divider shows below the last reply holding `text`. */
async function dividerFollows(page: Page, provider: string, text: string) {
  const divider = chatSidebar(page).getByTestId(`provider-boundary-${provider}`).last()
  await expect(divider).toBeVisible({ timeout: 20_000 })
  const reply = chatSidebar(page).locator('[data-testid^="assistant-message-"]').filter({ hasText: text }).last()
  await expect.poll(async () => {
    const above = await reply.boundingBox(), below = await divider.boundingBox()
    return !!above && !!below && below.y >= above.y + above.height - 1
  }, { message: `The ${provider} divider follows ${text}` }).toBe(true)
}

function holdCodex(executable: string) {
  for (const suffix of ['.turn-active', '.turn-release']) rmSync(executable + suffix, { force: true })
  writeFileSync(executable + '.hold-release', '120')
}

function finishCodex(playhouse: Playhouse, executable: string, id: string, title: string) {
  playhouse.cli('chat', 'page', 'close-turn', id, '--continues', 'false', '--new-title', title)
  rmSync(executable + '.hold-release', { force: true })
  writeFileSync(executable + '.turn-release', '')
}

// case-contract: test_standalone_chat_changes_provider_and_model_while_answering | While the standalone chat answers, its provider and model can change: the provider menu and the model picker stay enabled, and the choice applies to parallel pages and to the chat's next turn while the running turn finishes on its own provider. With a Claude turn held, switching to Codex and picking GPT-6 Sol sends the next parallel page to Codex on that model while Claude still answers; with a Codex turn held, switching to Claude and picking Haiku sends the next parallel page to Claude on that model, and a follow-up queued during the Codex turn runs next on Claude with that model rather than with the running turn's. Each finished turn keeps its own provider's label, and the divider for the new provider shows after the turn that was running, never above it. A parallel page's own provider still can't change while it answers (invalid_transition). Closing the parallel page into the chat keeps the divider for the chosen provider. Claude and Codex are both covered because each runs and is switched away from through its own protocol.
test('test_standalone_chat_changes_provider_and_model_while_answering', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_standalone_chat_changes_provider_and_model_while_answering'
  const claude = playhouse.claudeFixture('claude-fixture-ui-chat-provider-change')
  const codex = playhouse.codexFixture('chat-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const chatID: string = playhouse.cli('chat', 'open').id
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await openChatSidebar(page)

  // A Claude turn is held; the chat moves to Codex, and a parallel page runs there.
  writeFileSync(claude + '.hold-parallel-salad-lunch', '')
  await typeAndSendInChat(page, saladPrompt)
  await waitForFile(claude + '.parallel-salad-lunch-active', "The chat's Claude turn is held.")
  await chooseProvider(page, 'codex')
  await chooseModel(page, 'gpt-6-sol')
  await expect(chatSidebar(page).getByTestId('provider-boundary-codex'), 'No divider shows above the running turn.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'codex-chosen-while-claude-answers')
  await attachElementScreenshot(chatElement(page, 'composer-toolbar'), CASE, 'composer-while-claude-answers')
  holdCodex(codex)
  const sideDish = "What's a good side dish?"
  await sendInParallelFromChat(page, sideDish)
  await waitForFile(codex + '.turn-active', 'The parallel page runs on Codex.')
  const bubbleID = parallelBubbles(playhouse)[0].id
  expect(runningIDs(playhouse), 'Claude still answers beside the Codex page.').toEqual(expect.arrayContaining([chatID, bubbleID]))
  expect(playhouse.cliFailure('conversation', 'provider', bubbleID, 'set', 'claude').code).toBe('invalid_transition')
  finishCodex(playhouse, codex, bubbleID, 'Side dish')
  await expect(bubbleButton(page, sideDish)).toHaveAttribute('data-accessibility-value', 'Answered', { timeout: 30_000 })
  const replies = (playhouse.cli('conversation', 'history', bubbleID).messages as any[]).filter(message => message.role === 'assistant')
  expect(replies.length).toBeGreaterThan(0)
  for (const reply of replies) expect([reply.provider, reply.modelID]).toEqual(['codex', 'gpt-6-sol'])
  expect(runningIDs(playhouse), "The chat's Claude turn is still running.").toContain(chatID)
  await attachScreenshot(page, CASE, 'codex-page-answered-beside-claude-turn')
  writeFileSync(claude + '.parallel-salad-lunch-release', '')
  const claudeMessages = [['claude', saladPrompt], ['claude', saladAnswer]]
  await expect.poll(() => chatRecord(playhouse, chatID), { timeout: 30_000, message: "The turn stays Claude's, and the divider follows it." })
    .toEqual({ messages: claudeMessages, boundaries: [['codex', saladAnswer]] })
  await dividerFollows(page, 'codex', saladAnswer)
  await expect(providerMenu(page)).toHaveAttribute('data-accessibility-value', 'codex')
  await attachScreenshot(page, CASE, 'codex-divider-after-claude-turn')
  const pageMessages = chatRecord(playhouse, bubbleID).messages
  await bubbleClose(page, sideDish).click()
  const earlier = [...pageMessages, ...claudeMessages], pageEnd = ['claude', pageMessages.at(-1)![1]]
  await expect.poll(() => chatRecord(playhouse, chatID), { timeout: 20_000, message: 'The returned page keeps the divider for the chosen provider.' })
    .toEqual({ messages: earlier, boundaries: [pageEnd, ['codex', saladAnswer]] })
  await dividerFollows(page, 'codex', saladAnswer)

  // A Codex turn is held; the chat moves back to Claude, and so do a parallel page and a queued message.
  const bread = 'Name a good bread.'
  holdCodex(codex)
  await typeAndSendInChat(page, bread)
  await waitForFile(codex + '.turn-active', "The chat's Codex turn is held.")
  await chooseProvider(page, 'claude')
  await chooseModel(page, 'claude-haiku-4-6')
  await expect(chatSidebar(page).getByTestId('provider-boundary-claude'), "Only the returned page's divider shows: none above the running turn.").toHaveCount(1)
  await attachScreenshot(page, CASE, 'claude-chosen-while-codex-answers')
  await sendInParallelFromChat(page, soupPrompt)
  await expect(bubbleButton(page, soupPrompt)).toHaveAttribute('data-accessibility-value', 'Answered', { timeout: 30_000 })
  expect(runningIDs(playhouse), "The chat's Codex turn is still running.").toContain(chatID)
  playhouse.cli('conversation', 'queue', chatID, '--message', tacoPrompt)
  finishCodex(playhouse, codex, chatID, 'Bread')
  await expect.poll(() => historyTexts(playhouse, chatID).at(-1), { timeout: 45_000, message: 'The queued message is answered.' }).toBe(tacoAnswer)
  for (const prompt of [soupPrompt, tacoPrompt]) {
    const launched: string[] = fixtureTurns(claude, prompt).at(-1)!.arguments
    expect(launched[launched.indexOf('--model') + 1]).toBe('claude-haiku-4-6')
  }
  const { messages, boundaries } = chatRecord(playhouse, chatID)
  expect(messages.slice(0, earlier.length + 1)).toEqual([...earlier, ['codex', bread]])
  const answers = messages.slice(earlier.length + 1, -2)
  expect(answers.length, 'Codex answered its turn.').toBeGreaterThan(0)
  expect(new Set(answers.map(([provider]) => provider))).toEqual(new Set(['codex']))
  expect(messages.slice(-2)).toEqual([['claude', tacoPrompt], ['claude', tacoAnswer]])
  expect(boundaries).toEqual([pageEnd, ['codex', saladAnswer], ['claude', messages.at(-3)![1]]])
  await expect(chatSidebar(page).getByText(tacoAnswer, { exact: true })).toBeVisible({ timeout: 20_000 })
  await dividerFollows(page, 'claude', String(messages.at(-3)![1]))
  await attachScreenshot(page, CASE, 'queued-message-answered-by-claude')
})

// case-contract: test_standalone_chat_provider_change_survives_restart_mid_turn | A standalone chat turn whose provider changed while it ran survives a daemon restart: the next daemon reattaches the turn to the provider that started it, files its answers once under that provider on the chat's page, and keeps the newly chosen provider for the chat, with its divider after the finished turn. A model chosen mid-turn for the running provider also stays after the restart instead of returning to the turn's own. This holds for a Claude turn switched to Codex and for a Codex turn switched to Claude, which reattach through different provider records. A message sent while the turn runs steers it on the provider that started it, whatever provider is chosen, and stopping that turn keeps the choice, with the divider after the stopped turn; both are covered for Claude and Codex, whose steering and interrupts differ. OpenCode shares the switch, and its own steer, stop and restart cases cover its protocol.
test('test_standalone_chat_provider_change_survives_restart_mid_turn', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const CASE = 'test_standalone_chat_provider_change_survives_restart_mid_turn'
  const codex = playhouse.codexFixture('reattach')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const launched = await launchRestartFixtureChat(playhouse)
  const { executable: claude, chat } = launched
  let page = launched.page
  const expected: string[][] = []
  const chosenModels = { claude: 'claude-haiku-4-6', codex: 'gpt-6-sol' }
  for (const [provider, executable, other, question] of [
    ['claude', claude, 'codex', 'Name a moon of Mars.'], ['codex', codex, 'claude', 'Name a moon of Saturn.']
  ] as const) {
    await startRestartChatTurn(page, executable, question)
    playhouse.cli('conversation', 'model', chat, 'set', chosenModels[provider])
    await chooseProvider(page, other)
    await killDaemon(playhouse)
    const app = await playhouse.launch()
    page = await app.firstWindow()
    await openChatSidebar(page)
    await closeHeldChatTurn(executable)
    writeFileSync(executable + '.reattach-release-quiet', '')
    for (const text of [question, 'Before restart.', 'After restart.']) expected.push([provider, text])
    await expect.poll(() => chatRecord(playhouse, chat).messages, { timeout: 40_000, message: `The next daemon finishes the turn on ${provider}.` }).toEqual(expected)
    await expect.poll(() => chatRecord(playhouse, chat).boundaries.at(-1), { timeout: 20_000 }).toEqual([other, 'After restart.'])
    await dividerFollows(page, other, 'After restart.')
    await expect(providerMenu(page), 'The chosen provider stays.').toHaveAttribute('data-accessibility-value', other, { timeout: 15_000 })
    await attachScreenshot(page, CASE, `${provider}-turn-finished-after-restart`)
  }
  const pageID = playhouse.cli('chat', 'status').activePage.id
  expect((playhouse.cli('chat', 'page', 'read', pageID).messages as any[]).map(message => message.text), 'Each turn is filed once.')
    .toEqual(expected.map(([, text]) => text))

  // A message sent mid-turn steers the running provider, and Stop keeps the chosen one.
  for (const [provider, executable, other] of [['claude', claude, 'codex'], ['codex', codex, 'claude']] as const) {
    expect(playhouse.cli('conversation', 'model', chat).modelID, 'The model chosen before the restart stays.').toBe(chosenModels[provider])
    const question = `Name a ${provider} color.`, steer = `Make the ${provider} color warm.`
    await startRestartChatTurn(page, executable, question)
    await chooseProvider(page, other)
    const composer = chatElement(page, 'message-composer')
    await composer.click()
    await composer.pressSequentially(steer)
    await chatElement(page, 'send-message-button').click()
    await expect.poll(() => JSON.stringify(jsonLines(executable + '.reattach-steers')), { timeout: 20_000, message: `${provider} receives the steer.` }).toContain(steer)
    await expect(composer).toHaveText('')
    // The composer ignores a Stop pressed right after a Send (stopGuard), so a double click can't stop the turn.
    await page.waitForTimeout(1_000)
    await chatElement(page, 'pause-response-button').click()
    await expect(chatElement(page, 'pause-response-button')).toHaveCount(0, { timeout: 20_000 })
    await expect.poll(() => chatRecord(playhouse, chat).boundaries.at(-1)?.[0], { timeout: 20_000 }).toBe(other)
    const { messages, boundaries } = chatRecord(playhouse, chat)
    const stopped = messages.slice(messages.findIndex(([, text]) => text === question))
    expect(stopped).toContainEqual([provider, steer])
    expect(new Set(stopped.map(([name]) => name))).toEqual(new Set([provider]))
    expect(boundaries.at(-1), 'The divider follows the stopped turn.').toEqual([other, stopped.at(-1)![1]])
    await expect(providerMenu(page)).toHaveAttribute('data-accessibility-value', other)
    await attachScreenshot(page, CASE, `${provider}-turn-steered-and-stopped`)
  }
})

// case-contract: test_standalone_chat_question_after_provider_change_stays_with_its_provider | A question a standalone chat turn asks after the chat's provider changed is answered by the provider that asked it, even when that provider's process has ended: the saved question survives, its answer starts a turn on the provider that asked with one of that provider's models, and the chat keeps the newly chosen provider, which runs a follow-up queued behind the answer. Claude and Codex are both covered because each raises its question and ends through its own protocol.
test('test_standalone_chat_question_after_provider_change_stays_with_its_provider', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_standalone_chat_question_after_provider_change_stays_with_its_provider'
  const codex = playhouse.codexFixture('reattach')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const { executable: claude, chat, page } = await launchRestartFixtureChat(playhouse)
  const question = () => playhouse.cli('conversation', 'history', chat).pendingUserInputRequest
  for (const [provider, executable, other, ask, end] of [
    ['claude', claude, 'codex', '.reattach-ask', '.reattach-exit'], ['codex', codex, 'claude', '.reattach-raise', '.reattach-die']
  ] as const) {
    await startRestartChatTurn(page, executable, `Paint it with ${provider}.`)
    await chooseProvider(page, other)
    writeFileSync(executable + ask, '')
    const form = chatSidebar(page).getByTestId('conversation-user-input-request')
    await expect(form).toBeVisible({ timeout: 20_000 })
    const request = question()
    writeFileSync(executable + end, '')
    await expect.poll(() => runningIDs(playhouse), { timeout: 20_000, message: `The ${provider} process ends.` }).not.toContain(chat)
    expect(question().id, 'The question outlives its process.').toBe(request.id)
    rmSync(executable + '.reattach-ready', { force: true })
    await form.getByRole('button', { name: 'red', exact: true }).click()
    await attachScreenshot(page, CASE, `${provider}-question-after-provider-change`)
    await form.getByTestId('submit-ai-answers-button').click()
    await waitForFile(executable + '.reattach-ready', `The answer reaches ${provider}.`)
    expect(readFileSync(executable + '.reattach-ready', 'utf8')).toContain('Answer: red')
    const followUp = `Then varnish it after ${provider}.`, otherExecutable = other === 'codex' ? codex : claude
    rmSync(otherExecutable + '.reattach-ready', { force: true })
    playhouse.cli('conversation', 'queue', chat, '--message', followUp)
    await closeHeldChatTurn(executable)
    writeFileSync(executable + '.reattach-release-quiet', '')
    await waitForFile(otherExecutable + '.reattach-ready', `The follow-up queued behind the answer runs on ${other}.`)
    // While the follow-up is held, the last such reply is the asking provider's.
    await dividerFollows(page, other, 'After restart.')
    await closeHeldChatTurn(otherExecutable)
    writeFileSync(otherExecutable + '.reattach-release-quiet', '')
    await expect.poll(() => chatRecord(playhouse, chat).messages.slice(-4), { timeout: 30_000 })
      .toEqual([[provider, 'After restart.'], [other, followUp], [other, 'Before restart.'], [other, 'After restart.']])
    await expect.poll(() => chatRecord(playhouse, chat).boundaries.at(-1), { timeout: 20_000 }).toEqual([other, 'After restart.'])
    await expect(providerMenu(page)).toHaveAttribute('data-accessibility-value', other)
    await expect(chatElement(page, 'pause-response-button')).toHaveCount(0, { timeout: 20_000 })
    await expect(chatElement(page, 'message-composer'), 'The recorded prompt does not come back.').toHaveText('')
    const models = (playhouse.cli('conversation', 'history', chat).messages as any[])
      .filter(message => message.role === 'assistant' && message.provider === provider).map(message => message.modelID)
    for (const model of models) expect(String(model).startsWith('gpt-'), `${provider} ran ${model}`).toBe(provider === 'codex')
    await attachScreenshot(page, CASE, `${provider}-question-answered`)
  }
})
