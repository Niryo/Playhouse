import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { deflateSync } from 'node:zlib'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import {
  conversationExecute, conversationRows, expectTranscriptEndsWithoutOverscroll, historyReads, isVisibleIn, openTask, ordinaryMessages,
  renderedCount, returnToBoard, revealWholeTranscript, scrollUntil, scrollValue, scrollView, transcriptRow
} from './support/transcript'

const CASE = 'test_conversation_history_pages_claude_transcript_from_store'

/** A solid 48 × 48 teal PNG, as the native case draws with NSBitmapImageRep. */
function tealPNG(): Buffer {
  const crc = (buffer: Buffer) => {
    let c = ~0
    for (const byte of buffer) { c ^= byte; for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1)) }
    return ~c >>> 0
  }
  const chunk = (type: string, data: Buffer) => {
    const length = Buffer.alloc(4); length.writeUInt32BE(data.length)
    const body = Buffer.concat([Buffer.from(type), data])
    const sum = Buffer.alloc(4); sum.writeUInt32BE(crc(body))
    return Buffer.concat([length, body, sum])
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(48, 0); header.writeUInt32BE(48, 4); header[8] = 8; header[9] = 6
  const row = Buffer.concat([Buffer.from([0]), Buffer.from(Array.from({ length: 48 }, () => [26, 153, 179, 255]).flat())])
  const pixels = Buffer.concat(Array.from({ length: 48 }, () => row))
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', header), chunk('IDAT', deflateSync(pixels)), chunk('IEND', Buffer.alloc(0))])
}

function readPages(playhouse: Playhouse, taskID: string, full: any) {
  const readsBefore = historyReads(playhouse, taskID).length
  const pages = [playhouse.cli('conversation', 'history', taskID, '--limit', '40')]
  while ((pages[0].earlierMessageCount ?? 0) > 0) {
    pages.unshift(playhouse.cli('conversation', 'history', taskID, '--limit', '40', '--before', pages[0].messages[0].id))
  }
  expect(pages.flatMap(page => page.messages), 'Pages join into the complete ordered history, images included.').toEqual(full.messages)
  for (const page of pages) {
    expect(page.activities ?? [], "Every page carries the conversation's activities.").toEqual(full.activities ?? [])
    expect(page.providerBoundaries ?? []).toEqual(full.providerBoundaries ?? [])
  }
  expect(pages.slice(1).every(page => page.messages.every((message: any) => !(message.imageDataURLs?.length))),
    'Only the page holding the image message carries image data.').toBe(true)
  // These pages' own reads (40 messages each); an open window may still read its newest page meanwhile.
  const reads = historyReads(playhouse, taskID).slice(readsBefore).filter(read => read.messageLimit === '40')
  expect(new Set(reads.map(read => read.source)), 'A Claude page is read from the stored turns it covers.').toEqual(new Set(['stored-page']))
  expect(reads.map(read => read.hydratedImageMessageCount)).toEqual([...Array(pages.length - 1).fill('0'), '1'])
  return pages
}

