import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, chatEvents, chatScroll, closeHeldChatTurn, codexReadyRecord, launchRestartFixtureChat, openChatSidebar, pageTexts, scanChat, sendFiledRestartChatTurn,
  separatorShows, showsAfter
} from './support/chatTurns'
import { transcriptContains, transcriptMessage } from './support/transcript-live'
import { agentManifest, relaunch, restartProvider } from './support/transcript-resume'

const CASE = 'test_codex_standalone_chat_resume_recovers_page_history'

/** Every message is sent from the chat's composer, which also brings a scrolled-up reader back to the chat's end. */
// case-contract: test_codex_standalone_chat_resume_recovers_page_history | A Codex standalone chat page keeps its own thread: after a provider restart, a send on the page resumes that thread without page context. If Codex then reports that it no longer has the page's thread, Playhouse starts a new Codex thread, saves it as the page's provider session, and sends only that page's turns from Playhouse's stored chat pages as context together with the new prompt, never an earlier page's turns or the new prompt itself; the replacement is recorded in diagnostics, the next send on the page continues on the new thread without context, and the page keeps every turn in fresh CLI/XPC reads and the visible chat.
test('test_codex_standalone_chat_resume_recovers_page_history', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const launched = await launchRestartFixtureChat(playhouse, 'codex')
  const { executable, chat } = launched
  let { app, page } = launched
  const send = async (text: string, newTitle?: string) => {
    await sendFiledRestartChatTurn(page, playhouse, executable, text, newTitle)
    return codexReadyRecord(executable)
  }
  const pageNow = () => {
    const found = activePage(playhouse)
    expect(found, 'The chat has an active page.').toBeTruthy()
    return found!
  }

  await send('Name a moon of Mars.')
  const earlierPageID: string = pageNow().id
  await send('Tell me about volcanoes.', 'Volcanoes')
  await expect.poll(() => separatorShows(page, 'Volcanoes'), { timeout: 20_000 }).toBe(true)
  const pageID: string = pageNow().id
  expect(pageID).not.toBe(earlierPageID)
  const seeded = await send('What about lava?')
  const pageThread: string = pageNow().providerSessionID
  expect(pageThread).toBeTruthy()
  expect(seeded.threadId, "The page's first turn starts the page's own thread.").toBe(pageThread)

  // A working resume after a restart keeps the page's thread and sends no page context.
  const serverBefore = agentManifest(playhouse, 'codex')?.manifest.process
  expect(serverBefore, "The chat's turns run on a shared Codex app-server.").toBeTruthy()
  await restartProvider(playhouse, executable)
  const normal = await send('Continue normally.')
  const serverAfter = agentManifest(playhouse, 'codex')?.manifest.process
  expect(serverAfter).toBeTruthy()
  expect(serverAfter, "The send after a provider restart runs on a new app-server, which has to resume the page's thread.").not.toEqual(serverBefore)
  expect(normal.threadId).toBe(pageThread)
  expect(String(normal.text ?? ''), 'A working resume must not receive the page again.').not.toContain('<playhouse-handoff-context>')

  // Where the chat rests: at its end, and whether a prompt's bubble is wholly inside the pane.
  const atEnd = () => chatScroll(page).evaluate(pane => pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 16)
  const shownWhole = (text: string) => chatScroll(page).evaluate((pane, text) => {
    const bubble = pane.querySelector(`[role="group"][aria-label="${text}"]`)
    if (!bubble) return false
    const box = bubble.getBoundingClientRect(), view = pane.getBoundingClientRect()
    return box.height > 0 && box.top >= view.top - 1 && box.bottom <= view.bottom + 1
  }, text)

  await restartProvider(playhouse, executable)
  const missing = executable + '.missing-thread'
  writeFileSync(missing, 'Playhouse test owns this missing-thread trigger.\n')
  const recovered = await send('What happened earlier?')
  expect(existsSync(missing), "Codex should have been asked to resume the page's missing thread.").toBe(false)
  const replacement = pageNow()
  expect(replacement.id).toBe(pageID)
  const replacementThread: string = replacement.providerSessionID
  expect(replacementThread, "The page's missing thread is replaced by a new one saved on the page.").not.toBe(pageThread)
  expect(recovered.threadId).toBe(replacementThread)
  const prompt = String(recovered.text ?? '')
  expect(prompt).toContain('<playhouse-handoff-context>')
  for (const earlier of ['Tell me about volcanoes.', 'What about lava?', 'Continue normally.', 'After restart.']) {
    expect(prompt, `The new thread receives the page's own turn ${earlier}.`).toContain(earlier)
  }
  expect(prompt, "An earlier page's turns never reach this page's thread.").not.toContain('Name a moon of Mars.')
  expect(prompt, 'The new prompt is not repeated inside its own context.').not.toContain('User: What happened earlier?')
  expect(prompt.endsWith('What happened earlier?')).toBe(true)
  const replaced = chatEvents(playhouse, chat, 'conversation.thread.replaced_missing')
  expect(replaced.map(event => [event.provider, event.missingThreadID, event.threadID])).toEqual([['codex', pageThread, replacementThread]])
  await expect.poll(() => showsAfter(page, 'What happened earlier?', 'Continue normally.'), {
    timeout: 20_000, message: "The chat shows the user's own prompt under its page's earlier turns."
  }).toBe(true)
  await expect.poll(() => shownWhole('What happened earlier?'), { timeout: 10_000, message: 'The new prompt shows whole in the chat.' }).toBe(true)
  expect(await atEnd(), 'The chat follows the new turn to its end.').toBe(true)
  expect(await transcriptContains(page, '<playhouse-handoff-context>'), 'The chat does not show the context sent with it.').toBe(false)
  await attachScreenshot(page, CASE, 'Codex chat page thread replaced after it went missing')

  // Sending from the composer brings a reader who scrolled up to the sent prompt.
  const scrollUp = async () => {
    const box = (await chatScroll(page).boundingBox())!
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    for (let step = 0; step < 8 && await atEnd(); step++) {
      await page.mouse.wheel(0, -300)
      await page.waitForTimeout(150)
    }
  }
  await scrollUp()
  expect(await atEnd(), 'The reader scrolled up from the end.').toBe(false)
  const following = await send('And after that?')
  await expect.poll(() => shownWhole('And after that?'), { timeout: 10_000, message: 'The sent prompt shows whole in the chat.' }).toBe(true)
  await expect.poll(atEnd, { timeout: 5_000, message: 'The chat is at its end again.' }).toBe(true)
  expect(following.threadId).toBe(replacementThread)
  expect(String(following.text ?? ''), 'The replacement thread already has the page.').not.toContain('<playhouse-handoff-context>')
  expect(pageTexts(playhouse, pageID).filter(text => text !== 'Before restart.' && text !== 'After restart.'), 'The page keeps every turn, with the user\'s own prompts.')
    .toEqual(['Tell me about volcanoes.', 'What about lava?', 'Continue normally.', 'What happened earlier?', 'And after that?'])
  expect(pageTexts(playhouse, earlierPageID)).toEqual(['Name a moon of Mars.', 'Before restart.', 'After restart.'])

  ;({ app, page } = await relaunch(playhouse, app))
  await openChatSidebar(page)
  // The relaunched chat opens on its newest turn; earlier turns load as the reader scrolls up.
  await expect(transcriptMessage(page, 'And after that?')).toBeAttached({ timeout: 20_000 })
  for (const [text, earlier] of [['What happened earlier?', 'Continue normally.'], ['And after that?', 'What happened earlier?']]) {
    expect(await scanChat(page, () => showsAfter(page, text, earlier)), `${text} should remain under its page after a relaunch.`).toBe(true)
  }
  await attachScreenshot(page, CASE, 'Codex chat page keeps every turn after a relaunch')

  // A turn sent from elsewhere arrives below a reader who scrolled up, and leaves them where they read.
  await page.mouse.wheel(0, 5_000)
  await expect.poll(atEnd, { timeout: 10_000, message: 'The reader is back at the end.' }).toBe(true)
  await scrollUp()
  expect(await atEnd(), 'The reader scrolled up from the end again.').toBe(false)
  const readAt = await chatScroll(page).evaluate(pane => pane.scrollTop)
  rmSync(executable + '.reattach-ready', { force: true })
  const elsewhere = playhouse.startCLI({}, 'conversation', 'send', chat, '--message', 'Asked from the CLI.')
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: 'The CLI turn runs.' }).toBe(true)
  await closeHeldChatTurn(executable)
  writeFileSync(executable + '.reattach-release-quiet', '')
  expect((await elsewhere.finish(30_000)).status, 'The CLI send succeeds.').toBe(0)
  await expect(chatScroll(page), 'The chat reads the turn sent from elsewhere.').toHaveAttribute('data-accessibility-value', /of 21 messages$/, { timeout: 20_000 })
  await page.waitForTimeout(500)
  expect(Math.abs(await chatScroll(page).evaluate(pane => pane.scrollTop) - readAt), 'A scrolled-up reader is not pulled to the new turn.').toBeLessThanOrEqual(2)
  expect(await atEnd(), 'A scrolled-up reader stays above the end.').toBe(false)
})
