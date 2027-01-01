import type { Locator, Page } from '@playwright/test'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { repositoryFixture } from './support/repositories'
import { createSkillsTask, makeSkillRepository, skillManifest } from './support/skills'
import { openTask } from './support/transcript'

/**
 * The composer's @ mention menu (PlayhouseUITests+Cases28 test_mentions_menu_lists_expands_and_remembers_recent):
 * the daemon's mention catalog for a task in catalog order, grouped by kind while browsing, filtered
 * by the typed query, chosen with the keyboard or a click, expanded into a <playhouse-mentions>
 * block on send and steer, and remembered as recent mentions.
 *
 * The menu, the catalog and the expansion are Playhouse-owned and shared by every provider; the
 * send goes to the Claude fixture and the steer to a held Codex turn, as natively.
 */

const CASE = 'test_mentions_menu_lists_expands_and_remembers_recent'

const composer = (page: Page) => page.getByTestId('message-composer')
const composerValue = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
const menu = (page: Page) => page.getByTestId('mention-menu')

/**
 * The menu's rows, top to bottom, by handle. All are read in one frame: opening the menu shows the
 * mentions read before, then the fresh list, and waiting for a row counted in the longer one would hang.
 */
function menuRows(page: Page): Promise<string[]> {
  return page.locator('[data-testid^="mention-item-"]').evaluateAll(rows => rows
    .filter(row => row.getClientRects().length)
    .map(row => ({ handle: row.getAttribute('data-testid')!.slice('mention-item-'.length), y: row.getBoundingClientRect().y }))
    .sort((a, b) => a.y - b.y).map(entry => entry.handle))
}

/** The highlighted row's handle: the one row marked selected to accessibility. */
async function highlighted(page: Page): Promise<string | undefined> {
  const rows = page.locator('[data-testid^="mention-item-"][aria-pressed="true"]')
  if ((await rows.count()) !== 1) return undefined
  return (await rows.first().getAttribute('data-testid'))?.slice('mention-item-'.length)
}

async function midY(locator: Locator): Promise<number> {
  const box = await locator.boundingBox()
  expect(box, 'The element is laid out.').toBeTruthy()
  return box!.y + box!.height / 2
}

const mentionList = (playhouse: Playhouse, taskID: string) => playhouse.cli<{ items: any[]; recentIDs: string[] }>('mentions', 'list', '--task', taskID)