// case-contract: test_conversation_history_pages_claude_transcript_from_store | Claude turns are stored row by row in the SQLite conversation store: a user image is kept out of the message text payload, and recording a later turn writes only that turn's own rows without rewriting earlier turns. CLI/XPC history stays complete by default; with --limit it reads only the stored turns covering the newest messages and returns those messages plus the count of earlier ones, and --before pages backward to the first message, with pages that join into the complete ordered history, carry its activities, and fill in the image only on the page that holds its message; this still holds after another turn completes. A non-positive or non-numeric limit fails with invalid_argument, an unknown --before message fails with not_found, and an empty conversation returns an empty page. Reopening the conversation in the visible UI reads only the newest page and pins the latest turn, scrolling straight down keeps the latest question pinned when the turn fits, or reaches the last row without blank overscroll when the turn is taller, and the buffer reads the older page from the store after the initial opening, while filling in the background or during upward scrolling. Continuing upward reaches the first turn and its image, and a turn sent afterwards from the composer keeps the earlier pages loaded without reading them again. A Claude conversation that never chose a model resolves it from its stored turns, in CLI/XPC reads and in the reopened composer’s picker: the newest assistant message that names a model, not an older turn’s model or the provider-wide remembered selection.
test('test_conversation_history_pages_claude_transcript_from_store', async ({ playhouse }) => {
  test.setTimeout(600_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-long-history')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.cli('task', 'create', '--title', 'Claude paged history', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const empty = playhouse.cli('conversation', 'history', taskID, '--limit', '10')
  expect(empty.messages.length, 'An empty conversation is an empty page.').toBe(0)
  expect(empty.earlierMessageCount).toBe(0)

  const image = join(playhouse.dataDirectory, 'first-turn.png')
  writeFileSync(image, tealPNG())
  playhouse.cli('conversation', 'send', taskID, '--message', 'Long history turn 1.', '--image', image)
  const key = taskID.toUpperCase()
  const storedTurnsBefore = new Set(conversationRows(playhouse, `SELECT id FROM conversation_turns WHERE task_id = '${key}'`).map(row => row[0]))
  expect(storedTurnsBefore.size, 'The first Claude turn is stored as rows.').toBeGreaterThan(0)
  const imageRows = conversationRows(playhouse, `SELECT payload, image_data_urls FROM conversation_messages WHERE task_id = '${key}' AND image_data_urls IS NOT NULL`)
  expect(imageRows.length, 'The user image is stored once, in its own column.').toBe(1)
  expect(JSON.parse(imageRows[0][0]!).imageDataURLs?.length ?? 0, 'Image data stays out of the message text payload.').toBe(0)
  expect(JSON.parse(imageRows[0][1]!)[0].startsWith('data:image/png;base64,'), 'The image column holds the image data URL.').toBe(true)
  conversationExecute(playhouse, `
    CREATE TABLE test_row_writes (kind TEXT NOT NULL, turn_id TEXT NOT NULL);
    CREATE TRIGGER test_message_insert AFTER INSERT ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', NEW.turn_id); END;
    CREATE TRIGGER test_message_update AFTER UPDATE ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', NEW.turn_id); END;
    CREATE TRIGGER test_message_delete AFTER DELETE ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', OLD.turn_id); END;
    CREATE TRIGGER test_activity_write AFTER UPDATE ON conversation_activities BEGIN INSERT INTO test_row_writes VALUES ('activity', NEW.turn_id); END;
    CREATE TRIGGER test_turn_write AFTER UPDATE ON conversation_turns BEGIN INSERT INTO test_row_writes VALUES ('turn', NEW.id); END;`)
  playhouse.cli('conversation', 'send', taskID, '--message', 'Long history turn 2.')
  const writes = conversationRows(playhouse, 'SELECT kind, turn_id FROM test_row_writes')
  conversationExecute(playhouse, `
    DROP TRIGGER test_message_insert; DROP TRIGGER test_message_update; DROP TRIGGER test_message_delete;
    DROP TRIGGER test_activity_write; DROP TRIGGER test_turn_write; DROP TABLE test_row_writes;`)
  expect(writes.filter(row => row[0] === 'message').length, 'The second turn records its own messages.').toBeGreaterThanOrEqual(31)
  expect(writes.filter(row => storedTurnsBefore.has(row[1])), 'Recording a later turn must not rewrite any row of an earlier turn.').toEqual([])
  playhouse.cli('conversation', 'send', taskID, '--message', 'Long history turn 3.')
  playhouse.cli('conversation', 'send', taskID, '--message', 'Say hello.')

  const full = playhouse.cli('conversation', 'history', taskID)
  expect(full.earlierMessageCount, 'Default history is complete, not a page.').toBeUndefined()
  const allMessages: any[] = full.messages
  const messages = ordinaryMessages(allMessages)
  expect(messages.length).toBe(95)
  const total = allMessages.length
  expect(total).toBe(96)
  expect(messages[0].text).toBe('Long history turn 1.')
  expect(messages[messages.length - 1].text).toBe('OK.')
  expect(messages[0].imageDataURLs?.length, 'Complete history includes the stored image.').toBe(1)
  const pages = readPages(playhouse, taskID, full)
  expect(pages.map(page => page.messages.length)).toEqual([16, 40, 40])
  expect(pages.map(page => page.earlierMessageCount ?? -1)).toEqual([0, 16, 56])
  for (const limit of ['0', '-3', 'many']) expect(playhouse.cliFailure('conversation', 'history', taskID, '--limit', limit).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('conversation', 'history', taskID, '--limit', '5', '--before', 'no-such-message').code).toBe('not_found')

  const firstUserID = messages[0].id
  const latestUserID = messages[messages.length - 2].id
  const readsBeforeOpen = historyReads(playhouse, taskID).length
  await openTask(page, 'Claude paged history')
  const latestQuestion = page.getByTestId(`user-message-${latestUserID}`)
  const oldest = page.getByTestId(`user-message-${firstUserID}`)
  await expect.poll(() => scrollValue(page), { timeout: 20_000, message: 'Reopening loads only the newest page and pins the latest turn.' })
    .toMatch(new RegExp(` of ${total} messages$`))
  await expect.poll(() => isVisibleIn(page, latestQuestion), { timeout: 5_000, message: 'The latest question is visible on open.' }).toBe(true)
  await expect(oldest, 'The first turn is not loaded with the newest page.').toHaveCount(0)
  const openReads = historyReads(playhouse, taskID).slice(readsBeforeOpen)
  expect(openReads[0]?.messageLimit === '80' && openReads[0]?.returnedMessageCount === '80' &&
    openReads[0]?.earlierMessageCount === String(total - 80) && openReads[0]?.source === 'stored-page',
    'The first read on opening returns only the newest 80 stored messages.').toBe(true)
  expect(openReads.some(read => read.returnedMessageCount === String(total)), 'Opening never reads the whole conversation.').toBe(false)
  await attachScreenshot(page, CASE, 'paged-claude-history-opens-on-the-latest-turn')
  await expectTranscriptEndsWithoutOverscroll(page, latestQuestion, transcriptRow(page, allMessages[allMessages.length - 1]), false)
  await attachScreenshot(page, CASE, 'paged-claude-history-scrolled-to-the-bottom')

  const olderPageWasRead = () => historyReads(playhouse, taskID).slice(readsBeforeOpen).some(read =>
    read.beforeMessageProvided === 'true' && read.returnedMessageCount === String(total - 80) && read.earlierMessageCount === '0' &&
    read.deferredImageMessageCount === '1')
  await scrollUntil(page, async () => olderPageWasRead())
  expect(olderPageWasRead(), 'The older page is read after the opening read, leaving its image to load when shown.').toBe(true)
  await attachScreenshot(page, CASE, 'older-claude-page-read-from-the-store')
  await expect.poll(() => renderedCount(page), { message: 'Scrolling on reveals the messages of the older page.' }).toBeGreaterThan(80)
  await revealWholeTranscript(page)
  expect(await scrollValue(page)).toBe(`Showing latest ${total} of ${total} messages`)
  await scrollView(page).evaluate(element => { element.scrollTop = 0 })
  await scrollUntil(page, () => isVisibleIn(page, oldest))
  await expect.poll(() => isVisibleIn(page, oldest), { timeout: 5_000, message: 'Scrolling to the top shows the first turn.' }).toBe(true)
  const firstImage = page.getByTestId(`chat-image-${firstUserID}-0`)
  await expect(firstImage, "The first turn's image loads once its message is shown.").toBeAttached({ timeout: 5_000 })
  await scrollUntil(page, () => isVisibleIn(page, firstImage))
  await expect.poll(() => isVisibleIn(page, firstImage), { message: "The first turn's image is shown in the transcript." }).toBe(true)
  const firstAnswer = page.getByTestId(`assistant-message-${messages[1].id}`)
  await expect.poll(() => isVisibleIn(page, firstAnswer)).toBe(true)
  expect((await oldest.boundingBox())!.y, 'Older pages keep chronological order.').toBeLessThan((await firstAnswer.boundingBox())!.y)
  await attachScreenshot(page, CASE, 'first-claude-turn-and-its-image-loaded-from-the-store')

  // A later turn, sent from the composer, keeps the earlier pages loaded.
  const readsBeforeSend = historyReads(playhouse, taskID).length
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type('Say hello again.')
  await expect(page.getByTestId('send-message-button'), 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await page.getByTestId('send-message-button').click()
  const historyMessageCount = () => playhouse.cli('conversation', 'history', taskID).messages.length
  await expect.poll(historyMessageCount, { timeout: 60_000, message: 'The new turn and its status nudges should finish.' }).toBeGreaterThan(total)
  await expect.poll(() => playhouse.cli('conversation', 'runtime').turns?.length ?? 0, { timeout: 60_000 }).toBe(0)
  const grownTotal = historyMessageCount()
  await expect.poll(() => scrollValue(page), { timeout: 30_000, message: 'The completed turn joins the transcript without dropping the earlier pages.' })
    .toBe(`Showing latest ${grownTotal} of ${grownTotal} messages`)
  await scrollView(page).evaluate(element => { element.scrollTop = 0 })
  await scrollUntil(page, () => isVisibleIn(page, firstImage))
  await expect.poll(async () => await isVisibleIn(page, oldest) && await isVisibleIn(page, firstImage), {
    timeout: 5_000, message: 'The first turn and its image stay loaded after the turn completes.'
  }).toBe(true)
  const sendReads = historyReads(playhouse, taskID).slice(readsBeforeSend)
  expect(sendReads.some(read => read.beforeMessageProvided === 'true'), 'Earlier pages are not read again.').toBe(false)
  expect(sendReads.some(read => read.messageLimit === '80' && read.returnedMessageCount === '80' && Number(read.earlierMessageCount) >= 17),
    'The completed turn brings back only the newest page.').toBe(true)
  const grown = playhouse.cli('conversation', 'history', taskID)
  const grownOrdinary = ordinaryMessages(grown.messages)
  expect(grownOrdinary.length).toBe(97)
  expect(grownOrdinary.slice(0, 95), 'A later turn does not change earlier messages.').toEqual(messages)
  expect(readPages(playhouse, taskID, grown).map(page => page.earlierMessageCount ?? -1)).toEqual([0, grownTotal - 80, grownTotal - 40])

  // A conversation that never chose a model resolves it from its stored turns: the newest
  // assistant message that names one, read without loading the whole conversation.
  await returnToBoard(page)
  const modelTaskID = playhouse.cli('task', 'create', '--title', 'Claude history model', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  for (let turn = 0; turn < 3; turn++) playhouse.cli('conversation', 'send', modelTaskID, '--message', 'Say hello.')
  const modelKey = modelTaskID.toUpperCase()
  const modelTurnIDs = conversationRows(playhouse, `SELECT id FROM conversation_turns WHERE task_id = '${modelKey}' ORDER BY seq`).map(row => row[0])
  expect(modelTurnIDs.length).toBeGreaterThanOrEqual(3)
  conversationExecute(playhouse, `
    UPDATE conversation_messages SET payload = json_set(payload, '$.modelID', 'claude-history-newer')
      WHERE task_id = '${modelKey}' AND json_extract(payload, '$.role') = 'assistant';
    UPDATE conversation_messages SET payload = json_set(payload, '$.modelID', 'claude-history-older')
      WHERE task_id = '${modelKey}' AND turn_id = '${modelTurnIDs[0]}' AND json_extract(payload, '$.role') = 'assistant';
    UPDATE conversation_messages SET payload = json_remove(payload, '$.modelID')
      WHERE task_id = '${modelKey}' AND turn_id = '${modelTurnIDs[modelTurnIDs.length - 1]}';`)
  playhouse.cli('conversation', 'model', taskID, 'set', 'claude-preference-choice')
  for (let read = 0; read < 2; read++) {
    expect(playhouse.cli('conversation', 'model', modelTaskID).modelID,
      'The model comes from the newest stored assistant message that names one.').toBe('claude-history-newer')
  }
  await openTask(page, 'Claude history model')
  const historyModelPicker = page.getByTestId('model-picker-menu')
  await expect(historyModelPicker, 'Opening the conversation shows the model its stored turns last ran on.')
    .toHaveAttribute('aria-label', /claude-history-newer/, { timeout: 10_000 })
  await attachElementScreenshot(historyModelPicker, CASE, 'model-resolved-from-the-conversations-stored-turns')
})
