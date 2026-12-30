import type { Locator, Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  clearClipboard, clipboardText, expectText, openTokenStats, revealRawInputRow, runClaudeTokenWasteTurn, showSection, textOf, wasteLogLength
} from './support/usage'

/**
 * The raw input sheet (RawInputViews, PlayhouseUITests+Cases25): what a model was sent, item by
 * item, paged from the daemon's `task raw-input` and read back with `task raw-input-text`.
 */

const PAGES = 'test_task_raw_input_pages_final_transcript_without_duplicates'
const REQUEST = 'test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order'

/** Scrolls `container` with the wheel until `target` is in the page (a lazily loaded row or line). */
async function scrollUntilAttached(page: Page, container: Locator, target: Locator, attempts: number, delta: number) {
  for (let attempt = 0; attempt < attempts && !(await target.count()); attempt++) {
    await container.hover()
    await page.mouse.wheel(0, delta)
    await page.waitForTimeout(80)
  }
}

async function openRawInput(page: Page, title: string) {
  await openTokenStats(page, title)
  const button = page.getByTestId('token-stats-raw-input-button')
  await expect(button, 'The raw input opens once the map has loaded.').toBeEnabled({ timeout: 10_000 })
  await button.click()
}

// case-contract: test_task_raw_input_pages_final_transcript_without_duplicates | A task with no conversation has no raw input: its page is empty and reading an item's text is not_found. After a Claude Code fixture turn, the raw input lists the final transcript with each item once across pages and without the log a compaction removed; the everything-sent scope adds what was removed, ordering by size lists the largest first, a search finds the log by a word only its full text contains, and a focus item reports its position. An item's full text reads back in chunks that end on a line break and join to the exact text, with the call that produced it named. An unknown agent or item is not_found, and an unknown order or a limit of zero is invalid_argument. In the app, View raw input opens the final transcript, scrolling loads the next page of rows, showing the largest waster opens it in the everything-sent scope with its full text, and scrolling that text reaches its last line.
test('test_task_raw_input_pages_final_transcript_without_duplicates', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const { page, taskID } = await runClaudeTokenWasteTurn(playhouse, 'Claude raw input')
  const everything = playhouse.cli('task', 'raw-input', taskID, '--scope', 'all', '--limit', '1000')
  const allRows = everything.rows as { id: number }[]
  const lastRowID = allRows[allRows.length - 1].id
  expect(allRows.length, 'Enough items that the list needs a second page.').toBeGreaterThan(100)

  await openRawInput(page, 'Claude raw input')
  await expectText(page, 'raw-input-summary', '10 items · 3,160 tokens')
  await expect(page.getByTestId('raw-input-no-selection')).toBeVisible()
  await attachScreenshot(page, PAGES, 'raw-input-opens-on-the-final-transcript-each-item-once')

  await page.getByTestId('raw-input-scope-all').click()
  const summary = page.getByTestId('raw-input-summary')
  await expect.poll(() => textOf(summary), { timeout: 10_000, message: 'Everything sent adds what the compaction removed.' })
    .toMatch(new RegExp(`^${allRows.length} items`))
  await expectText(page, 'raw-input-loaded-rows', `100 of ${allRows.length} loaded`)
  const lastRow = page.getByTestId(`raw-input-row-${lastRowID}`)
  await expect(lastRow, 'Rows past the first page are not loaded yet.').toHaveCount(0)
  await scrollUntilAttached(page, page.getByTestId('raw-input-list'), lastRow, 60, 800)
  await expect(lastRow, 'Scrolling to the end loads the next page of rows.').toBeAttached({ timeout: 10_000 })
  await expectText(page, 'raw-input-loaded-rows', `${allRows.length} of ${allRows.length} loaded`)
  await attachScreenshot(page, PAGES, 'scrolling-the-list-loads-the-next-page')
  await page.getByTestId('close-raw-input-button').click()

  await showSection(page, 'wasters')
  const show = page.getByTestId('token-stats-waster-0-show')
  await expect(show).toBeVisible({ timeout: 5_000 })
  await show.click()
  await expectText(page, 'raw-input-text-label', 'fixturelogs/query_logs')
  const call = page.getByTestId('raw-input-text-call')
  await expect(call, 'A tool result names the call that produced it.').toBeVisible({ timeout: 5_000 })
  const callText = await textOf(call)
  expect(callText.includes('fixturelogs/query_logs') && callText.includes('5000'), `The call names the tool and its arguments: ${callText}`).toBe(true)
  await expect(page.getByTestId('raw-input-text-line-1')).toBeVisible({ timeout: 5_000 })
  await expect.poll(() => textOf(summary), { timeout: 10_000, message: 'A removed waster opens in the everything-sent scope.' })
    .toMatch(new RegExp(`^${allRows.length} items`))
  await attachScreenshot(page, PAGES, 'showing-the-largest-waster-opens-its-full-text')
  const logLength = wasteLogLength()
  const loadedText = page.getByTestId('raw-input-text-loaded')
  await expect.poll(() => textOf(loadedText), { timeout: 10_000 }).toMatch(new RegExp(`of ${logLength} characters loaded$`))
  expect(await textOf(loadedText), 'Only the first chunk of the log is loaded before the text scrolls.').not.toMatch(new RegExp(`^${logLength} of`))
  const lastLine = page.getByTestId('raw-input-text-line-1000')
  await scrollUntilAttached(page, page.getByTestId('raw-input-text'), lastLine, 80, 1500)
  await expect(lastLine, 'Scrolling the text loads its later chunks up to the last line.').toBeAttached({ timeout: 10_000 })
  await expectText(page, 'raw-input-text-loaded', `${logLength} of ${logLength} characters loaded`)
  await lastLine.scrollIntoViewIfNeeded()
  await attachScreenshot(page, PAGES, 'scrolling-the-log-reaches-its-last-line')
  await page.getByTestId('close-raw-input-button').click()
  await page.getByTestId('close-token-stats-button').click()
})

