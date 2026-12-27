import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'

const CASE = 'test_standalone_chat_legacy_hidden_task_migrates'

// case-contract: test_standalone_chat_legacy_hidden_task_migrates | A standalone chat left in the store as a hidden board task is converted once into its own model: it keeps its ID so the existing conversation transcript stays attached, keeps its provider session, carries its in-flight turn state across with the status message and progress report that explain it, is removed from the board so it never lists or resolves as a task, and reopening the chat returns that same migrated chat rather than creating a second one.
test('test_standalone_chat_legacy_hidden_task_migrates', async ({ playhouse }) => {
  const legacyID = playhouse.seedLegacyStandaloneChatTask()
  useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await expect(page.getByTestId('chat-sidebar-button')).toBeVisible({ timeout: 15_000 })

  // The board renders from its own task query, so this is where a leftover hidden task would surface as a card.
  await page.waitForTimeout(3_000)
  await expect(page.getByTestId(`task-card-${legacyID}`), 'A chat migrated off the board must not render as a card.').toHaveCount(0)
  expect(playhouse.cli('task', 'list').tasks, 'The migrated chat must no longer be a board task.').toEqual([])
  expect(playhouse.cliFailure('task', 'get', legacyID).code).toBe('not_found')

  const opened = playhouse.cli('chat', 'open')
  expect(opened.id, 'The migrated chat must keep its ID so its existing transcript stays attached.').toBe(legacyID)
  expect(opened.claudeSessionID, "The chat's provider session must survive migration.").toBe('legacy-chat-session')
  // The turn state must arrive with its explanation, not just the raw status.
  expect(opened.status).toBe('In Progress')
  expect(opened.statusMessage).toBe('Carried from the legacy chat task.')
  expect(opened.progressType).toBe('searching')
  expect(opened.progressLabel).toBe('Searching')
  expect(opened.progressDetail).toBe('Looking into volcanoes')

  await page.getByTestId('chat-sidebar-button').click()
  await expect(page.getByTestId('chat-sidebar'), 'The migrated chat should still open in the sidebar.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'Migrated standalone chat')

  expect(playhouse.cli('chat', 'open').id, 'Migration must run once, not create a second chat.').toBe(legacyID)
})
