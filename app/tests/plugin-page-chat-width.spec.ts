import { attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import { scrollView } from './support/transcript'

/** The chat divider controls how much space remains for todos. */

const source = `
function Page() {
  var chat = Playhouse.useProps().chat;
  function button(id, title, options) { return h(Button, { testID: id, onPress: function () { return Playhouse.ui.showChat(options); } }, h(Text, null, title)); }
  return h(Stack, { spacing: 8, align: "leading" },
    h(Text, { testID: "width-chat" }, chat.visible ? "visible " + (chat.taskID || "main") : "hidden"),
    button("width-task", "Task", { taskID: "TASK" }), button("width-main", "Main"));
}
Playhouse.render(h(Page));
`

const CASE = 'test_plugin_page_chat_and_todos_change_width'
// case-contract: test_plugin_page_chat_and_todos_change_width | A mainSidebar page plugin shows the chat of a task whose agent keeps many todos, some of them done: `plugin render` records showChat for it and reports it in props.chat, while `task todo list` counts its done todos across fresh CLI reads. In the window, dragging the edge between the page and the chat changes both widths at once, keeps at least 360 points for each, and leaves props.chat as it is. The width is shared by the main chat and every task's chat, stays when the full task opens and closes, when the page closes and opens again and after a relaunch, and a narrower window narrows only what shows. The todo list has no manual controls. It shrinks with available chat space, disappears completely in the narrowest pane and returns when space allows. A tall list scrolls independently. In the full task, widening an artifact shrinks and then slides away the list, keeping the message column at its original width until the list is gone, and narrowing the artifact restores it.
test('test_plugin_page_chat_and_todos_change_width', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-todos')
  const task: string = playhouse.cli('task', 'create', '--title', 'Long checklist', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id.toUpperCase()
  for (const turn of [2, 3]) playhouse.cli('conversation', 'send', task, '--message', `long history turn ${turn}`)
  playhouse.cli('task', 'todo', 'add', task, ...Array.from({ length: 14 }, (_, index) =>
    ['--title', `Step ${index + 1}: compare the result with the approved plan and note each difference`]).flat())
  for (const [action, number] of [['complete', '1'], ['complete', '2'], ['cancel', '3']]) playhouse.cli('task', 'todo', action, task, number)
  writeInstalledPlugin(playhouse, 'width-page', source.replaceAll('TASK', task), { placement: 'mainSidebar', presentation: 'page', name: 'Width Page' })
  playhouse.cli('plugin', 'refresh')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  const box = async (id: string) => (await el(id).boundingBox())!
  const reply = () => page.locator('[data-testid^="assistant-message-"]').first()
  // The layout stores integer CSS pixels. Bounding boxes include the page's opening transform.
  const chatWidth = () => el('plugin-page-chat').evaluate((node: HTMLElement) => node.offsetWidth)
  const savedWidth = () => page.evaluate(() => Number(localStorage.getItem('pluginPageChatWidth')))
  const listWidth = async () => (await box('conversation-todos')).width
  async function drag(id: string, distance: number) {
    const edge = await box(id), x = edge.x + edge.width / 2, y = edge.y + edge.height / 2
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x + distance / 2, y, { steps: 4 })
    await page.mouse.move(x + distance, y, { steps: 4 })
    await page.mouse.up()
  }
  async function openPage() {
    await el('plugin-entry-width-page').click()
    await el('width-task').click()
    await expect(el('plugin-page-chat').getByTestId('message-composer')).toBeVisible({ timeout: 15_000 })
  }
  async function expectMessagesClear(message: string) {
    // A reply replaced while it is measured has no box; measure again.
    let width = 0
    await expect.poll(async () => {
      const [replyBox, list] = await Promise.all([reply().boundingBox(), el('conversation-todos').boundingBox()])
      if (!replyBox || !list) return -Infinity
      width = replyBox.width
      return replyBox.x - (list.x + list.width)
    }, { message }).toBeGreaterThanOrEqual(0)
    expect(width, 'The messages keep a usable column.').toBeGreaterThanOrEqual(90)
  }

  await openPage()
  await expect(el('conversation-todos')).toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-page-chat-resize-handle')).toHaveAttribute('aria-label', 'Resize chat')
  expect(await listWidth(), 'The list starts within its default width.').toBeLessThanOrEqual(260)
  await expectMessagesClear('The messages start right of the list.')
  const initial = await chatWidth()
  await attachScreenshot(page, CASE, 'page-chat-first-width')
  await drag('plugin-page-chat-resize-handle', -80)
  await expect.poll(chatWidth, { message: 'The chat widens with its edge.' }).toBeCloseTo(initial + 80, -1)
  expect(await pluginText(el('width-chat')), 'A resize leaves the shown chat as it is.').toBe(`visible ${task}`)
  const wide = await chatWidth()
  await el('width-main').click()
  await expect(el('plugin-page-chat-title')).toHaveText('Main chat')
  expect(await chatWidth(), 'The main chat has the same width.').toBe(wide)
  await el('width-task').click()
  await expect(el('conversation-todos')).toBeVisible({ timeout: 10_000 })

  // The limits: neither side gets narrower than 360 points.
  await drag('plugin-page-chat-resize-handle', 2_000)
  await expect.poll(chatWidth, { message: 'The chat keeps a usable width.' }).toBe(360)
  await expect(el('conversation-todos')).toHaveCount(0)
  const model = await box('conversation-provider-menu'), send = await box('send-message-button'), attach = await box('composer-attach-button')
  expect(model.y, "The composer's controls move below its actions instead of over them.").toBeGreaterThanOrEqual(attach.y + attach.height)
  expect(send.x + send.width, 'Send stays inside the chat.').toBeLessThanOrEqual((await box('plugin-page-chat')).x + 360)
  await attachScreenshot(page, CASE, 'page-chat-narrowest')
  await el('plugin-page-chat-resize-handle').focus()
  await page.keyboard.press('ArrowLeft')
  await expect.poll(chatWidth, { message: 'An arrow key moves the edge.' }).toBe(370)
  await drag('plugin-page-chat-resize-handle', -30)
  await expect(el('conversation-todos')).toBeVisible()
  await expect.poll(listWidth).toBeLessThan(180)
  await attachScreenshot(page, CASE, 'narrow-todos')
  await expectMessagesClear('Narrow todos clear the messages.')
  const area = await scrollView(page).boundingBox(), firstTodo = await box('conversation-todo-3')
  const lastBottom = async () => { const last = await box('conversation-todo-14'); return last.y + last.height }
  expect(await lastBottom(), "The wrapped list is taller than the messages' area.").toBeGreaterThan(area!.y + area!.height)
  const replyBox = await reply().boundingBox()
  await page.mouse.move(firstTodo.x + 60, area!.y + area!.height / 2)
  await page.mouse.wheel(0, 4_000)
  await expect.poll(lastBottom, { message: 'The list scrolls to its last todo.' }).toBeLessThanOrEqual(area!.y + area!.height)
  expect(await reply().boundingBox(), 'The messages stay in place while the list scrolls.').toEqual(replyBox)
  await attachScreenshot(page, CASE, 'page-todos-scrolled')
  await drag('plugin-page-chat-resize-handle', -2_000)
  await expect.poll(chatWidth).toBeGreaterThan(wide)
  const pageEdge = (await box('plugin-page-chat')).x
  expect(pageEdge - (await box('width-task')).x, 'The page keeps a usable width.').toBeGreaterThanOrEqual(330)
  await attachScreenshot(page, CASE, 'page-chat-widest')

  await expect.poll(listWidth).toBe(260)
  await expectMessagesClear('Wide todos clear the messages.')

  const paneWidth = await chatWidth()
  expect(await savedWidth()).toBe(paneWidth)
  await el('plugin-page-chat-expand').click()
  await expect(el('task-view-title')).toBeVisible()
  await expect.poll(listWidth).toBe(260)
  const resize = (by: number) => app.evaluate(({ BrowserWindow }, change) => {
    const window = BrowserWindow.getAllWindows()[0], [width, height] = window.getSize()
    window.setSize(width + change, height)
  }, by)
  const columnWidth = () => el('conversation-history').locator('.column[data-count]').evaluate(node => node.clientWidth)
  const original = await columnWidth()
  playhouse.cli('conversation', 'artifact', 'begin', task, '--title', 'Overview', '--format', 'html')
  await expect(el('artifact-resize')).toBeVisible()
  const historyWidth = async () => (await box('conversation-history')).width
  await expect(el('conversation-todos')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'artifact-open')
  await resize(500)
  await expect.poll(listWidth).toBe(260)
  await expect.poll(columnWidth).toBe(820)
  await drag('artifact-resize', 1004 - await historyWidth())
  await expect.poll(listWidth).toBeCloseTo(188, -1)
  await expect.poll(columnWidth).toBe(820)
  await expectMessagesClear('Todos shrink beside the artifact.')
  await attachScreenshot(page, CASE, 'artifact-todos-narrow')
  const start = (await reply().boundingBox())!.x
  const slide = el('conversation-todos').evaluate(list => new Promise<boolean>(resolve => {
    const initial = list.getBoundingClientRect().left
    function sample() {
      if (!list.isConnected) return resolve(false)
      if (list.getBoundingClientRect().left < initial - 10) return resolve(true)
      requestAnimationFrame(sample)
    }
    requestAnimationFrame(sample)
  }))
  await drag('artifact-resize', -100)
  await expect(el('conversation-todos')).toHaveCount(0)
  expect(await slide, 'The list slides left before removal.').toBe(true)
  await expect(el('conversation-todos-expand')).toHaveCount(0)
  await expect.poll(async () => (await reply().boundingBox())!.x).toBeLessThan(start - 100)
  await expect.poll(columnWidth).toBe(820)
  await attachScreenshot(page, CASE, 'artifact-todos-hidden')
  await drag('artifact-resize', -150)
  await expect.poll(columnWidth).toBeLessThan(820)
  await expect(el('conversation-todos')).toHaveCount(0)
  await drag('artifact-resize', 390)
  await expect.poll(listWidth).toBe(260)
  await attachScreenshot(page, CASE, 'artifact-todos-restored')
  await expectMessagesClear('Todos return beside the artifact.')
  await el('hide-artifacts').click()
  await resize(-500)
  await expect.poll(columnWidth).toBe(original)
  await el('back-to-board-button').click()
  await expect.poll(chatWidth).toBe(paneWidth)
  await app.close()
  app = await playhouse.launch()
  page = await app.firstWindow()
  await openPage()
  await expect.poll(chatWidth).toBe(paneWidth)
  await expect(el('artifact-pane')).toBeVisible()
  await expect(el("conversation-todos")).toHaveCount(0)
  await el('plugin-surface-close').click()
  await expect(el('plugin-page-chat')).toHaveCount(0)
  await openPage()
  expect(await savedWidth()).toBe(paneWidth)
  expect(await chatWidth(), 'The page opens again with the same width.').toBe(paneWidth)

  // A narrower window narrows only what shows.
  await resize(-150)
  await expect.poll(chatWidth, { message: 'A narrower window narrows the chat.' }).toBeLessThan(paneWidth)
  await resize(150)
  await expect.poll(chatWidth, { message: 'The saved width returns with the room.' }).toBe(paneWidth)
})
