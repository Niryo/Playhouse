import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { git } from './support/git'
import { expect, test, type Playhouse } from './support/playhouse'
import { newestBoardTask, repositoryFixture, searchInput } from './support/repositories'
import { openTask, returnToBoard, scrollValue } from './support/transcript'
import { conversationState, seedLongHistory } from './support/transcript-history'
import { transcriptMessage } from './support/transcript-live'
import { waitForFile } from './support/transcript-tools'

/**
 * assertScrollerRevealsOnlyOnHover: the scroll view's overlay scroller (ScrollKnob's track beside
 * it) is hidden with the pointer elsewhere, shown at a subdued opacity while the pointer rests on
 * the scroll view and hidden again once it leaves. The board's case reads the same track's opacity;
 * page captures with animations disabled don't show the knob's fade in the VM.
 */
async function assertScrollerRevealsOnlyOnHover(page: Page, scrollView: Locator, elsewhere: Locator, name: string) {
  const scroller = scrollView.locator('xpath=..').locator('.track.v')
  await expect(scroller, `The ${name} has an overlay scroller while it overflows.`).toHaveCount(1, { timeout: 5_000 })
  const opacity = () => scroller.evaluate(element => Number(getComputedStyle(element).opacity))
  await elsewhere.hover()
  await expect.poll(opacity, { timeout: 5_000, message: `The ${name} scroller is hidden while the pointer is elsewhere.` }).toBeLessThan(0.05)
  await attachScreenshot(page, LIVE_CONTROLS, `The ${name} scroller is hidden while the pointer is elsewhere`)
  await scrollView.hover()
  await expect.poll(opacity, { timeout: 5_000, message: `Hovering the ${name} should draw its scroller and keep it drawn while the pointer rests there.` }).toBeGreaterThan(0.3)
  await page.waitForTimeout(500)
  const hovered = await opacity()
  expect(hovered, `A hovered ${name} scroller that is not being dragged should be subdued, not fully opaque (${hovered}).`).toBeLessThan(0.8)
  await attachScreenshot(page, LIVE_CONTROLS, `The ${name} scroller shows at a subdued opacity while its content is hovered`)
  await elsewhere.hover()
  await expect.poll(opacity, { timeout: 5_000, message: `Moving the pointer off the ${name} should hide its scroller again.` }).toBeLessThan(0.05)
  await attachScreenshot(page, LIVE_CONTROLS, `The ${name} scroller hides again once the pointer leaves`)
}

/**
 * The composer's drafts and its live-turn controls (PlayhouseUITests+Cases10, +Cases11 and
 * +Cases18): autosave while typing and while a turn runs, Back flushing what was typed, drafts
 * restored after reopening and restarting, steered, queued and sent text leaving the draft, a
 * prompt whose turn never started coming back, multiline editing in the CodeMirror editor, and
 * title generation for an Untitled task sent from the composer.
 *
 * Drafts, sends, steers and queues are Playhouse-owned: the window saves through task.draft.save
 * and runs turns through the daemon's ConversationManager, the same path for every provider, so
 * one representative provider (the Codex app-server fixture the native cases use) covers them.
 *
 * The composer is a CodeMirror contenteditable, not a text area: its text is read from the
 * editor's document (lines joined with newlines), since textContent drops line breaks and
 * CodeMirror renders only the lines near its viewport.
 */

const isMac = process.platform === 'darwin'
/** Command-Down (macOS) or Control-End: the caret to the end of the document. */
const documentEnd = isMac ? 'Meta+ArrowDown' : 'Control+End'
/** Command-Left (macOS) or Home: the caret to the start of the line. */
const lineStart = isMac ? 'Meta+ArrowLeft' : 'Home'
/** A 1×1 PNG, as the native cases' one-pixel NSBitmapImageRep. */
const onePixelPNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='

type Record = {
  id: string; title: string; status: string; savedPrompt?: string | null; hasUnsentDraft?: boolean; draftImageDataURLs?: string[]
  pendingSubmittedPrompt?: string | null; codexThreadID?: string | null; repositoryWorktrees?: Worktree[]
}
type Worktree = { repositoryPath: string; branch?: string; isPending?: boolean; worktreePath?: string }

const record = (playhouse: Playhouse, id: string) => playhouse.cli<Record>('task', 'get', id)
/** savedPrompt, with a missing one as null (the native `as? String == nil`). */
const savedPrompt = (playhouse: Playhouse, id: string) => record(playhouse, id).savedPrompt ?? null
const draftImages = (playhouse: Playhouse, id: string) => record(playhouse, id).draftImageDataURLs ?? []
/** repositoryRecord(taskID:repositoryPath:). */
const repositoryRecord = (playhouse: Playhouse, id: string, path: string) =>
  (record(playhouse, id).repositoryWorktrees ?? []).find(worktree => worktree.repositoryPath === path)
const sameID = (a: unknown, b: string) => String(a).toUpperCase() === b.toUpperCase()
/** The daemon's diagnostics for one task. */
const taskEvents = (playhouse: Playhouse, id: string) => playhouse.diagnostics().filter(event => sameID(event.taskID, id))
const historyCount = (playhouse: Playhouse, id: string, key: 'messages' | 'activities') =>
  (playhouse.cli('conversation', 'history', id)[key] ?? []).length

const composerOf = (page: Page) => page.getByTestId('message-composer')
const viewportOf = (page: Page) => page.getByTestId('message-composer-scroll-view')
const pendingImages = (page: Page) => page.getByTestId('pending-chat-images')

/** The composer's text (its `value`): the editor's whole document. */
async function composerText(page: Page): Promise<string> {
  const composer = composerOf(page)
  if (!(await composer.count())) return ''
  // The editor's whole text is its accessibility value (CodeMirror renders only nearby lines).
  return await composer.first().getAttribute('data-accessibility-value') ?? ''
}

async function expectComposer(page: Page, text: string, message: string, timeout = 10_000) {
  await expect.poll(() => composerText(page), { timeout, message }).toBe(text)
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

/** Clicks into the composer and replaces its text with `text` (Command-A, then typing). */
async function replaceComposer(page: Page, text: string) {
  await composerOf(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  if (text) await page.keyboard.type(text)
  else await page.keyboard.press('Backspace')
}

/**
 * pasteText / a pasted NSPasteboard image: a paste event carrying plain text or a PNG file on the
 * editor, which CodeMirror inserts at the selection and the composer attaches as an image.
 */
async function paste(page: Page, data: { text?: string; png?: string }) {
  await composerOf(page).evaluate((element, { text, png }) => {
    const transfer = new DataTransfer()
    if (text !== undefined) transfer.setData('text/plain', text)
    if (png) {
      const bytes = Uint8Array.from(atob(png), character => character.charCodeAt(0))
      transfer.items.add(new File([bytes], 'pasted.png', { type: 'image/png' }))
    }
    element.dispatchEvent(new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true }))
  }, data)
}

const height = async (locator: Locator) => (await locator.boundingBox())?.height ?? 0
const top = async (locator: Locator) => (await locator.boundingBox())?.y ?? 0
const bottom = async (locator: Locator) => { const box = await locator.boundingBox(); return box ? box.y + box.height : 0 }

/** The composer's own scroller (CodeMirror's .cm-scroller) overflows and scrolls. */
const composerScrolls = (page: Page) => viewportOf(page).locator('.cm-scroller').evaluate(element =>
  element.scrollHeight > element.clientHeight + 1 && getComputedStyle(element).overflowY === 'auto')

/** Wheels over an element, as XCUITest's swipe scrolls the view under it. */
async function wheelOver(page: Page, locator: Locator, deltaY: number) {
  const box = (await locator.boundingBox())!
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.wheel(0, deltaY)
}

/** launchApp(defaultParent:): the suggestion folder is saved before the window opens. */
async function launch(playhouse: Playhouse, parent: string): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** app.terminate() and launchApp: the window closes and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: ElectronApplication, parent: string) {
  await app.close()
  return launch(playhouse, parent)
}

async function back(page: Page) {
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
}

/** openTask(named:) from the board or from another open task. */
async function open(page: Page, title: string) {
  if (await page.getByTestId('back-to-board-button').isVisible()) await back(page)
  await openTask(page, title)
  await expect(composerOf(page)).toBeVisible({ timeout: 15_000 })
}