// case-contract: test_mentions_menu_lists_expands_and_remembers_recent | Typing @ in the composer, including after a space on the first lookup (run @), opens a mention menu that lists, in order, the task's enabled skills, MCP servers, agents (Claude Code's .claude/agents and Codex's .codex/agents, an agent both define being one item that names both files, the running provider's first), repositories (the task's own and those under the repository root), then the other tasks on the board, never Done ones, and never rule files; before anything was mentioned, an empty query shows that whole list, grouped under a header per kind. Typing after the @ filters it, items whose handle starts with the query first, and a query nothing matches shows an empty state. The arrow keys move the highlight, Return or Tab inserts the highlighted item, and a click inserts the clicked one, as @handle drawn in the accent color; Escape closes the menu while keeping the typed text. Sending appends a <playhouse-mentions> block naming each mentioned item with its full path or details (for the task's repository, also its worktree), only for known handles that start a word, and the provider receives it while the transcript shows only the typed message, once, with its mentions drawn in the accent color, and the task's saved prompt keeps the typed text. Steering an active Codex turn expands its mentions the same way, exactly once, and shows the steer once, while a steer that misses its turn is queued as typed. The sent mentions become the recent mentions, most recent first and ten at most, which an empty query then shows instead, and they persist across fresh CLI processes. A task moved to Done leaves the list, its query matches and the recent mentions, and a mention of it is sent as typed. Listing mentions without a task is a usage error, and for an unknown task is not_found.
test('test_mentions_menu_lists_expands_and_remembers_recent', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'mention-repo', {
    'AGENTS.md': '# Mention repo rules\nKeep it tidy.\n',
    '.agents/skills/mention-skill/SKILL.md': skillManifest('mention-skill', 'A skill to mention'),
    '.agents/skills/mention-extra-1/SKILL.md': skillManifest('mention-extra-1', 'Another skill to mention'),
    '.agents/skills/mention-extra-2/SKILL.md': skillManifest('mention-extra-2', 'Another skill to mention'),
    '.agents/skills/mention-extra-3/SKILL.md': skillManifest('mention-extra-3', 'Another skill to mention'),
    '.agents/skills/mention-extra-4/SKILL.md': skillManifest('mention-extra-4', 'Another skill to mention'),
    '.mcp.json': '{"mcpServers": {"docs-server": {"type": "stdio", "command": "node", "args": ["docs.js"]}}}',
    '.claude/agents/reviewer.md': '---\nname: reviewer\ndescription: Reviews changes\n---\n\nReview the diff.\n',
    '.codex/agents/reviewer.toml': 'name = "reviewer"\ndescription = "Reviews changes"\n',
    '.codex/agents/helper.toml': 'name = "helper"\ndescription = "Codex-only helper"\n'
  })
  const claude = playhouse.claudeFixture('claude-fixture-mentions')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  // A held Codex turn for the steer at the end; the fixture's name selects its hold mode.
  const codex = playhouse.codexFixture('mention-steer-serial-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  // The window's history reads are held a second, so a mention list read alongside the opening
  // history (rather than after it) would start first and fail the order check below.
  playhouse.env.PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS = '1'
  const fixture = repositoryFixture(playhouse)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  // A Claude task, so its send below reaches the Claude fixture rather than the held Codex one.
  const otherID = playhouse.cli('task', 'create', '--title', 'Other mention task', '--prompt', 'Fixture task description.', '--provider', 'claude').id
  // A task mentioned while on the board, then moved to Done, leaves the menu and the recent mentions.
  const reviewedID = playhouse.cli('task', 'create', '--title', 'Reviewed mention task', '--prompt', 'Fixture task description.', '--provider', 'claude').id
  playhouse.cli('conversation', 'send', otherID, '--message', 'Look at @Reviewed-mention-task.')
  expect(mentionList(playhouse, otherID).recentIDs, "A board task's mention becomes recent.").toEqual([`task:${reviewedID}`])
  // A turn leaves it Waiting Response, from which it can move to Done.
  playhouse.cli('conversation', 'send', reviewedID, '--message', 'Review it.')
  expect(playhouse.cli('task', 'move', reviewedID, 'Done').status).toBe('Done')
  const task = createSkillsTask(playhouse, 'Mention task', [repository], 'claude')
  const taskID = task.id
  const worktree: string = task.repositoryWorktrees[0].worktreePath
  createSkillsTask(playhouse, 'Mention steer task', [repository], 'codex')

  const items = mentionList(playhouse, taskID).items
  const handles: string[] = items.map(item => item.handle)
  expect(items[0]?.kind, 'Skills come first.').toBe('skill')
  expect(items.some(item => String(item.id).startsWith('rule:')), 'Rules are not mentionable.').toBe(false)
  expect(items.some(item => item.id === `task:${reviewedID}`), 'A Done task is off the board and not listed.').toBe(false)
  expect(mentionList(playhouse, taskID).recentIDs, 'A recent mention of a task now Done is dropped.').toEqual([])

  const eventsBeforeOpen = playhouse.diagnostics().length
  await openTask(page, 'Mention task')
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await expect(composer(page), 'The composer takes typing once the history arrives.').toHaveAttribute('contenteditable', 'true', { timeout: 10_000 })
  await composer(page).click()
  await page.keyboard.type('run @')
  await expect(menu(page), 'Typing @ opens the mention menu.').toBeVisible({ timeout: 10_000 })
  // The composer reads its mention list only once the conversation is shown (here, when its @ opens),
  // so the open's history read never waits behind the skill, MCP and agent folder scans.
  const openEvents = () => playhouse.diagnostics().slice(eventsBeforeOpen)
  const isMentionRead = (event: Record<string, any>) => event.event === 'bridge.request.started' && event.command === 'mentions.list'
  await expect.poll(() => openEvents().some(isMentionRead), { timeout: 10_000, message: 'The task reads its mention list.' }).toBe(true)
  // The opening history read (its daemon request) comes before the task's first mention list read,
  // which the composer starts only once its @ list opens.
  const events = playhouse.diagnostics()
  const mentionRead = events.findIndex((event, index) => index >= eventsBeforeOpen && isMentionRead(event))
  const historyRead = events.findIndex((event, index) => index >= eventsBeforeOpen && event.event === 'bridge.request.started' && event.command === 'conversation.history')
  expect(historyRead, 'Opening the task reads its history.').toBeGreaterThanOrEqual(0)
  expect(historyRead, 'The mention list is read only after the conversation history.').toBeLessThan(mentionRead)
  const menuBox = (await menu(page).boundingBox())!, composerBox = (await composer(page).boundingBox())!
  expect(menuBox.y + menuBox.height, 'The menu opens above the composer, leaving the typed text visible.').toBeLessThanOrEqual(composerBox.y + 1)
  await expect(page.getByTestId('mention-item-mention-skill')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('mention-item-mention-repo/AGENTS.md'), "The repository's rule file is not listed.").toHaveCount(0)
  const rows = await menuRows(page)
  expect(rows[0], 'Before anything was mentioned, the whole list shows, a skill first.').toBe(handles[0])
  expect(rows, "The menu keeps the catalog's order: skills, MCP servers, agents, repositories, tasks.").toEqual(handles.slice(0, rows.length))
  // Browsing groups the rows under one header per kind, each between its kind's rows and the previous kind's.
  const sectionTitles: [string, string][] = [['skill', 'Skills'], ['mcp', 'MCP servers'], ['agent', 'Agents'], ['repository', 'Repositories'], ['task', 'Tasks']]
  await expect(page.locator('[data-testid^="mention-section-"]'), 'Each kind has exactly one header.').toHaveCount(sectionTitles.length)
  let previousLast: Locator | undefined
  for (const [kind, title] of sectionTitles) {
    const header = page.getByTestId(`mention-section-${kind}`)
    await expect(header).toHaveText(title)
    const kindHandles: string[] = items.filter(item => item.kind === kind).map(item => item.handle)
    expect(kindHandles.length, `The catalog lists ${title}.`).toBeGreaterThan(0)
    const first = page.getByTestId(`mention-item-${kindHandles[0]}`)
    await first.scrollIntoViewIfNeeded()
    expect(await midY(header), `The ${title} header sits above its rows.`).toBeLessThan(await midY(first))
    if (previousLast) expect(await midY(previousLast), `The ${title} header sits below the previous kind's rows.`).toBeLessThan(await midY(header))
    previousLast = page.getByTestId(`mention-item-${kindHandles[kindHandles.length - 1]}`)
  }
  await expect(page.getByTestId('mention-item-mention-skill'), "A row shows the item's title and its detail.")
    .toHaveAttribute('data-accessibility-value', 'Skill: mention-skill — A skill to mention')
  expect(await page.getByTestId('mention-item-Other-mention-task').getAttribute('data-accessibility-value'), "A task's row shows its title, not its handle.")
    .toMatch(/^Task: Other mention task — /)
  await expect(page.getByTestId('mention-menu-title'), 'Browsing shows the kind headers instead of one title.').toHaveCount(0)
  for (const row of ['mention-skill', 'docs-server', 'reviewer', 'mention-repo', 'Other-mention-task']) expect(rows, `The menu lists ${row}.`).toContain(row)
  await expect(page.getByTestId('mention-item-Reviewed-mention-task'), "The Done task is not listed, though the board's tasks are.").toHaveCount(0)
  await page.getByTestId('mention-item-mention-skill').scrollIntoViewIfNeeded()
  expect(await highlighted(page)).toBe(rows[0])
  await page.keyboard.press('ArrowDown')
  await expect.poll(() => highlighted(page), { timeout: 5_000, message: 'Down moves the highlight to the next row.' }).toBe(rows[1])
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowUp')
  await expect.poll(() => highlighted(page), { timeout: 5_000, message: 'Up moves it back.' }).toBe(rows[1])
  await expect(page.locator('[data-testid^="mention-item-"][aria-pressed="true"]'), 'Only the highlighted row is selected.').toHaveCount(1)
  await attachScreenshot(page, CASE, 'Mention menu listing skills, MCP servers and agents under kind headers')
  await attachElementScreenshot(menu(page), CASE, 'Mention menu, full list')

  await page.keyboard.type('mention-skill')
  await page.getByTestId('mention-item-mention-skill').click()
  await expect(composer(page).locator('.mention')).toHaveText('@mention-skill')
  await page.keyboard.type('@file.txt @unknown ')
  await expect(composer(page).locator('.mention')).toHaveCount(1)
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('@')
  await page.keyboard.type('rev')
  await expect.poll(async () => (await menuRows(page))[0] === 'reviewer' && await highlighted(page) === 'reviewer',
    { timeout: 5_000, message: 'Typing after @ filters, handle prefixes first, and highlights the first match.' }).toBe(true)
  await expect(page.getByTestId('mention-item-mention-skill'), "Rows that don't match the query are filtered out.").toHaveCount(0)
  await expect(page.getByTestId('mention-item-Reviewed-mention-task'), 'A Done task matching the query is not suggested.').toHaveCount(0)
  await expect(page.getByTestId('mention-menu-title')).toHaveText('Mention matching “rev”')
  await expect(page.getByTestId('mention-section-agent'), "A query's matches are one list under one header.").toHaveCount(0)
  await attachElementScreenshot(menu(page), CASE, 'Mention menu filtered by the typed query')
  await page.keyboard.press('Enter')
  await expect.poll(() => composerValue(page), { timeout: 5_000, message: 'Return inserts the highlighted mention.' }).toBe('@reviewer ')
  await expect(menu(page)).toHaveCount(0, { timeout: 5_000 })

  await page.keyboard.type('check @zzz-nothing')
  const empty = page.getByTestId('mention-menu-empty')
  await expect(empty).toBeVisible({ timeout: 5_000 })
  await expect(empty, 'A query nothing matches shows an empty state.').toContainText('Nothing to mention matches')
  for (let index = 0; index < '@zzz-nothing'.length; index++) await page.keyboard.press('Backspace')
  await page.keyboard.type('@mention-re')
  const repositoryRow = page.getByTestId('mention-item-mention-repo')
  await expect(repositoryRow).toBeVisible({ timeout: 5_000 })
  await repositoryRow.click()
  await expect.poll(() => composerValue(page), { timeout: 5_000, message: 'A click inserts the clicked mention.' }).toBe('@reviewer check @mention-repo ')
  await composer(page).click()
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+ArrowDown' : 'Control+End')
  await page.keyboard.type('and @docs')
  await expect.poll(() => highlighted(page), { timeout: 5_000 }).toBe('docs-server')
  await page.keyboard.press('Tab')
  await expect.poll(() => composerValue(page), { timeout: 5_000, message: 'Tab inserts the highlighted mention.' }).toBe('@reviewer check @mention-repo and @docs-server ')

  await page.keyboard.type('then @')
  await expect(menu(page)).toBeVisible({ timeout: 5_000 })
  await page.keyboard.press('Escape')
  await expect(menu(page), 'Escape closes the menu.').toHaveCount(0, { timeout: 5_000 })
  expect(await composerValue(page), 'Escape keeps the typed text.').toBe('@reviewer check @mention-repo and @docs-server then @')
  await page.keyboard.press('Backspace')
  await page.keyboard.type('report back.')
  await attachScreenshot(page, CASE, 'Composer with mentions typed')
  await expect(page.getByTestId('message-composer-scroll-view').locator('.mention')).toHaveText(['@reviewer', '@mention-repo', '@docs-server'])
  expect(await composer(page).locator('.mention').first().evaluate(mark => {
    const probe = document.createElement('span')
    probe.style.color = 'var(--ph-color-accent)'
    mark.parentElement!.appendChild(probe)
    const accent = getComputedStyle(probe).color
    probe.remove()
    return getComputedStyle(mark).color === accent && accent !== getComputedStyle(mark.parentElement!).color
  })).toBe(true)
  await attachElementScreenshot(page.getByTestId('message-composer-scroll-view'), CASE, 'Composer mentions close up')

  const typed = '@reviewer check @mention-repo and @docs-server then report back.'
  await expect.poll(() => composerValue(page)).toBe(typed)
  await page.getByTestId('send-message-button').click()
  const sentText = () => playhouse.claudePrompts(claude).find(text => text.startsWith(typed))
  await expect.poll(() => sentText() !== undefined, { timeout: 20_000, message: 'The message reaches Claude Code.' }).toBe(true)
  const sent = sentText()!
  expect(sent.startsWith(typed + '\n\n<playhouse-mentions>\n'), sent).toBe(true)
  expect(sent.split('\n').filter(line => line.startsWith('- @')).length, sent).toBe(3)
  expect(sent, sent).toContain('- @reviewer (agent): the Claude Code subagent `reviewer` defined in `')
  expect(sent, sent).toContain('.codex/agents/reviewer.toml`')
  const repositoryLine = (path: string) => `- @mention-repo (repository): the Git repository at \`${path}\`; this task works on it in its worktree \`${worktree}\``
  expect([repository, playhouse.stored(repository)].some(path => sent.includes(repositoryLine(path))), sent).toBe(true)
  expect(sent, sent).toContain('- @docs-server (mcp): the MCP server `docs-server`')
  const bubbles = page.locator('[data-testid^="user-message-"]').filter({ hasText: typed })
  await expect(bubbles.first()).toBeVisible({ timeout: 10_000 })
  expect(await bubbles.first().textContent(), 'The transcript hides the mention block.').not.toContain('playhouse-mentions')
  // The fixture turn reports no outcome, so Playhouse nudges it once it completes.
  await expect(page.locator('[data-testid^="playhouse-message-"]').first(), 'The sent turn completes before the composer is used again.').toBeAttached({ timeout: 30_000 })
  await expect(bubbles, 'The live message and the one persisted with its mention block are one bubble.').toHaveCount(1, { timeout: 10_000 })
  expect(playhouse.cli('task', 'get', taskID).savedPrompt, "The task's saved prompt keeps the typed text.").toBe(typed)
  await attachScreenshot(page, CASE, 'Sent message with its mentions')
  await expect(bubbles.first().locator('.mention')).toHaveText(['@reviewer', '@mention-repo', '@docs-server'])
  expect(await bubbles.first().locator('.mention').first().evaluate(mark => {
    const probe = document.createElement('span')
    probe.style.color = 'var(--ph-color-accent)'
    mark.parentElement!.appendChild(probe)
    const accent = getComputedStyle(probe).color
    probe.remove()
    return getComputedStyle(mark).color === accent && accent !== getComputedStyle(mark.parentElement!).color
  })).toBe(true)
  await attachElementScreenshot(bubbles.first(), CASE, 'Sent message close up')

  const recentIDs = mentionList(playhouse, taskID).recentIDs
  expect(recentIDs.slice(0, 1), 'Sent mentions become recent, in order.').toEqual(['agent:reviewer'])
  expect([`repository:${repository}`, `repository:${playhouse.stored(repository)}`], 'The repository is the second recent mention.').toContain(recentIDs[1])
  expect(recentIDs.length).toBe(3)
  await composer(page).click()
  await page.keyboard.type('@')
  await expect(menu(page)).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => menuRows(page), { timeout: 10_000, message: 'An empty query now shows the recent mentions, most recent first.' })
    .toEqual(['reviewer', 'mention-repo', 'docs-server'])
  await expect(page.getByTestId('mention-menu-title')).toHaveText('Recent mentions')
  await expect(page.locator('[data-testid^="mention-section-"]'), 'Recent mentions are one list under one header, without kind headers.').toHaveCount(0)
  await attachElementScreenshot(menu(page), CASE, 'Mention menu showing recent mentions')
  // Moving the keyboard out of the composer closes the menu; typing there again reopens it.
  await page.getByTestId('conversation-scroll-view').first().click({ position: { x: 20, y: 20 } })
  await expect(menu(page), 'The menu closes when the composer loses focus.').toHaveCount(0, { timeout: 5_000 })
  await composer(page).click()
  await page.keyboard.press('Backspace')
  await page.keyboard.type('@')
  await expect(menu(page), 'Typing in the composer again reopens the menu.').toBeVisible({ timeout: 5_000 })
  await page.keyboard.press('Escape')
  await page.keyboard.press('Backspace')
  await expect.poll(() => composerValue(page)).toBe('')

  // Steering a held Codex turn from the composer expands its mentions, Codex's agent file first.
  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Mention steer task')
  await expect(composer(page)).toHaveAttribute('contenteditable', 'true', { timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type('Hold this turn for a steer.')
  const send = page.getByTestId('send-message-button')
  await expect(send, "Send is enabled once the steer task's history has loaded.").toBeEnabled({ timeout: 15_000 })
  await send.click()
  const release = () => writeFileSync(`${codex}.resolve-continue`, 'Release the active turn.\n')
  try {
    await expect.poll(() => existsSync(`${codex}.resolve-ready`), { timeout: 20_000, message: 'The fixture holds the Codex turn.' }).toBe(true)
    // A steer that misses its turn is queued as typed; it is expanded only when it is sent.
    writeFileSync(`${codex}.reject-next-steer`, 'The expected turn ID is stale.\n')
    const steerTaskID = playhouse.taskID('Mention steer task')
    await expect(composer(page)).toHaveAttribute('contenteditable', 'true', { timeout: 10_000 })
    await composer(page).click()
    await page.keyboard.type('@helper later')
    await expect(menu(page), 'The space after a mention closes the menu.').toHaveCount(0, { timeout: 5_000 })
    await page.keyboard.press(process.platform === 'darwin' ? 'Meta+Enter' : 'Control+Enter')
    const queuedTexts = () => (playhouse.cli<any[]>('conversation', 'queue-list', steerTaskID) ?? []).map(row => row.text)
    await expect.poll(queuedTexts, { timeout: 10_000, message: 'A missed steer is queued as typed, not expanded.' }).toEqual(['@helper later'])
    const queuedID = playhouse.cli<any[]>('conversation', 'queue-list', steerTaskID)[0].id
    const queuedText = page.getByTestId(`queued-message-text-${queuedID}`)
    await expect(queuedText).toBeVisible({ timeout: 10_000 })
    await expect(queuedText, 'The queued follow-up shows only the typed text.').toHaveText('@helper later')
    playhouse.cli('conversation', 'queue-remove', steerTaskID, queuedID)
    await expect.poll(() => composerValue(page), { timeout: 10_000 }).toBe('')
    await composer(page).click()
    await page.keyboard.type('Hurry, @rev')
    await expect(page.getByTestId('mention-item-reviewer')).toBeVisible({ timeout: 10_000 })
    await page.keyboard.press('Enter')
    await expect.poll(() => composerValue(page), { timeout: 5_000 }).toBe('Hurry, @reviewer ')
    await page.keyboard.press(process.platform === 'darwin' ? 'Meta+Enter' : 'Control+Enter')
    await expect.poll(() => composerValue(page), { timeout: 10_000, message: 'The steer is accepted and clears the draft.' }).toBe('')
    const steerBubbles = page.locator('[data-testid^="user-message-"]').filter({ hasText: 'Hurry, @reviewer' })
    await expect(steerBubbles.first()).toBeVisible({ timeout: 10_000 })
    // The provider echoes the steer with its mention block; it must still match the local copy.
    await page.waitForTimeout(3_000)
    await expect(steerBubbles, 'The steer shows once.').toHaveCount(1)
    expect(await steerBubbles.first().textContent(), 'The steered message hides its mention block.').not.toContain('playhouse-mentions')
    await attachScreenshot(page, CASE, 'Steered message with its mention')
  } finally {
    release()
  }
  const steerText = () => {
    if (!existsSync(`${codex}.history`)) return undefined
    try {
      const requests: any[] = JSON.parse(readFileSync(`${codex}.history`, 'utf8')).steerRequests ?? []
      return requests.length ? requests.flatMap(request => request.input ?? []).map((input: any) => input.text ?? '').join('') : undefined
    } catch { return undefined }
  }
  await expect.poll(() => steerText() !== undefined, { timeout: 20_000, message: 'Codex receives the steer.' }).toBe(true)
  const steered = steerText()!
  expect(steered.startsWith('Hurry, @reviewer\n\n<playhouse-mentions>\n'), steered).toBe(true)
  expect(steered.split('<playhouse-mentions>').length, 'The steer is expanded exactly once.').toBe(2)
  const agentLine = steered.split('\n').find(line => line.startsWith('- @reviewer (agent): '))
  expect(agentLine, steered).toBeTruthy()
  expect(agentLine!.indexOf('Codex agent `reviewer`'), 'A Codex task names Codex\'s agent file first.').toBeGreaterThanOrEqual(0)
  expect(agentLine!.indexOf('Codex agent `reviewer`')).toBeLessThan(agentLine!.indexOf('Claude Code subagent'))

  const doneMessage = 'Ping @Reviewed-mention-task again.'
  playhouse.cli('conversation', 'send', taskID, '--message', doneMessage)
  const doneSent = () => playhouse.claudePrompts(claude).find(text => text.startsWith(doneMessage))
  await expect.poll(() => doneSent() !== undefined, { timeout: 20_000 }).toBe(true)
  expect(doneSent(), 'A mention of a Done task is sent as typed, without a mention block.').toBe(doneMessage)

  const unknown = playhouse.cliFailure('mentions', 'list', '--task', crypto.randomUUID())
  expect(unknown.status).toBe(3)
  expect(unknown.code).toBe('not_found')
  const missing = playhouse.cliFailure('mentions', 'list')
  expect(missing.status).toBe(2)
  expect(missing.code).toBe('invalid_argument')
})
