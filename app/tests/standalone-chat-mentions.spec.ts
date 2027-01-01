import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { activePage, answerTurns, chatScroll, chatSidebar, openChatSidebar, pageTexts, sendChatFromComposer, turnsHolding } from './support/chatTurns'
import { useDefaultParent } from './support/panels'
import { expect, test } from './support/playhouse'
import { skillsHome, writeFile, writeSkill } from './support/skills'

/** The standalone chat's @ mention menu: the task composer's menu over the chat's own (global) catalog. */

const CASE = 'test_standalone_chat_mentions_list_and_expand'

// case-contract: test_standalone_chat_mentions_list_and_expand | Typing @ in the standalone chat's composer opens the mention menu with the global skills and agents, the repositories under the repository root and the board's tasks; typing filters it and Return inserts the highlighted item as @handle. Sending appends one <playhouse-mentions> block naming each mentioned item, which the provider receives on a page's first turn and on a resumed one, while the chat shows only the typed message. The chat's pages keep the typed text, so a page search never matches the block, and the sent mention becomes the recent mention an empty query shows. The catalog and expansion run in Playhouse's provider-neutral turn path before the provider is launched, so one representative provider (Claude) covers the case.
test('test_standalone_chat_mentions_list_and_expand', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-chat-mentions')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  useDefaultParent(playhouse)
  writeSkill(join(skillsHome(playhouse), '.claude/skills'), 'chat-skill', 'A skill to mention in chat')
  writeFile(join(skillsHome(playhouse), '.claude/agents/chat-reviewer.md'), '---\nname: chat-reviewer\ndescription: Reviews changes\n---\n\nReview the diff.\n')
  const taskID = playhouse.cli('task', 'create', '--title', 'Chat mention task', '--prompt', 'Fixture task description.', '--provider', 'claude').id

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const chat = chatSidebar(page)
  const composer = chat.getByTestId('message-composer')
  const menu = chat.getByTestId('mention-menu')
  const row = (handle: string) => chat.getByTestId(`mention-item-${handle}`)

  await expect(chatScroll(page), 'The chat has loaded its history.')
    .not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
  await composer.click()
  await composer.pressSequentially('How is @')
  await expect(menu, 'Typing @ in the chat opens the mention menu.').toBeVisible({ timeout: 10_000 })
  for (const handle of ['chat-skill', 'chat-reviewer', 'primary', 'Chat-mention-task'])
    await expect(row(handle), `The chat's menu lists ${handle}.`).toBeAttached({ timeout: 10_000 })
  const frames = [await menu.boundingBox(), await chat.boundingBox()]
  expect(frames[0]!.x + frames[0]!.width, "The menu stays inside the chat's width.").toBeLessThanOrEqual(frames[1]!.x + frames[1]!.width)
  await attachScreenshot(page, CASE, 'standalone-chat-mention-menu')
  await composer.pressSequentially('chat-men')
  await expect(row('chat-skill'), 'Typing filters the menu.').toHaveCount(0)
  await expect(row('Chat-mention-task')).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.press('Enter')
  await expect(composer, 'Return inserts the highlighted item.').toHaveText(/^How is @Chat-mention-task\s?$/)
  await expect(menu).toHaveCount(0)
  await composer.pressSequentially('going?')
  await page.keyboard.press('Enter')

  const first = 'How is @Chat-mention-task going?'
  await expect.poll(() => turnsHolding(executable, first), { timeout: 30_000, message: 'The provider receives the message.' }).toBe(1)
  const sent = String(answerTurns(executable).find(turn => String(turn.userText).includes(first))!.userText)
  expect(sent.split('<playhouse-mentions>'), 'The provider receives one mention block.').toHaveLength(2)
  expect(sent, 'The block names the mentioned task.').toContain(`(ID ${taskID}, status`)
  await expect(chat.getByText(first), 'The chat shows the typed message once.').toHaveCount(1, { timeout: 10_000 })
  await expect(chat.getByText('playhouse-mentions'), 'The chat hides the block.').toHaveCount(0)
  await expect.poll(() => activePage(playhouse)?.messageCount ?? 0, { timeout: 30_000, message: 'The turn is filed on its page.' }).toBeGreaterThan(0)
  expect(pageTexts(playhouse, activePage(playhouse)!.id), 'The page keeps the typed text.').toContain(first)

  const second = 'Now try @chat-skill on it.'
  await sendChatFromComposer(page, playhouse, second, () => turnsHolding(executable, second))
  const resumed = answerTurns(executable).filter(turn => String(turn.userText).includes(second)).at(-1)!
  expect(resumed.resumed, "The second message resumes the page's session.").toBe(true)
  expect(String(resumed.userText), 'A resumed turn expands its mention too.').toContain('- @chat-skill (skill): the skill `chat-skill` at ')
  await attachScreenshot(page, CASE, 'standalone-chat-mention-sent')

  // A send with Return keeps the focus in the editor, so the next @ opens the menu without a click.
  const third = 'Thanks.'
  await composer.click()
  await page.keyboard.type(third)
  await page.keyboard.press('Enter')
  await expect.poll(() => turnsHolding(executable, third), { timeout: 30_000 }).toBe(1)
  await expect(chat.getByTestId('pause-response-button'), 'The turn ends.').toHaveCount(0, { timeout: 30_000 })
  await page.keyboard.type('@')
  await expect(menu, 'The menu opens without a click.').toBeVisible({ timeout: 10_000 })
  await page.keyboard.press('Escape')
  await expect(menu, 'Escape closes the menu.').toHaveCount(0)
  await page.keyboard.press('Backspace')
  await page.keyboard.type('@')
  await expect(row('chat-skill'), 'An empty query shows the recent mentions.').toBeVisible({ timeout: 10_000 })
  await expect(row('Chat-mention-task')).toBeVisible()
  await expect(row('primary'), 'Items never mentioned are not recent.').toHaveCount(0)
  await row('chat-skill').click({ delay: 200 })
  await expect(composer, 'A held click inserts the pressed item.').toHaveText(/^@chat-skill\s?$/)
})