/** openNewTaskConversation: New Task opens an empty conversation with its picker closed and its composer focused. */
async function openNewTaskConversation(page: Page) {
  await expect(page.getByTestId('new-task-button')).toBeEnabled({ timeout: 15_000 })
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'A new conversation should keep its repository picker closed.').toHaveCount(0)
  await expect(composerOf(page), 'A new conversation should focus the chat composer.').toBeFocused({ timeout: 10_000 })
}

/** chooseRepositorySuggestion: the header's picker filtered to `name`, then its suggestion. */
async function chooseRepositorySuggestion(page: Page, name: string) {
  if (!(await page.getByTestId('conversation-repository-search').count())) await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-search'), 'The conversation picker should be open before choosing a repository.').toBeVisible({ timeout: 5_000 })
  await searchInput(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type(name)
  const suggestion = page.getByTestId(`conversation-repository-suggestion-${name}`)
  await expect(suggestion, `No repository suggestion for ${name}.`).toBeVisible({ timeout: 10_000 })
  await suggestion.click()
  await expect(page.getByTestId(`conversation-repository-badge-${name}`), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
}

const DRAFT_BACK = 'test_task_prompt_draft_persists_after_back'
// case-contract: test_task_prompt_draft_persists_after_back | Creating a repository task leaves its selected branch pending while the composer automatically saves an unsent prompt as it is typed; clearing the composer clears the stored draft, backing out needs no Save button, and reopening restores the draft without creating a branch or worktree. Blank drafts cannot be stored, and invalid status changes are rejected without mutation. Backing out of an Untitled task with a draft reserves Generating title… on its card while the provider names it from the draft, then shows the generated title, with the draft still unsent and the task still in Backlog; a named task is not named again, and an emptied draft gives back Untitled task. If the title is renamed while delayed title generation is in flight, the late result is skipped, the renamed title persists, and diagnostics record the skip reason without prompt or title text. A prompt saved through the CLI without submitting is an unsent draft, so the composer shows it when the task is reopened. A send that fails before any turn starts, such as one into a folder that no longer exists, returns its prompt to the composer as the draft, clears the pending marker and leaves the task out of In Progress.
test('test_task_prompt_draft_persists_after_back', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.codexFixture('title-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await launch(playhouse, fixture.parent)
  try {
    await openNewTaskConversation(page)
    await chooseRepositorySuggestion(page, 'primary')
    const composer = composerOf(page)
    await expect(composer, 'Task creation should open its conversation immediately.').toBeVisible({ timeout: 10_000 })
    await expect(page.getByTestId('save-task-prompt-button'), 'Drafts should save automatically without a separate Save button.').toHaveCount(0)
    const initialTask = newestBoardTask(playhouse)
    const initialWorktree: Worktree | undefined = initialTask.repositoryWorktrees?.[0]
    expect(initialWorktree?.repositoryPath).toBe(fixture.primary)
    expect(initialWorktree?.branch).toBe('auto')
    expect(initialWorktree?.isPending).toBe(true)
    expect(initialWorktree?.worktreePath).toBe(fixture.primary)
    const taskID: string = initialTask.id
    const prompt = 'Please update the README and explain the change.'
    await composer.click()
    await page.keyboard.type(prompt)
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'The draft should persist while it is being typed.' }).toBe(prompt)
    await page.keyboard.press('ControlOrMeta+a')
    await page.keyboard.press('Backspace')
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'Clearing the composer should clear the persisted draft.' }).toBeNull()
    await page.keyboard.type(prompt)
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'Typing again should autosave the replacement draft.' }).toBe(prompt)
    await back(page)
    // Back names the Untitled task from its draft (task draft-title): the title generation is in flight.
    const titleReady = `${executable}.resolve-ready`
    const titleContinue = `${executable}.resolve-continue`
    await expect.poll(() => existsSync(titleReady), { timeout: 10_000, message: 'The real app-server fixture should confirm that title generation is in flight.' }).toBe(true)
    expect(record(playhouse, taskID).title, 'Back reserves the title while it is generated.').toBe('Generating title…')
    expect(newestBoardTask(playhouse).id).toBe(taskID)
    const response = record(playhouse, taskID)
    expect(response.savedPrompt).toBe(prompt)
    expect(response.status).toBe('Backlog')
    expect(playhouse.cliFailure('task', 'prompt', taskID, '--text', 'Changed', '--status', 'Not a status').code).toBe('invalid_argument')
    expect(playhouse.cliFailure('task', 'prompt', taskID, '--text', 'Changed', '--status', 'Done').code).toBe('invalid_argument')
    const unchanged = record(playhouse, taskID)
    expect(unchanged.savedPrompt).toBe(prompt)
    expect(unchanged.status).toBe('Backlog')

    playhouse.cli('task', 'rename', taskID, '--title', 'Stable draft title')
    writeFileSync(titleContinue, 'continue\n')
    await expect.poll(() => existsSync(titleReady), { timeout: 10_000, message: 'The fixture should finish the delayed title turn.' }).toBe(false)
    await expect.poll(() => record(playhouse, taskID).title, {
      timeout: 10_000, message: 'A late title response must not overwrite a title that was renamed while generation was pending.'
    }).toBe('Stable draft title')
    await expect.poll(() => taskEvents(playhouse, taskID).some(event => event.event === 'task.title_apply.skipped'), {
      timeout: 10_000, message: 'The late result should be logged as skipped after the user renames the task.'
    }).toBe(true)
    const titleEvents = taskEvents(playhouse, taskID)
    const skippedTitle = titleEvents.find(event => event.event === 'task.title_apply.skipped')
    expect(skippedTitle?.reason).toBe('title_changed')
    expect(skippedTitle?.currentTitleState).toBe('custom')
    expect(skippedTitle?.titleSource).toBe('codex')
    const serializedTitleEvents = JSON.stringify(titleEvents)
    expect(serializedTitleEvents.includes(prompt), 'Title diagnostics must not include conversation text.').toBe(false)
    expect(serializedTitleEvents.includes('Stable draft title'), 'Title diagnostics must not include a user-renamed title.').toBe(false)
    await open(page, 'Stable draft title')
    await expectComposer(page, prompt, 'Reopening should restore an unsent draft.')
    await back(page)
    // A prompt written through the CLI without submitting is the composer's unsent draft too.
    playhouse.cli('task', 'prompt', taskID, '--text', 'Written by the CLI.')
    await open(page, 'Stable draft title')
    await expectComposer(page, 'Written by the CLI.', 'A prompt saved through the CLI without submitting should appear in the composer.')
    await attachScreenshot(page, DRAFT_BACK, 'Prompt written through the CLI is restored to the composer')
    await back(page)
    expect(record(playhouse, taskID).title, 'Returning with the saved draft should not restart title generation.').toBe('Stable draft title')
    await attachScreenshot(page, DRAFT_BACK, 'Unsent task prompt is saved after returning to backlog')

    // Back names another Untitled task from its draft: its card shows the reserved title with a
    // spinner while the provider generates it, then the generated title, and the draft stays unsent.
    const namedID = playhouse.createTaskFixture('Untitled task', { roots: [fixture.primary] })
    const namedDraft = 'Name this task from its unsent draft.'
    await open(page, 'Untitled task')
    await composerOf(page).click()
    await page.keyboard.press('ControlOrMeta+a')
    await page.keyboard.type(namedDraft)
    await expect.poll(() => savedPrompt(playhouse, namedID), { timeout: 10_000, message: 'The draft autosaves before Back.' }).toBe(namedDraft)
    await back(page)
    const namedTitle = page.getByTestId(`task-title-${namedID}`)
    await expect(namedTitle, 'Back shows the reserved title on the card while it is generated.').toContainText('Generating title…', { timeout: 10_000 })
    await expect(namedTitle.locator('[data-atom="Spinner"]'), 'The reserved title shows its spinner.').toBeVisible()
    await expect.poll(() => existsSync(titleReady), { timeout: 10_000, message: 'The draft title is generated by the provider in the background.' }).toBe(true)
    await attachElementScreenshot(namedTitle, DRAFT_BACK, 'Back reserves the title while it is generated')
    writeFileSync(titleContinue, 'continue\n')
    await expect(namedTitle, 'The generated title replaces the reservation on the card.').toContainText('Generated fixture title', { timeout: 15_000 })
    await expect(namedTitle.locator('[data-atom="Spinner"]')).toHaveCount(0)
    const named = record(playhouse, namedID)
    expect(named.savedPrompt, 'Naming keeps the draft unsent.').toBe(namedDraft)
    expect(named.status, 'Naming a draft starts no turn.').toBe('Backlog')
    await attachScreenshot(page, DRAFT_BACK, 'Back names an untitled task from its draft')

    // A send that fails before any turn starts returns its prompt to the composer as the draft.
    const goneRoot = join(fixture.parent, 'failed-send-root')
    mkdirSync(goneRoot, { recursive: true })
    const failedTaskID = playhouse.createTaskFixture('Failed send draft', { roots: [goneRoot] })
    rmSync(goneRoot, { recursive: true, force: true })
    const failedPrompt = 'Send this to a folder that is gone.'
    expect(playhouse.cliFailure('conversation', 'send', failedTaskID, '--message', failedPrompt).status).toBe(1)
    const returnedRecord = record(playhouse, failedTaskID)
    expect(returnedRecord.hasUnsentDraft, 'A send that never started a turn returns its prompt as the draft.').toBe(true)
    expect(returnedRecord.savedPrompt).toBe(failedPrompt)
    expect(returnedRecord.pendingSubmittedPrompt ?? null).toBeNull()
    expect(returnedRecord.status).not.toBe('In Progress')
    await open(page, 'Failed send draft')
    await expectComposer(page, failedPrompt, 'A prompt whose send never started a turn should be back in the composer.')
    await attachScreenshot(page, DRAFT_BACK, 'Prompt from a send that never started is back in the composer')
    await back(page)
    await open(page, 'Stable draft title')
    await expectComposer(page, 'Written by the CLI.', 'Switching conversations keeps each task\'s own draft.')
    await attachScreenshot(page, DRAFT_BACK, 'First draft after switching conversations')
    await attachElementScreenshot(composerOf(page), DRAFT_BACK, 'Restored draft in the composer')
  } finally {
    // Never leave a title generation waiting on the fixture.
    writeFileSync(`${executable}.resolve-continue`, 'continue\n')
  }
})

