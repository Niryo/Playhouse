import type { Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import { waitForStatus } from './support/transcript-resume'
import { sendFromComposer } from './support/turns'

/** A page plugin showing the main chat or a task's native chat beside it (PlayhouseUITests+Cases31). */

const source = `function Items() {
  var props = Playhouse.useProps(), state = React.useState("idle"), chat = props.chat;
  function report(promise) { promise.then(function () { state[1]("ok"); }, function (error) { state[1](error.code); }); }
  function show(options) { report(Playhouse.ui.showChat(options)); }
  function button(id, title, action) { return h(Button, { key: id, testID: id, onPress: action }, h(Text, null, title)); }
  function item(name, taskID) {
    return h(Card, { key: name, testID: "item-" + name, label: "Item " + name, dragText: "Reference " + name,
      onPress: function () { show({ taskID: taskID }); } }, h(Text, { passThrough: true }, "Item " + name));
  }
  return h(Stack, { spacing: 8, align: "leading" },
    h(Text, { testID: "items-chat" }, chat ? (chat.visible ? "visible " + (chat.taskID || "main") : "hidden") : "no chat"),
    h(Text, { testID: "items-status" }, state[0]),
    item("codex", "CODEX_TASK"), item("claude", "CLAUDE_TASK"), item("daily", "DAILY_TASK"),
    button("items-main", "Main", function () { show(); }),
    button("items-hide", "Hide", function () { report(Playhouse.ui.hideChat()); }),
    button("items-toggle", "Toggle", function () { report(Playhouse.ui.toggleChat()); }),
    button("items-malformed", "Malformed", function () { show({ taskID: "not-a-task" }); }),
    button("items-missing", "Missing", function () { show({ taskID: "00000000-0000-4000-8000-000000000000" }); }),
    button("items-burst", "Burst", function () { show({ taskID: "CODEX_TASK" }); show({ taskID: "CLAUDE_TASK" }); }));
}
Playhouse.render(h(Items));
`

const CASE = 'test_plugin_page_shows_task_chat'
// case-contract: test_plugin_page_shows_task_chat | A mainSidebar page plugin shows one native chat beside its content: Playhouse.ui.showChat shows the main chat, or the chat of the task whose ID it is given, and hideChat hides it. Playhouse.props.chat holds whether the chat is visible and its task's ID (null for the main chat), starts hidden, and follows each call. A call for another task replaces the shown chat, a repeated call changes nothing, calls made together apply in order, and toggleChat still hides a visible chat and shows the main chat when none is. A taskID that is not a UUID is invalid_argument, a task that does not exist or was deleted is not_found, and either leaves the shown chat as it is. A board popover and a conversation sidebar plugin get unavailable and no props.chat. A message sent to a shown Codex or Claude task arrives in that task only. In the window, the pane's header shows Main chat or the task's live title, with buttons that return to the main chat, open the full task and hide the pane, and props.chat follows them. A task's chat has no task sidebar, Back button, New chat or History, each chat keeps its own unsent draft, and a Card's dragText drops into the shown one. Closing the expanded task returns to the page with the same chat, and deleting the shown task returns the pane to the main chat. A task the board doesn't list, a recurring schedule, shows, follows a rename and gives way to the main chat the same way.
test('test_plugin_page_shows_task_chat', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('page-task-chat-success')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-page-task-chat')
  const create = (title: string, provider: string): string => playhouse.cli('task', 'create', '--title', title,
    '--prompt', fixtureTaskPrompt, '--root', playhouse.root, '--provider', provider).id.toUpperCase()
  const codex = create('Codex item', 'codex'), claude = create('Claude item', 'claude'), daily = create('Daily item', 'claude')
  playhouse.cli('schedule', 'set', daily, '--prompt', 'Summarize the day.', '--repeat', 'daily', '--time', '09:00', '--title', 'Daily item')
  const script = source.replaceAll('CODEX_TASK', codex).replaceAll('CLAUDE_TASK', claude).replaceAll('DAILY_TASK', daily)
  writeInstalledPlugin(playhouse, 'items-page', script, { placement: 'mainSidebar', presentation: 'page', name: 'Items Page' })
  writeInstalledPlugin(playhouse, 'items-popover', script, { placement: 'mainSidebar', presentation: 'popover', name: 'Items Popover' })
  playhouse.cli('plugin', 'refresh')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const mainChat: string = playhouse.cli('chat', 'open').id
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const pane = el('plugin-page-chat')
  const composer = pane.getByTestId('message-composer')
  const press = (id: string) => el(id).click()
  const draftOf = (target: Page | typeof pane) => target.getByTestId('message-composer').evaluate(element =>
    (element instanceof HTMLTextAreaElement ? element.value : element.querySelector('.cm-placeholder') ? '' : element.textContent ?? '').trim())
  async function expectPane(state: string, title: string | undefined, message: string, status?: string) {
    await expect.poll(() => pluginText(el('items-chat')), { timeout: 10_000, message }).toBe(state)
    if (status) await expect.poll(() => pluginText(el('items-status')), { message }).toBe(status)
    if (title === undefined) return expect(pane, message).toHaveCount(0)
    await expect(el('plugin-page-chat-title'), message).toHaveText(title)
    await expect(composer, message).toBeVisible({ timeout: 15_000 })
  }
  const expectDraft = (text: string, message: string) => expect.poll(() => draftOf(pane), { timeout: 10_000, message }).toBe(text)
  const asked = (id: string): string[] => playhouse.cli<{ messages: { role: string; text: string }[] }>('conversation', 'history', id).messages
    // A turn that reports no outcome gets Playhouse's own nudge as a user message.
    .filter(message => message.role === 'user' && !message.text.startsWith('Playhouse internal outcome nudge:')).map(message => message.text)

  await press('plugin-entry-items-popover')
  await expect(el('items-main')).toBeVisible({ timeout: 10_000 })
  expect(await pluginText(el('items-chat'))).toBe('no chat')
  await press('items-main')
  await expect.poll(() => pluginText(el('items-status')), { message: 'Only a page has a chat beside it.' }).toBe('unavailable')
  await page.keyboard.press('Escape')
  await expect(el('items-main')).toHaveCount(0)

  await press('plugin-entry-items-page')
  await expect(el('item-codex')).toBeVisible({ timeout: 10_000 })
  await expectPane('hidden', undefined, 'The page opens without a chat.')
  await press('items-main')
  await expectPane('visible main', 'Main chat', 'showChat without a task shows the main chat.', 'ok')
  await expect(el('page-new-chat')).toBeVisible()
  await expect(el('page-chat-history')).toBeVisible()
  await expect(el('plugin-page-chat-main')).toHaveCount(0)
  await expect(el('plugin-page-chat-expand')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'page-main-chat')
  await composer.fill('Main draft')

  await press('item-codex')
  await expectPane(`visible ${codex}`, 'Codex item', "A task's chat replaces the main chat.", 'ok')
  await expectDraft('', "A task's chat has its own draft.")
  await expect(pane.getByTestId('open-skills-button')).toBeInViewport()
  await pane.getByTestId('open-skills-button').click()
  await expect(el('skills-page')).toBeVisible()
  await attachScreenshot(page, CASE, 'pane-skills')
  await press('skills-back-button')
  await expect(el('skills-page')).toHaveCount(0)
  await expectPane(`visible ${codex}`, 'Codex item', 'Back from Skills returns to the same chat.')
  await press('empty-conversation-add-repository-button')
  await expect(el('conversation-repository-picker')).toBeVisible()
  await expect(el('plugin-page-chat-expand')).toBeVisible()
  await attachScreenshot(page, CASE, 'pane-repository-picker')
  await page.keyboard.press('Escape')
  await expect(el('conversation-repository-picker')).toBeHidden()
  for (const id of ['page-new-chat', 'page-chat-history', 'back-to-board-button', 'task-view-title', 'task-sidebar', 'task-sidebar-collapsed'])
    await expect(el(id), `A task's chat beside a page has no ${id}.`).toHaveCount(0)
  for (const [id, label, help] of [['main', 'Main chat', 'Return to the main chat'], ['expand', 'Expand', 'Open the full task'], ['close', 'Close chat', 'Hide the chat']]) {
    await expect(el(`plugin-page-chat-${id}`)).toHaveAttribute('aria-label', label)
    await expect(el(`plugin-page-chat-${id}`)).toHaveAttribute('title', help)
    await expect(el(`plugin-page-chat-${id}`)).toBeInViewport({ ratio: 1 })
  }
  await expect(composer).toBeInViewport({ ratio: 1 })
  const cardBox = (await el('item-codex').boundingBox())!, composerBox = (await composer.boundingBox())!
  expect(cardBox.x + cardBox.width, "The page and the pane don't overlap.").toBeLessThanOrEqual(composerBox.x)
  await sendFromComposer(page, 'Tell me a story.')
  await waitForStatus(playhouse, codex, 'Waiting Response')
  expect(asked(codex)).toEqual(['Tell me a story.'])
  expect(asked(claude), 'The message arrives in the shown task only.').toEqual([])
  expect(asked(mainChat), "The main chat doesn't get a task's message.").toEqual([])
  await attachScreenshot(page, CASE, 'page-codex-task-chat')
  await composer.click()
  await page.keyboard.type('Codex draft')
  await el('item-claude').locator('..').dragTo(pane.getByTestId('conversation-history'))
  await expect.poll(() => draftOf(pane), { message: "A Card's dragText drops into the shown task's draft." }).toMatch(/Codex draft.*Reference claude/)
  const codexDraft = await draftOf(pane)

  await press('item-claude')
  await expectPane(`visible ${claude}`, 'Claude item', 'Another task replaces the shown chat.', 'ok')
  await expectDraft('', 'The other task has its own draft.')
  await sendFromComposer(page, 'Tell me a story.')
  await waitForStatus(playhouse, claude, 'Review')
  expect(asked(claude)).toEqual(['Tell me a story.'])
  expect(asked(codex)).toEqual(['Tell me a story.'])
  await attachScreenshot(page, CASE, 'page-claude-task-chat')
  for (const [id, code] of [['items-malformed', 'invalid_argument'], ['items-missing', 'not_found']]) {
    await press(id)
    await expectPane(`visible ${claude}`, 'Claude item', 'A refused call leaves the pane as it is.', code)
  }
  playhouse.cli('task', 'rename', claude, '--title', 'Renamed item')
  await expectPane(`visible ${claude}`, 'Renamed item', 'The title follows a rename.')
  await press('items-main')
  await expectPane('visible main', 'Main chat', 'The main chat shows before the calls made together.')
  await press('items-burst')
  await expectPane(`visible ${claude}`, 'Renamed item', 'Calls made together apply in order.', 'ok')
  await page.waitForTimeout(1_000)
  await expectPane(`visible ${claude}`, 'Renamed item', "The last call's chat stays.", 'ok')

  await press('item-codex')
  await expectPane(`visible ${codex}`, 'Codex item', 'The first task shows again.')
  await expectDraft(codexDraft, 'Each chat keeps its draft.')
  await press('plugin-page-chat-main')
  await expectPane('visible main', 'Main chat', 'The header returns to the main chat.')
  await expectDraft('Main draft', 'The main chat keeps its draft.')

  await press('item-codex')
  await expectPane(`visible ${codex}`, 'Codex item', 'The task shows again.')
  await composer.click()
  await page.keyboard.type(' Pane edit ')
  const paneDraft = await draftOf(pane)
  expect(paneDraft).toContain('Pane edit')
  await press('plugin-page-chat-expand')
  await expect(el('task-view-title'), 'Expand opens the full task.').toHaveText('Codex item')
  await expect(el('message-composer'), 'One task has one live conversation.').toHaveCount(1)
  await expect.poll(() => draftOf(page), { message: "The full task has what was just typed in the pane." }).toBe(paneDraft)
  await attachScreenshot(page, CASE, 'page-task-expanded')
  await el('message-composer').click()
  await page.keyboard.type(' Full edit ')
  const fullDraft = await draftOf(page)
  expect(fullDraft).toContain('Full edit')
  await press('back-to-board-button')
  await expectPane(`visible ${codex}`, 'Codex item', 'Closing the task returns to the page with the same chat.')
  await expectDraft(fullDraft, 'The pane has what was just typed in the full task.')

  await press('plugin-page-chat-close')
  await expectPane('hidden', undefined, 'The close button hides the pane.')
  await press('items-toggle')
  await expectPane('visible main', 'Main chat', 'toggleChat shows the main chat.')
  await press('items-hide')
  await expectPane('hidden', undefined, 'hideChat hides the pane.', 'ok')

  await press('item-codex')
  await expectPane(`visible ${codex}`, 'Codex item', 'The task shows before its delete.')
  playhouse.cli('task', 'delete', codex)
  await expectPane('visible main', 'Main chat', "A deleted task's chat becomes the main chat.")
  await press('item-codex')
  await expectPane('visible main', 'Main chat', "A deleted task can't show.", 'not_found')

  // The board doesn't list a recurring schedule's task.
  await press('item-daily')
  await expectPane(`visible ${daily}`, 'Daily item', "A task the board doesn't list shows.", 'ok')
  playhouse.cli('task', 'rename', daily, '--title', 'Renamed daily')
  await expectPane(`visible ${daily}`, 'Renamed daily', 'Its title follows a rename.')
  playhouse.cli('task', 'delete', daily)
  await expectPane('visible main', 'Main chat', 'Its chat becomes the main chat when it is deleted.')
})