// case-contract: test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order | After a Claude Code fixture session that resumes once its AGENTS.md changed, the raw input's single-request scope lists every item one request sent, in order and with nothing merged, and shows the latest request by default. A request after the resume carries both instruction copies in order, which differ and so are not flagged, while the date reminder sent twice word for word is flagged as a duplicate; a request before the resume carries one copy and no duplicates, and a search keeps each row's position. Each request reports Claude's input with its cache-read and cache-write split, and its items' sizes add up to that input. The request is labelled exact; its text export gives every item's full text under a header naming any duplicate, and its JSON export is the request body with the logged parameters, cache markers, system prompt, tools and messages verbatim, an earlier request's messages being a prefix of a later one's. A request number past the last is not_found, and zero or an unknown export format is invalid_argument. In the app, choosing Single request shows the latest request with its usage, both instruction copies unflagged and the repeated date reminder flagged, stepping back to a request before the resume shows one copy and no flags, Latest returns to the last request, and Copy all copies the whole request as JSON.
test('test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const title = 'Claude instruction resume'
  const { app, page, taskID } = await runClaudeTokenWasteTurn(playhouse, title, 'claude-fixture-ui-instruction-resume', 'Show instruction resume.')

  await openRawInput(page, title)
  const requestScope = page.getByTestId('raw-input-scope-request')
  await expect(requestScope, 'The raw input offers a single-request scope.').toBeVisible({ timeout: 10_000 })
  await requestScope.click()
  await expectText(page, 'raw-input-request-number', 'Request 5 of 5')
  await expectText(page, 'raw-input-summary', '16 items · 9,100 tokens')
  await expectText(page, 'raw-input-request-exactness', 'Exact')
  await expectText(page, 'raw-input-request-usage',
    'Reported input 9,100 (uncached 2 · cache read 9,000 · cache write 98) · items add up to 9,100 · 2 repeated · source sdk')
  await expect(page.getByTestId('raw-input-request-next'), 'The latest request is the last one.').toBeDisabled()
  await expect(page.getByTestId('raw-input-request-latest')).toBeDisabled()
  await expect(page.getByTestId('raw-input-request-time'), 'The request shows when it was sent.').toBeVisible()
  await expect(page.getByTestId('raw-input-request-row-3')).toBeAttached()
  await expect(page.getByTestId('raw-input-request-row-3-repeat'), 'The two AGENTS.md copies differ, so neither is flagged.').toHaveCount(0)
  await expectText(page, 'raw-input-request-row-4-repeat', 'Duplicate 1 of 2')
  await revealRawInputRow(page, 'raw-input-request-row-13')
  await expect(page.getByTestId('raw-input-request-row-11')).toBeAttached()
  await expect(page.getByTestId('raw-input-request-row-11-repeat')).toHaveCount(0)
  await expectText(page, 'raw-input-request-row-12-repeat', 'Duplicate 2 of 2 · first at #5')
  await expect(page.getByTestId('raw-input-request-row-13')).toBeAttached()
  await expect(page.getByTestId('raw-input-request-row-13-repeat'), 'The resumed prompt itself is not a repeat.').toHaveCount(0)
  await attachScreenshot(page, REQUEST, 'the-latest-request-lists-both-agents-md-copies-in-order-and-flags-the-date-reminder-sent-twice')

  await revealRawInputRow(page, 'raw-input-request-row-11')
  await page.getByTestId('raw-input-request-row-11').click()
  const secondLine = page.getByTestId('raw-input-text-line-2')
  await expect(secondLine, 'Selecting the second copy opens its full text.').toBeVisible({ timeout: 10_000 })
  expect(await textOf(secondLine), 'The second copy is the instructions re-read on resume.').toContain('Instruction files were re-read when this session started')
  await attachScreenshot(page, REQUEST, 'the-re-read-agents-md-copy-selected-in-the-request')

  const previous = page.getByTestId('raw-input-request-previous')
  await previous.click()
  await expectText(page, 'raw-input-request-number', 'Request 4 of 5')
  await previous.click()
  await expectText(page, 'raw-input-request-number', 'Request 3 of 5')
  await expectText(page, 'raw-input-summary', '10 items · 4,400 tokens')
  await expect(page.getByTestId('raw-input-request-row-3'), 'The first copy was already sent.').toBeAttached({ timeout: 5_000 })
  await expect(page.getByTestId('raw-input-request-row-3-repeat'), 'Before the resume the instructions were sent once.').toHaveCount(0)
  await expect(page.getByTestId('raw-input-request-row-11'), 'Request 3 sent only ten items.').toHaveCount(0)
  expect(await textOf(page.getByTestId('raw-input-request-usage'))).toContain('items add up to 4,400 · 0 repeated')
  await attachScreenshot(page, REQUEST, 'a-request-before-the-resume-carries-one-agents-md-copy-and-no-repeats')

  await page.getByTestId('raw-input-request-latest').click()
  await expectText(page, 'raw-input-request-number', 'Request 5 of 5')
  await page.getByTestId('raw-input-export-format-json').click()
  await clearClipboard(app)
  await page.getByTestId('raw-input-request-copy-button').click()
  await expectText(page, 'raw-input-request-export-status', 'Copied request 5 as JSON: 16 items')
  const copied = await clipboardText(app)
  expect(copied, 'Copy all puts the request on the pasteboard.').toBeTruthy()
  const body = JSON.parse(copied) as { model?: string; messages: { content: { text?: string }[] }[] }
  expect(body.messages.length, 'The whole request, every message it sent.').toBe(9)
  expect(body.messages[6].content[0].text).toContain('Instruction files were re-read')
  expect(body.messages[0].content[0].text).toContain('Codebase and user instructions are shown below')
  expect(body.model).toBe('claude-fixture')
  await attachScreenshot(page, REQUEST, 'copy-all-copies-the-whole-request-as-json')
  await page.getByTestId('close-raw-input-button').click()
  await page.getByTestId('close-token-stats-button').click()

  const request3 = playhouse.cli('task', 'raw-input', taskID, '--scope', 'request', '--request', '3')
  expect(request3.request?.repeatedItems).toBe(0)
})