const ACTIVE_DRAFT = 'test_composer_draft_autosaves_during_active_turn'
// case-contract: test_composer_draft_autosaves_during_active_turn | Composer text typed while the agent responds is autosaved as an unsent draft together with its attached image, without ending the turn's submitted prompt or changing its status, and malformed draft images fail validation without changing the draft. A follow-up queued from elsewhere and dispatched after the turn does not replace the draft, which stays saved after the turn ends and is restored to the composer with its image after navigating away and after an app restart. Text steered or queued from the composer leaves the saved draft and does not reappear after the turn, and sending the draft clears it, its images leaving once the turn starts. A submitted prompt whose turn never started returns to the composer with its images, together with the draft typed after it. Draft clears record previous and stored byte counts without draft content, and revision-guarded composer clears correlate the queue handoff with the store write.
test('test_composer_draft_autosaves_during_active_turn', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.codexFixture('draft-serial-success-wait')
  for (const suffix of ['resolve-ready', 'resolve-continue', 'serial-first-turn', 'serial-second-turn-started', 'history', 'reject-next-steer']) {
    rmSync(`${executable}.${suffix}`, { force: true })
  }
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  let { app, page } = await launch(playhouse, fixture.parent)
  const title = 'Draft beside an active turn'
  const taskID = playhouse.createTaskFixture(title, { roots: [fixture.primary] })
  await open(page, title)
  // The native case waits for model-prompt, the empty conversation's prompt, before typing: the
  // composer takes typing once the conversation's history has loaded and it is enabled.
  await expect(page.getByTestId('conversation-scroll-view'), 'Conversation history should finish loading before the composer is used.').toBeAttached({ timeout: 15_000 })
  await expect(composerOf(page)).toHaveAttribute('contenteditable', 'true', { timeout: 15_000 })
  const firstPrompt = 'Start the turn the draft is typed beside.'
  const steeredText = 'Steer this into the running turn.'
  const queuedText = 'Queue this follow-up for after the turn.'
  const typedDraft = 'Typed while the agent responds; keep me after the turn.'
  await replaceComposer(page, firstPrompt)
  await page.getByTestId('send-message-button').click()
  const ready = `${executable}.resolve-ready`, release = `${executable}.resolve-continue`
  await waitForFile(ready, 15_000, 'The fixture should hold the turn active while the draft is typed.')
  try {
    // Steered and queued text leaves the composer and the saved draft at once.
    await composerOf(page).click()
    await page.keyboard.type(steeredText)
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'Text typed during a turn should autosave.' }).toBe(steeredText)
    await page.keyboard.press('ControlOrMeta+Enter')
    await expect(transcriptMessage(page, steeredText), 'Command-Return should steer the running turn.').toBeAttached({ timeout: 10_000 })
    await expectComposer(page, '', 'Steering empties the composer.')
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'A steered draft should leave the saved draft.' }).toBeNull()
    await page.keyboard.type(queuedText)
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000 }).toBe(queuedText)
    await page.getByTestId('composer-queue-message-button').click()
    await expectComposer(page, '', 'Queue should save the follow-up and clear the composer.')
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'A queued draft should leave the saved draft.' }).toBeNull()

    // The daemon's metadata-only write trace: the queue handoff's guarded clear expected the
    // queued draft's revision, stored nothing and records byte counts, never the text.
    const queuedBytes = String(Buffer.byteLength(queuedText, 'utf8'))
    const recordsQueuedClear = () => taskEvents(playhouse, taskID).some(event =>
      event.event === 'task.draft.write.succeeded' && event.storedDraftBytes === '0' && event.previousDraftBytes === queuedBytes
      && event.expectedRevision !== undefined && event.expectedRevision === event.previousRevision
      && !Object.values(event).some(value => String(value).includes(queuedText)))
    await expect.poll(recordsQueuedClear, { timeout: 10_000, message: 'The metadata-only write trace records the guarded clear after the queue handoff.' }).toBe(true)
    // The window's half: the queue handoff's composer.draft write_requested (origin queue_accepted)
    // names the store write by its writeRevision and expected the queued draft's revision.
    const linksQueuedClear = () => {
      const events = taskEvents(playhouse, taskID)
      const write = events.filter(event => event.event === 'composer.draft' && event.action === 'write_requested' && event.origin === 'queue_accepted').at(-1)
      if (!write?.writeRevision || !write.expectedRevision) return false
      return events.some(event => event.event === 'task.draft.write.succeeded' && event.writeRevision === write.writeRevision
        && event.previousRevision === write.expectedRevision && event.storedDraftBytes === '0' && event.previousDraftBytes === queuedBytes
        && !Object.values(event).some(value => String(value).includes(queuedText)))
        && !Object.values(write).some(value => String(value).includes(queuedText))
    }
    await expect.poll(linksQueuedClear, { timeout: 10_000, message: 'The metadata-only write trace links the queue handoff to the stored clear.' }).toBe(true)

    await composerOf(page).click()
    await page.keyboard.type(typedDraft)
    await paste(page, { png: onePixelPNG })
    await expect(pendingImages(page)).toBeVisible({ timeout: 5_000 })
    await expect.poll(() => {
      const current = record(playhouse, taskID)
      return current.savedPrompt === typedDraft && current.hasUnsentDraft === true && (current.draftImageDataURLs ?? []).length === 1
    }, { timeout: 10_000, message: 'Text and image typed while the agent responds should autosave together.' }).toBe(true)
    const running = record(playhouse, taskID)
    expect(running.status, "Autosaving a draft must not change the running task's status.").toBe('In Progress')
    expect(running.pendingSubmittedPrompt, "Autosaving a draft must not end the turn's submitted prompt.").toBe(firstPrompt)
    const invalidImage = join(playhouse.dataDirectory, 'invalid-draft.png')
    writeFileSync(invalidImage, 'not an image')
    expect(playhouse.cliFailure('task', 'draft', taskID, '--text', 'Bad image', '--image', invalidImage).code).toBe('invalid_argument')
    const validImage = join(playhouse.dataDirectory, 'valid-draft.png')
    writeFileSync(validImage, Buffer.from(onePixelPNG, 'base64'))
    const excessImages = Array.from({ length: 9 }, () => ['--image', validImage]).flat()
    expect(playhouse.cliFailure('task', 'draft', taskID, '--text', 'Too many images', ...excessImages).code).toBe('invalid_argument')
    expect(savedPrompt(playhouse, taskID), 'A rejected draft must leave the saved draft unchanged.').toBe(typedDraft)
    await attachScreenshot(page, ACTIVE_DRAFT, 'Draft and image typed while the agent responds')
    await attachElementScreenshot(page.getByTestId('chat-composer'), ACTIVE_DRAFT, 'Composer with the draft and image during the turn')

    await back(page)
    await open(page, title)
    await expectComposer(page, typedDraft, 'Reopening during the turn should restore the draft typed beside it.')
    await expect(pendingImages(page), 'Reopening during the turn should restore the draft image.').toBeVisible({ timeout: 5_000 })
    // Leaving right after typing, before the autosave delay, must still save the text.
    const fullDraft = typedDraft + ' Added just before leaving.'
    await composerOf(page).click()
    await page.keyboard.press(documentEnd)
    await page.keyboard.type(' Added just before leaving.')
    await back(page)
    await expect.poll(() => savedPrompt(playhouse, taskID), { timeout: 10_000, message: 'Going back mid-turn should save text typed just before leaving.' }).toBe(fullDraft)
    await open(page, title)
    await expectComposer(page, fullDraft, 'Reopening should restore text typed just before leaving.')

    // The turn ends and the queued follow-up dispatches while the task is closed.
    await back(page)
    writeFileSync(release, 'release\n')
    await expect.poll(() => {
      const current = record(playhouse, taskID)
      const queue = playhouse.cli<any[]>('conversation', 'queue-list', taskID) ?? []
      return current.status !== 'In Progress' && (current.pendingSubmittedPrompt ?? null) === null && queue.length === 0
    }, { timeout: 30_000, message: 'The turn and its queued follow-up should finish.' }).toBe(true)
    const settled = record(playhouse, taskID)
    expect(settled.savedPrompt, 'A dispatched follow-up must not replace the unsent draft.').toBe(fullDraft)
    expect((settled.draftImageDataURLs ?? []).length).toBe(1)
    await open(page, title)
    await expect(transcriptMessage(page, queuedText), 'The queued follow-up should have run as its own turn.').toBeAttached({ timeout: 15_000 })
    await expectComposer(page, fullDraft, 'Reopening after the turn must restore the draft, not an empty or steered one.')
    await expect(pendingImages(page), 'Reopening after the turn should restore the draft image.').toBeVisible()
    await attachScreenshot(page, ACTIVE_DRAFT, 'Draft restored after the turn ends')

    ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
    await open(page, title)
    await expectComposer(page, fullDraft, 'The draft typed during the turn should survive an app restart.', 15_000)
    await expect(pendingImages(page), 'The draft image should survive an app restart.').toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, ACTIVE_DRAFT, 'Draft restored after restarting the app')

    await expect(page.getByTestId('send-message-button')).toBeEnabled({ timeout: 10_000 })
    await page.getByTestId('send-message-button').click()
    await expect(transcriptMessage(page, fullDraft), 'Sending should deliver the restored draft.').toBeAttached({ timeout: 15_000 })
    await expect.poll(() => {
      const current = record(playhouse, taskID)
      return current.hasUnsentDraft === false && (current.draftImageDataURLs ?? []).length === 0
    }, { timeout: 15_000, message: 'Sending the draft should clear the saved draft.' }).toBe(true)
    await expect.poll(() => record(playhouse, taskID).status, { timeout: 30_000 }).not.toBe('In Progress')
    await back(page)
    await open(page, title)
    await expect(transcriptMessage(page, fullDraft)).toBeAttached({ timeout: 15_000 })
    expect(await composerText(page), 'A sent draft must not return to the composer.').toBe('')
    await expect(pendingImages(page), 'A sent draft image must not return to the composer.').toHaveCount(0)
    await attachScreenshot(page, ACTIVE_DRAFT, 'Sent draft leaves the composer empty')

    // An image-only send leaves the composer and the saved draft too.
    await composerOf(page).click()
    await paste(page, { png: onePixelPNG })
    await expect(pendingImages(page)).toBeVisible({ timeout: 5_000 })
    await expect.poll(() => draftImages(playhouse, taskID).length, { timeout: 10_000, message: 'An attached image should autosave.' }).toBe(1)
    await expect(page.getByTestId('send-message-button')).toBeEnabled({ timeout: 10_000 })
    await page.getByTestId('send-message-button').click()
    await expect.poll(() => {
      const current = record(playhouse, taskID)
      return current.hasUnsentDraft === false && (current.draftImageDataURLs ?? []).length === 0 && current.status !== 'In Progress'
    }, { timeout: 30_000, message: 'An image-only send should clear its image from the saved draft.' }).toBe(true)
    await back(page)
    await open(page, title)
    // The reopened transcript pins the latest turn, the image-only send.
    const transcriptImages = page.locator('[data-testid^="chat-image-"]:not([data-testid="chat-image-full-size"]), [data-testid^="deferred-chat-image-"]')
    await expect(transcriptImages.first(), 'The image-only send should appear in the transcript.').toBeAttached({ timeout: 15_000 })
    expect(await composerText(page)).toBe('')
    await expect(pendingImages(page), 'A sent image-only draft must not return to the composer.').toHaveCount(0)

    const neverStarted = 'Draft beside a turn that never started'
    const neverStartedID = playhouse.createTaskFixture(neverStarted, { roots: [fixture.primary] })
    const submitted = 'Submitted before Playhouse restarted.'
    const laterDraft = 'Typed after sending, before the restart.'
    playhouse.cliWith({ PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN: '1' }, 'task', 'prompt', neverStartedID, '--text', submitted, '--status', 'In Progress', '--submitted', 'true')
    playhouse.cli('task', 'draft', neverStartedID, '--text', laterDraft)
    await open(page, neverStarted)
    await expectComposer(page, `${submitted}\n\n${laterDraft}`, 'A prompt whose turn never started should return to the composer with the draft typed after it.', 15_000)
    expect(record(playhouse, neverStartedID).status).toBe('Waiting Response')
    await expect(transcriptMessage(page, submitted), 'A never-started prompt returns as a draft, not as a sent message.').toHaveCount(0)
    await expect(page.getByTestId('pause-response-button'), 'A recovered never-started prompt leaves no turn running.').toHaveCount(0)
    await expect(page.getByTestId('send-message-button'), 'A recovered never-started prompt can be sent again.').toBeEnabled({ timeout: 5_000 })
    await attachScreenshot(page, ACTIVE_DRAFT, 'Never-started prompt returns with the later draft')

    const neverStartedImage = 'Image prompt whose turn never started'
    const neverStartedImageID = playhouse.createTaskFixture(neverStartedImage, { roots: [fixture.primary] })
    playhouse.cliWith({ PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN: '1' }, 'task', 'prompt', neverStartedImageID, '--text', submitted, '--image', validImage,
      '--status', 'In Progress', '--submitted', 'true')
    await open(page, neverStartedImage)
    await expectComposer(page, submitted, 'A never-started prompt should return to the composer.', 15_000)
    await expect(pendingImages(page), 'A never-started prompt should return with its image.').toBeVisible({ timeout: 5_000 })
    await expect(transcriptMessage(page, submitted), 'A never-started prompt returns as a draft, not as a sent message.').toHaveCount(0)
    await expect(page.getByTestId('pause-response-button'), 'A recovered never-started prompt leaves no turn running.').toHaveCount(0)
    await expect(page.getByTestId('send-message-button'), 'A recovered never-started prompt can be sent again.').toBeEnabled({ timeout: 5_000 })
    await attachScreenshot(page, ACTIVE_DRAFT, 'Never-started prompt returns with its image')
  } finally {
    writeFileSync(release, 'release\n')
  }
})

const LIVE_CONTROLS = 'test_conversation_composer_rejects_blank_and_supports_live_turn_controls'
// case-contract: test_conversation_composer_rejects_blank_and_supports_live_turn_controls | Shift+Enter inserts a newline at the caret without sending and Return submits; multiline drafts persist, expand to the editor limit, remain scrollable and editable across reopening, and submitted prompts persist in history. In the UI the transcript's scroller stays hidden while the pointer is over the composer, shows at a subdued opacity only while the transcript is hovered, and hides again when the pointer leaves. As content is typed in short increments through successive wrapped lines after a line break, the newest insertion remains inside the visible composer viewport while its internal document follows the caret without scrolling backward. Typed straight quotes, apostrophes, and double hyphens stay literal rather than being substituted. Blank drafts cannot be sent or stored. Sending requires a configured repository root, while a task with no selected repository can still be sent as standalone. If a submitted prompt has no Codex thread or active send reservation after restart, the task returns to Waiting Response, clears its pending marker, preserves the draft, and returns it to the composer. Sending to an Untitled auto-branch task derives its branch from the generated title or prompt fallback before preparing the worktree and starting the conversation; if it is concurrently renamed while title generation is pending, the custom title determines the auto branch. A standalone Untitled task starts and persists its provider thread while background title generation is still pending. Stop is enabled as soon as the message is sent, while the turn is still launching and not yet interruptible. Diagnostics correlate title generation with the task and thread while excluding prompt and title text. Queued follow-ups persist with task and thread identity, dispatch after a completed turn, and remain visible for explicit retry after interruption.
test('test_conversation_composer_rejects_blank_and_supports_live_turn_controls', async ({ playhouse }) => {
  // This long case covers several restarts and title-generation flows.
  test.setTimeout(480_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  let { app, page } = await launch(playhouse, fixture.parent)
  const longDraftTaskID = playhouse.createTaskFixture('Blank message', { roots: [fixture.primary] })
  const longDraft = '# Inspect subagents\n' + 'Review child activity and preserve the complete result.\n'.repeat(160)
  playhouse.cli('task', 'prompt', longDraftTaskID, '--text', longDraft)
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  await open(page, 'Blank message')
  const draftEditor = composerOf(page)
  const editorViewport = viewportOf(page)
  await expect(draftEditor).toBeVisible({ timeout: 5_000 })
  // The native composer is a multiline NSTextView; this one is a multiline text box.
  await expect(draftEditor, 'The composer should be a multiline text area.').toHaveAttribute('role', 'textbox')
  await expect(draftEditor).toHaveAttribute('aria-multiline', 'true')
  await expectComposer(page, longDraft, 'The saved long draft should return after restarting.', 5_000)
  await expect.poll(() => height(editorViewport), { timeout: 5_000, message: 'Opening a saved long draft must expand to the 12-line viewport immediately, before typing.' })
    .toBeGreaterThanOrEqual(205)
  expect(await height(editorViewport), 'A long draft must not expand the editor beyond its 12-line viewport cap.').toBeLessThanOrEqual(216)
  await attachScreenshot(page, LIVE_CONTROLS, 'Long saved draft expands the native composer')
  const draftTopPosition = await top(draftEditor)
  await wheelOver(page, editorViewport, 300)
  expect(await composerScrolls(page), "Scrolling overflow must expose the composer's own scroller.").toBe(true)
  await expect.poll(() => top(draftEditor), { timeout: 5_000, message: 'Scrolling down must reveal later draft content.' }).toBeLessThan(draftTopPosition - 20)
  const draftLowerPosition = await top(draftEditor)
  await wheelOver(page, editorViewport, -200)
  await expect.poll(() => top(draftEditor), { timeout: 5_000, message: 'Scrolling up must reveal earlier draft content.' }).toBeGreaterThan(draftLowerPosition + 20)
  // The editor's document is taller than its viewport, so the click goes to the visible viewport.
  await editorViewport.click()
  await page.keyboard.press(documentEnd)
  await page.keyboard.type('Edited after reopening.')
  const editedDraft = longDraft + 'Edited after reopening.'
  await expectComposer(page, editedDraft, 'The reopened long draft must respond to editing.', 5_000)
  const documentTopBeforeLineBreak = await top(draftEditor)
  await page.keyboard.press('Shift+Enter')
  let typedAfterLineBreak = ''
  let previousDocumentTop = documentTopBeforeLineBreak
  // No trailing space: autosave trims the draft, as it does to tell a blank draft apart.
  const wrapText = 'First characters stay visible across wrapped lines. '.repeat(3).trim()
  // A word at a time keeps several checkpoints on every wrapped line; a scroll back that hides
  // the caret stays wrong after it happens, so the next checkpoint still sees it.
  const wrapWords = wrapText.split(' ')
  const wrapChunks = wrapWords.map((word, index) => word + (index === wrapWords.length - 1 ? '' : ' '))
  for (const chunk of wrapChunks) {
    await page.keyboard.type(chunk)
    typedAfterLineBreak += chunk
    await expect.poll(async () => (await composerText(page)).endsWith(typedAfterLineBreak), {
      timeout: 5_000, message: 'Each increment after a line break must remain present in the composer.'
    }).toBe(true)
    const currentDocumentTop = await top(draftEditor)
    expect(currentDocumentTop, 'Typing through successive wrapped lines must not scroll the document back and hide the newest characters.')
      .toBeLessThanOrEqual(previousDocumentTop + 2)
    const insertionPointY = (await bottom(draftEditor)) - 5
    const viewportBox = (await editorViewport.boundingBox())!
    expect(insertionPointY, 'The newest insertion must remain below the visible viewport’s top edge at every wrap checkpoint.').toBeGreaterThanOrEqual(viewportBox.y)
    expect(insertionPointY, 'The newest insertion must remain inside the visible viewport at every wrap checkpoint.').toBeLessThanOrEqual(viewportBox.y + viewportBox.height + 2)
    previousDocumentTop = currentDocumentTop
  }
  expect(previousDocumentTop, 'The composer’s internal document must follow the caret as wrapped content grows.').toBeLessThan(documentTopBeforeLineBreak - 20)
  const lineBreakDraft = editedDraft + '\n' + typedAfterLineBreak
  await expect.poll(() => savedPrompt(playhouse, longDraftTaskID), { timeout: 10_000 }).toBe(lineBreakDraft)
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title'), 'Back must remain responsive after editing a long draft.').toBeVisible({ timeout: 5_000 })
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  await open(page, 'Blank message')
  await expectComposer(page, lineBreakDraft, 'The saved draft should return after restarting.', 5_000)
  await expect.poll(() => height(viewportOf(page)), { timeout: 5_000, message: 'The editor must also expand to its 12-line viewport after restarting with a saved draft.' })
    .toBeGreaterThanOrEqual(205)
  const composer = composerOf(page)
  const viewport = viewportOf(page)
  await viewport.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('Short')
  const shortened = await expect.poll(() => height(viewport), { timeout: 5_000 }).toBeLessThan(60).then(() => true, () => false)
  if (!shortened) await attachScreenshot(page, LIVE_CONTROLS, 'Composer after shortening a saved long draft')
  expect(shortened, `Shortening the draft should shrink the editor; viewport=${await height(viewport)}`).toBe(true)
  const shortHeight = await height(viewport)
  await page.keyboard.press('ControlOrMeta+a')
  // Pasted rather than typed, as the native case does to keep its time budget.
  await paste(page, { text: 'Wrapped text without a newline. '.repeat(30) })
  await expect.poll(() => height(viewport), { timeout: 5_000, message: 'Wrapping must grow the editor without explicit newlines.' }).toBeGreaterThan(shortHeight + 20)
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await expect.poll(() => savedPrompt(playhouse, longDraftTaskID), { timeout: 10_000 }).toBeNull()
  const sendButton = page.getByTestId('send-message-button')
  const modelPicker = page.getByTestId('model-picker-menu')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await expect(modelPicker, 'The composer should show the selected model next to its send controls.').toBeVisible({ timeout: 10_000 })
  const availableModels: { id?: string; name?: string }[] = playhouse.cli('conversation', 'models', longDraftTaskID).models
  const modelLabel = (await modelPicker.getAttribute('data-accessibility-value')) || (await modelPicker.getAttribute('aria-label')) || ''
  const selectedModelValue = modelLabel.split(', effort:')[0].replace('Model: ', '').trim()
  expect(availableModels.some(model => [model.name, model.id].some(value => (value ?? '').toLowerCase() === selectedModelValue.toLowerCase())),
    `The selected composer model '${selectedModelValue}' should match an available Codex model: ${JSON.stringify(availableModels)}.`).toBe(true)
  await expect(sendButton).toBeDisabled()
  await composer.click()
  // Typed punctuation must reach the draft literally: smart quotes or an em dash would change
  // the prompt the provider receives.
  const literalPunctuation = 'Use "straight" quotes -- it\'s literal'
  await page.keyboard.type(literalPunctuation)
  expect(await composerText(page), 'The composer must not substitute smart quotes or dashes for typed punctuation.').toBe(literalPunctuation)
  await expect.poll(() => savedPrompt(playhouse, longDraftTaskID), { timeout: 10_000, message: 'The saved draft must keep the typed punctuation literal.' })
    .toBe(literalPunctuation)
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await expectComposer(page, '', 'Clearing empties the composer.', 5_000)
  await page.keyboard.type('First line')
  await page.keyboard.press('Shift+Enter')
  await expect.poll(() => height(viewport), { timeout: 5_000, message: 'The composer should reserve the empty caret line immediately after a trailing newline.' })
    .toBeGreaterThan(shortHeight)
  expect(await composerText(page), 'The trailing newline should remain in the editor before text is entered on the next line.').toBe('First line\n')
  await page.keyboard.type('Second line')
  expect(await composerText(page), 'Shift+Enter should add a line without submitting the composer.').toBe('First line\nSecond line')
  await expect.poll(() => height(viewport), { timeout: 5_000 }).toBeGreaterThan(shortHeight)
  const twoLineHeight = await height(viewport)
  for (let index = 3; index <= 5; index++) {
    await page.keyboard.press('Shift+Enter')
    await page.keyboard.type(`Line ${index}`)
  }
  await expect.poll(() => height(viewport), { timeout: 5_000 }).toBeGreaterThan(twoLineHeight)
  const fiveLineHeight = await height(viewport)
  for (let index = 6; index <= 9; index++) {
    await page.keyboard.press('Shift+Enter')
    await page.keyboard.type(`Line ${index}`)
  }
  await expect.poll(() => height(viewport), { timeout: 5_000, message: 'The visible composer should grow as a draft gains lines.' }).toBeGreaterThan(twoLineHeight)
  await expect.poll(() => height(viewport), { timeout: 5_000, message: 'The visible composer should expand beyond the previous five-line limit.' }).toBeGreaterThan(fiveLineHeight)
  for (let index = 10; index <= 12; index++) {
    await page.keyboard.press('Shift+Enter')
    await page.keyboard.type(`Line ${index}`)
  }
  const twelveLineHeight = await height(viewport)
  for (let index = 13; index <= 15; index++) {
    await page.keyboard.press('Shift+Enter')
    await page.keyboard.type(`Line ${index}`)
  }
  const expectedLongDraft = ['First line', 'Second line', ...Array.from({ length: 13 }, (_, n) => `Line ${n + 3}`)].join('\n')
  expect(await height(viewport), 'The composer should stop growing at its 12-line limit and scroll the remaining draft.').toBeLessThanOrEqual(twelveLineHeight + 2)
  expect(await composerText(page), 'The composer should retain all lines after reaching its scroll limit.').toBe(expectedLongDraft)
  await attachElementScreenshot(page.getByTestId('chat-composer'), LIVE_CONTROLS, 'Composer at its twelve-line limit')
  await expect(page.getByTestId('conversation-scroll-view'), 'The transcript should expose its scroll view for reading the full conversation.').toBeAttached()
  await expect(sendButton).toBeEnabled()
  expect(historyCount(playhouse, longDraftTaskID, 'messages'), 'Adding a line must not send a conversation message.').toBe(0)
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('BeforeAfter')
  await page.keyboard.press(lineStart)
  for (let step = 0; step < 6; step++) await page.keyboard.press('ArrowRight')
  await page.keyboard.press('Shift+Enter')
  expect(await composerText(page), 'Shift+Return must insert at the caret, not append to the draft.').toBe('Before\nAfter')
  expect(historyCount(playhouse, longDraftTaskID, 'messages')).toBe(0)
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('   ')
  await expect(sendButton, 'Whitespace-only messages must not be sent.').toBeDisabled()

  const taskID = longDraftTaskID
  expect(playhouse.cliFailure('task', 'prompt', taskID, '--text', 'Invalid submitted prompt', '--submitted', 'true').code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'prompt', taskID, '--text', ' ', '--status', 'In Progress', '--submitted', 'true').code).toBe('invalid_argument')
  expect(playhouse.cliFailure('conversation', 'send', taskID, '--message', ' ').code).toBe('invalid_argument')
  expect(historyCount(playhouse, taskID, 'activities')).toBe(0)
  expect(historyCount(playhouse, taskID, 'messages')).toBe(0)

  // Title generation for an Untitled auto-branch task sent from the composer.
  const titleFixture = playhouse.codexFixture('title-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = titleFixture
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  const titleTaskID: string = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--repo', fixture.primary).id
  expect(repositoryRecord(playhouse, titleTaskID, fixture.primary)?.branch).toBe('auto')
  expect(repositoryRecord(playhouse, titleTaskID, fixture.primary)?.isPending).toBe(true)
  await open(page, 'Untitled task')
  const titlePrompt = 'Transcript entry ' + 'Readable chat content for scrolling. '.repeat(40).trim()
  await composerOf(page).click()
  await paste(page, { text: titlePrompt }) // Typing 1,500 characters exceeds the case budget.
  await page.keyboard.press('Enter')
  try {
    await waitForFile(`${titleFixture}.resolve-ready`, 15_000, 'The title fixture should hold the task in its title-pending state.')
    expect(record(playhouse, titleTaskID).title).toBe('Generating title…')
    expect(record(playhouse, titleTaskID).savedPrompt).toBe(titlePrompt)
    expect(record(playhouse, titleTaskID).pendingSubmittedPrompt).toBe(titlePrompt)
    const backButton = page.getByTestId('back-to-board-button')
    await expect(backButton, 'Back should become available after the submitted prompt and title placeholder are persisted.').toBeEnabled({ timeout: 5_000 })
    await backButton.click()
    const titleTaskCard = page.locator(`[data-testid="task-card-${titleTaskID}" i]`)
    await expect(titleTaskCard).toBeVisible({ timeout: 10_000 })
    expect(record(playhouse, titleTaskID).title, 'The board should retain the title placeholder while title generation is pending.').toBe('Generating title…')
    await titleTaskCard.click()
    await expect(page.locator('[data-testid="task-view-title"], [data-testid="task-title-generating"]').first(),
      'The active title-pending task should reopen from the board.').toBeVisible({ timeout: 10_000 })
    await expect(composerOf(page)).toBeVisible({ timeout: 10_000 })
    expect(await composerText(page), 'A submitted prompt must not reappear as a draft after returning during title generation.').toBe('')
    const promptBubbles = page.locator('[data-testid^="user-message-"]')
    await expect(promptBubbles.first(), 'The submitted prompt should remain visible as a conversation message after reopening.').toBeAttached({ timeout: 5_000 })
    await expect(promptBubbles, 'The submitted prompt should render as exactly one user bubble after reopening.').toHaveCount(1, { timeout: 5_000 })
    await expect(page.getByTestId('pause-response-button'), 'The reopened task should retain its active-send controls while the Codex thread is being prepared.').toBeVisible()
    await expect(page.getByTestId('pause-response-button'), 'Stop must work while the turn is still launching, before Codex has an interruptible turn.').toBeEnabled()
    await expect(page.getByTestId('send-message-button'), 'A second message must not be sent while the submitted prompt is still active.').toHaveCount(0)
    await attachScreenshot(page, LIVE_CONTROLS, 'Stop is enabled while the turn launches and the title is generated')
  } finally {
    writeFileSync(`${titleFixture}.resolve-continue`, 'continue\n')
  }
  await expect.poll(() => record(playhouse, titleTaskID).title, {
    timeout: 20_000, message: 'Sending a prompt from an empty task should persist the Codex-generated title.'
  }).toBe('Generated fixture title')
  await expect.poll(() => {
    const repository = repositoryRecord(playhouse, titleTaskID, fixture.primary)
    return (repository?.branch ?? '').startsWith('generated-fixture-title') && repository?.isPending === false
  }, { timeout: 20_000, message: 'The auto worktree should use the generated task title.' }).toBe(true)
  const generatedTitleBranch = repositoryRecord(playhouse, titleTaskID, fixture.primary)!.branch!
  git(fixture.primary, 'show-ref', '--verify', '--quiet', `refs/heads/${generatedTitleBranch}`)
  await expect.poll(() => taskEvents(playhouse, titleTaskID).some(event => event.event === 'task.title_apply.succeeded'), {
    timeout: 10_000, message: 'The generated title application should be logged.'
  }).toBe(true)
  expect(record(playhouse, titleTaskID).savedPrompt).toBe(titlePrompt)
  const titleEvents = taskEvents(playhouse, titleTaskID)
  const generationStarted = titleEvents.find(event => event.event === 'task.title_generation.started')
  const generationSucceeded = titleEvents.find(event => event.event === 'task.title_generation.succeeded')
  const titleApplied = titleEvents.find(event => event.event === 'task.title_apply.succeeded')
  expect(generationStarted).toBeTruthy()
  expect(generationSucceeded).toBeTruthy()
  expect(generationStarted!.threadID).toBe(generationSucceeded!.threadID)
  expect(String(generationStarted!.threadID ?? '')).not.toBe('')
  expect(String(generationSucceeded!.threadID ?? '')).not.toBe('')
  expect(titleApplied!.titleSource).toBe('codex')
  const serializedTitleEvents = JSON.stringify(titleEvents)
  expect(serializedTitleEvents.includes(titlePrompt), 'Title diagnostics must not include conversation text.').toBe(false)
  expect(serializedTitleEvents.includes('Generated fixture title'), 'Title diagnostics must not include generated title text.').toBe(false)
  const transcriptScrollView = page.getByTestId('conversation-scroll-view')
  const longPromptMessage = page.locator('[data-testid^="user-message-"][aria-label^="Transcript entry Readable chat content"]').first()
  await expect(longPromptMessage, 'The full long prompt should remain present in conversation history.').toBeAttached({ timeout: 5_000 })
  await expect.poll(() => transcriptScrollView.evaluate(element => element.scrollHeight > element.clientHeight + 1), {
    timeout: 5_000, message: 'An overflowing transcript should scroll.'
  }).toBe(true)
  const latestPosition = await top(longPromptMessage)
  await wheelOver(page, transcriptScrollView, -300)
  await expect.poll(() => top(longPromptMessage), { timeout: 5_000, message: 'Scrolling up should reveal earlier content in the long message.' })
    .toBeGreaterThan(latestPosition + 20)
  const earlierPosition = await top(longPromptMessage)
  await wheelOver(page, transcriptScrollView, 300)
  await expect.poll(() => top(longPromptMessage), { timeout: 5_000, message: 'Scrolling down should return to later content in the long message.' })
    .toBeLessThan(earlierPosition - 20)
  await assertScrollerRevealsOnlyOnHover(page, transcriptScrollView, composerOf(page), 'transcript')
  await attachScreenshot(page, LIVE_CONTROLS, 'Long submitted prompt stays in the scrollable transcript')
  playhouse.cli('task', 'rename', titleTaskID, '--title', 'Generated title success')
  await back(page)

  // A standalone Untitled task persists its provider thread while its background title is pending.
  const activeTitleFixture = playhouse.codexFixture('root-title-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = activeTitleFixture
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  const activeReady = `${activeTitleFixture}.resolve-ready`, activeContinue = `${activeTitleFixture}.resolve-continue`
  const standaloneTitleTaskID: string = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--root', fixture.primary).id
  await open(page, 'Untitled task')
  await composerOf(page).click()
  await page.keyboard.type('Persist the provider thread before this background title finishes.')
  await page.keyboard.press('Enter')
  try {
    await waitForFile(activeReady, 15_000, 'The standalone title fixture should hold background title generation.')
    expect(record(playhouse, standaloneTitleTaskID).title).toBe('Generating title…')
    expect(record(playhouse, standaloneTitleTaskID).codexThreadID ?? null,
      'A standalone task should persist its provider thread before background title generation finishes.').not.toBeNull()
  } finally {
    writeFileSync(activeContinue, 'continue standalone title\n')
  }
  await expect.poll(() => record(playhouse, standaloneTitleTaskID).title, { timeout: 20_000 }).toBe('Generated fixture title')
  await back(page)

  // A concurrent rename while title generation is pending names the auto branch.
  const concurrentTitleTaskID: string = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--repo', fixture.secondary).id
  const concurrentTitle = 'Concurrent custom branch title'
  const concurrentPrompt = 'Use the concurrently selected task title for this worktree.'
  rmSync(activeReady, { force: true })
  rmSync(activeContinue, { force: true })
  await open(page, 'Untitled task')
  await composerOf(page).click()
  await page.keyboard.type(concurrentPrompt)
  await page.keyboard.press('Enter')
  try {
    await waitForFile(activeReady, 15_000, 'Title generation should remain pending during the concurrent rename.')
    expect(playhouse.cli('task', 'rename', concurrentTitleTaskID, '--title', concurrentTitle).title).toBe(concurrentTitle)
  } finally {
    writeFileSync(activeContinue, 'continue concurrent rename\n')
  }
  await expect.poll(() => {
    const repository = repositoryRecord(playhouse, concurrentTitleTaskID, fixture.secondary)
    return repository?.branch === 'concurrent-custom-branch-title' && repository?.isPending === false
  }, { timeout: 20_000, message: 'A concurrent custom title should determine the prepared auto-worktree branch.' }).toBe(true)
  expect(record(playhouse, concurrentTitleTaskID).title).toBe(concurrentTitle)
  await back(page)

  // The send must end before reaching Codex: its branch-from is deleted while title generation is held.
  git(fixture.primary, 'branch', 'recovery-base', 'HEAD')
  const recoveryTaskID: string = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--repo', fixture.primary,
    '--branch-from', `${fixture.primary}=recovery-base`).id
  await open(page, 'Untitled task')
  const recoveryPrompt = 'Recover this prompt after Playhouse closes before Codex starts.'
  rmSync(activeReady, { force: true })
  rmSync(activeContinue, { force: true })
  await composerOf(page).click()
  await page.keyboard.type(recoveryPrompt)
  await page.getByTestId('send-message-button').click()
  await waitForFile(activeReady, 15_000, 'The title fixture should hold the send before Codex starts.')
  expect(record(playhouse, recoveryTaskID).codexThreadID ?? null).toBeNull()
  expect(record(playhouse, recoveryTaskID).pendingSubmittedPrompt).toBe(recoveryPrompt)
  await app.close()
  git(fixture.primary, 'branch', '-D', 'recovery-base')
  writeFileSync(activeContinue, 'continue recovery\n')
  ;({ app, page } = await launch(playhouse, fixture.parent))
  const recoveryTaskCard = page.locator(`[data-testid="task-card-${recoveryTaskID}" i]`)
  await expect(recoveryTaskCard).toBeVisible({ timeout: 10_000 })
  await recoveryTaskCard.click()
  await expect(page.locator('[data-testid="task-view-title"], [data-testid="task-title-generating"]').first(),
    'The recovered task should reopen while its title is still being generated.').toBeVisible({ timeout: 10_000 })
  // The daemon restores the send's earlier status when the send ends without reaching Codex.
  await expect.poll(() => {
    const current = record(playhouse, recoveryTaskID)
    return ['Waiting Response', 'Backlog'].includes(current.status) && (current.pendingSubmittedPrompt ?? null) === null
  }, { timeout: 10_000, message: 'Reopening a task whose send never reached Codex should clear the pending marker and leave the task ready to continue.' }).toBe(true)
  await expectComposer(page, recoveryPrompt, 'A stale submitted prompt should return to the composer for retry.')
  await expect(transcriptMessage(page, recoveryPrompt), 'A turn that never reached Codex should not be shown as a sent message.').toHaveCount(0)
  await attachScreenshot(page, LIVE_CONTROLS, 'Prompt that never reached Codex returns to the composer after restart')

  // A failed title generation falls back to the prompt for the title and the auto branch.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('title-failure')
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  const failureTaskID: string = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--repo', fixture.primary).id
  expect(repositoryRecord(playhouse, failureTaskID, fixture.primary)?.branch).toBe('auto')
  await open(page, 'Untitled task')
  const failurePrompt = 'Explain how repository setup works for new contributors'
  const rpcFailures = () => playhouse.diagnostics().filter(event => event.event === 'codex.rpc.response.failed' && event.errorCode === '-32042')
  const rpcFailureCountBeforeSend = rpcFailures().length
  await composerOf(page).click()
  await page.keyboard.type(failurePrompt)
  await page.getByTestId('send-message-button').click()
  await expect.poll(() => record(playhouse, failureTaskID).title, {
    timeout: 20_000, message: 'When title generation fails, the submitted prompt should become the persisted fallback title.'
  }).toBe(failurePrompt)
  await expect.poll(() => {
    const repository = repositoryRecord(playhouse, failureTaskID, fixture.primary)
    return repository?.branch === 'explain-how-repository-setup-works-for-new-contributors' && repository?.isPending === false
  }, { timeout: 20_000, message: 'A failed title generation should derive the new auto branch from its prompt fallback.' }).toBe(true)
  git(fixture.primary, 'show-ref', '--verify', '--quiet', 'refs/heads/explain-how-repository-setup-works-for-new-contributors')
  await expect.poll(() => taskEvents(playhouse, failureTaskID).some(event => event.event === 'task.title_apply.succeeded'), {
    timeout: 10_000, message: 'The prompt fallback application should be logged.'
  }).toBe(true)
  expect(record(playhouse, failureTaskID).savedPrompt).toBe(failurePrompt)
  const failureTitleEvents = taskEvents(playhouse, failureTaskID)
  const titleGenerationFailure = failureTitleEvents.find(event => event.event === 'task.title_generation.failed')
  const fallbackApplied = failureTitleEvents.find(event => event.event === 'task.title_apply.succeeded')
  expect(titleGenerationFailure).toBeTruthy()
  expect(titleGenerationFailure!.phase).toBe('title-turn')
  expect(String(titleGenerationFailure!.threadID ?? '')).not.toBe('')
  expect(String(titleGenerationFailure!.errorDescription ?? '')).toContain('Fixture rejected task-title generation.')
  const failures = rpcFailures()
  expect(failures.length, 'The title turn server error should produce one RPC failure diagnostic.').toBe(rpcFailureCountBeforeSend + 1)
  const rpcFailure = failures[failures.length - 1]
  expect(rpcFailure.errorDescription).toBe('Codex returned an RPC error.')
  expect(JSON.stringify(rpcFailure).includes(failurePrompt), 'RPC diagnostics must not store server errors that echo conversation text.').toBe(false)
  expect(fallbackApplied!.titleSource).toBe('prompt-fallback')
  expect(JSON.stringify(failureTitleEvents).includes(failurePrompt), 'Title diagnostics must not include conversation text.').toBe(false)

  // A running turn drains its queue on completion. Title fallback happens
  // during startup, so wait for the actual turn before testing the idle queue.
  await expect.poll(() => playhouse.cli('conversation', 'runtime').activeTaskIDs, {
    timeout: 30_000, message: 'The fallback-title turn should settle before queueing for the next turn.'
  }).not.toContain(failureTaskID)
  const queuedText = 'Follow up after the next turn.'
  playhouse.cli('conversation', 'queue', failureTaskID, '--message', queuedText)
  const reloadedQueue = playhouse.cli<any[]>('conversation', 'queue-list', failureTaskID)
  expect(reloadedQueue?.[0]?.text, 'The queue should persist through a fresh CLI/XPC read.').toBe(queuedText)
  const queuedMessageID: string = reloadedQueue[0].id
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  await open(page, failurePrompt)
  const queuedMessageRow = page.getByTestId(`queued-message-text-${queuedMessageID}`)
  await expect(queuedMessageRow, 'The saved queued follow-up should appear after reopening the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(queuedMessageRow).toHaveText(queuedText)
  await attachScreenshot(page, LIVE_CONTROLS, 'Queued follow-up shows after reopening')
  // A plain fixture, never the installed Codex CLI.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
  await open(page, 'Blank message')
  // The live-provider branch is live_conversation_turn_controls (live-providers.spec.ts).
  await attachScreenshot(page, LIVE_CONTROLS, 'Blank composer leaves send disabled')
})

const PAST_PAGE = 'test_sent_prompt_stays_out_of_composer_past_history_page'
// case-contract: test_sent_prompt_stays_out_of_composer_past_history_page | A sent prompt followed by 120 stored messages, so that it lies outside the newest history page, never returns to the composer when the task is reopened: the composer is empty, the task keeps hasUnsentDraft false and its last sent prompt as the saved prompt, and the CLI newest page of 80 messages leaves out the earlier messages. Only the saved draft flag decides draft restoration, so the same task restores a real unsent draft after it is typed.
test('test_sent_prompt_stays_out_of_composer_past_history_page', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('long-history-with-prompt-success')
  const primary = playhouse.repository('primary')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Sent prompt past history page'
  const taskID = playhouse.createTaskFixture(title, { roots: [primary] })
  await open(page, title)
  await composerOf(page).click()
  await page.keyboard.type('Create a long history.')
  await page.getByTestId('send-message-button').click()
  // The task waits in Backlog until the send reaches it, so "not In Progress" alone can pass
  // before the turn starts; the turn has ended once it reaches Review or Waiting Response and its
  // conversation, which the history is seeded into, is stored.
  await expect.poll(() => {
    const current = record(playhouse, taskID)
    return ['Review', 'Waiting Response'].includes(current.status) && (current.pendingSubmittedPrompt ?? null) === null
      && conversationState(playhouse, taskID) !== undefined
  }, { timeout: 20_000, message: 'The sent turn should settle before the conversation is reopened.' }).toBe(true)
  // The 120 messages that follow the sent prompt are seeded into Playhouse's own store, which
  // holds the transcript; the provider holds none of it. Playhouse (window and daemon) stops first.
  await app.close()
  playhouse.cli('daemon', 'shutdown')
  seedLongHistory(playhouse, taskID, { sentPrompt: true })
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })

  await open(page, title)
  await expect.poll(() => scrollValue(page), { timeout: 20_000, message: 'Reopening should report the total stored message count.' })
    .toMatch(/ of 121 messages$/)
  // The composer restores drafts asynchronously after the history loads, so keep checking that
  // it stays empty for a moment rather than trusting the first frame.
  expect(await staysFalse(async () => (await composerText(page)) !== '', 2_000), 'A sent prompt must not return to the composer as an unsent draft.').toBe(true)
  await attachScreenshot(page, PAST_PAGE, 'Sent prompt stays out of composer after reopening past the history page')
  const sentRecord = record(playhouse, taskID)
  expect(sentRecord.hasUnsentDraft, 'The task must not be marked as holding an unsent draft.').toBe(false)
  expect(sentRecord.savedPrompt, 'The last sent prompt stays the saved prompt.').toBe('Create a long history.')
  const newestPage: any[] = playhouse.cli('conversation', 'history', taskID, '--limit', '80').messages ?? []
  expect(newestPage.length).toBe(80)
  expect(newestPage.some(message => message.text === 'Create a long history.'), 'The newest page of 80 leaves out the earlier sent prompt.').toBe(false)

  // A real draft typed on the same long conversation still survives reopening.
  await composerOf(page).click()
  await page.keyboard.type('Keep this draft.')
  await expect.poll(() => record(playhouse, taskID).hasUnsentDraft, { timeout: 10_000, message: 'The typed draft should be saved as an unsent draft.' }).toBe(true)
  await back(page)
  await open(page, title)
  await expectComposer(page, 'Keep this draft.', 'Reopening should restore the real unsent draft.')
  await attachScreenshot(page, PAST_PAGE, 'Real unsent draft restored after reopening past the history page')
  await returnToBoard(page)
})
