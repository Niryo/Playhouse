import { chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { captureDirectory, expect, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Installing a missing provider's CLI from the composer (PlayhouseUITests+Cases33). With no CLI
 * installed the composer's provider picker (conversation-provider-menu) is the Install AI provider
 * button, and once one is installed the missing ones are Add entries below the installed ones; each
 * runs the daemon's `providers.install`, as the native menu does, then switches the task to it.
 */

const CASE = 'test_provider_install_from_composer'

/** The installer fixture's folder: each provider's CLI fixture is installed here, where its executable points. */
function installerFixture(playhouse: Playhouse) {
  const directory = join(playhouse.dataDirectory, 'provider-install')
  mkdirSync(directory, { recursive: true })
  writeFileSync(join(directory, '.playhouse-bridge-fixture'), 'Playhouse bridge tests own this deterministic fixture (v1).\n')
  const sources = join(repositoryRoot, 'scripts/fixtures')
  for (const module of readdirSync(sources).filter(name => /_fixture_.*\.py$/.test(name))) copyFileSync(join(sources, module), join(directory, module))
  const installer = join(directory, 'provider-installer')
  copyFileSync(join(sources, 'provider-installer-fixture.sh'), installer)
  chmodSync(installer, 0o755)
  copyFileSync(join(sources, 'codex-app-server-fixture.py'), join(directory, 'codex.payload'))
  copyFileSync(join(sources, 'claude-code-fixture.py'), join(directory, 'claude.payload'))
  copyFileSync(join(sources, 'opencode-serve-fixture.py'), join(directory, 'opencode.payload'))
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CODEX_EXECUTABLE: join(directory, 'codex'), PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: join(directory, 'claude'),
    PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: join(directory, 'opencode'), PLAYHOUSE_E2E_PROVIDER_INSTALLER: installer
  })
  return directory
}

/** attachRegionScreenshot: the window cropped to the union of `elements`, with a margin. */
async function attachRegionScreenshot(page: Page, elements: Locator[], name: string) {
  const boxes = (await Promise.all(elements.map(element => element.boundingBox()))).filter(box => !!box)
  expect(boxes.length, `${name}: the region's elements are on screen.`).toBeGreaterThan(0)
  const margin = 8
  const x = Math.max(0, Math.min(...boxes.map(box => box.x)) - margin), y = Math.max(0, Math.min(...boxes.map(box => box.y)) - margin)
  const right = Math.max(...boxes.map(box => box.x + box.width)) + margin, bottom = Math.max(...boxes.map(box => box.y + box.height)) + margin
  await page.screenshot({ path: join(captureDirectory(CASE), `${name}.png`), clip: { x, y, width: right - x, height: bottom - y } })
}

/** openNewTaskConversation: New Task opens an empty conversation. */
async function openNewTaskConversation(page: Page) {
  await expect(page.getByTestId('new-task-button')).toBeEnabled({ timeout: 15_000 })
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('message-composer')).toBeVisible({ timeout: 10_000 })
}

/** The open provider menu's entry, by its identifier. */
const menuItem = (page: Page, id: string) => page.getByRole('menu').getByTestId(id)

/** Opens the provider menu once it is enabled. */
async function openProviderMenu(page: Page) {
  const menu = page.getByTestId('conversation-provider-menu')
  await expect(menu, 'The provider menu is enabled.').toBeEnabled({ timeout: 10_000 })
  await menu.click()
  await expect(page.getByRole('menu'), 'The provider menu opens.').toBeVisible({ timeout: 5_000 })
}

async function closeMenu(page: Page) {
  await page.keyboard.press('Escape')
  await expect(page.getByRole('menu')).toHaveCount(0, { timeout: 5_000 })
}

// case-contract: test_provider_install_from_composer | With no CLI installed, providers list reports Claude Code, Codex CLI and OpenCode missing with their official curl installers, and the composer shows an Install AI provider button whose menu lists Claude, Codex and OpenCode instead of the provider picker, with no model and effort picker beside it. Installing Codex runs its installer once; Codex is then listed as installed and runs the task's turn without a restart, and the provider menu shows Codex with an Add Claude entry, with the model and effort picker back beside it. A new task whose default provider (Claude) is missing starts on the installed Codex instead, without changing the saved default. A failing installer reports its output and leaves Claude missing; adding Claude again installs it and switches the task to Claude, and adding OpenCode then installs it the same way and switches the task to OpenCode, leaving nothing to add. Installing a provider that is already installed doesn't rerun its installer, and an unknown provider is rejected.
test('test_provider_install_from_composer', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const directory = installerFixture(playhouse)
  const installLog = () => existsSync(join(directory, 'installs.log')) ? readFileSync(join(directory, 'installs.log'), 'utf8').split('\n').filter(Boolean) : []
  const statuses = (): Record<string, Record<string, any>> =>
    Object.fromEntries(playhouse.cli<Record<string, any>[]>('providers', 'list').map(status => [status.provider, status]))
  const conversationProvider = (id: string) => playhouse.cli<Record<string, any>>('task', 'get', id).conversationProvider

  // launchApp(defaultParent:)
  playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', join(playhouse.root, 'fixtures'))
  const missing = statuses()
  expect(missing.claude?.isInstalled).toBe(false)
  expect(missing.codex?.isInstalled).toBe(false)
  expect(missing.claude?.installCommand).toBe('curl -fsSL https://claude.ai/install.sh | bash')
  expect(missing.codex?.installCommand).toBe('curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh')
  expect(missing.opencode?.isInstalled).toBe(false)
  expect(missing.opencode?.installCommand).toBe('curl -fsSL https://opencode.ai/v2/install | bash')

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })

  // A New Task conversation: the install and its first turn run there, without reopening it.
  await openNewTaskConversation(page)
  let firstTaskID = ''
  await expect.poll(() => (firstTaskID = playhouse.tasks().find(task => task.title === 'Untitled task')?.id ?? ''),
    { timeout: 10_000, message: 'New Task creates the Untitled task.' }).not.toBe('')
  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu, 'With no provider installed the provider picker becomes Install AI provider.')
    .toHaveAttribute('aria-label', 'Install AI provider', { timeout: 15_000 })
  await expect(page.getByTestId('provider-capabilities-notice'), 'No grey provider notice explains a missing CLI.').toHaveCount(0)
  const modelPicker = page.getByTestId('model-picker-menu')
  await expect(modelPicker, 'With no provider installed the model and effort picker is hidden.').toHaveCount(0)
  await attachRegionScreenshot(page, [providerMenu, page.getByTestId('send-message-button')], 'install-ai-provider-stands-alone-with-no-model-and-effort-picker')
  await openProviderMenu(page)
  const installClaude = menuItem(page, 'conversation-provider-install-claude')
  const installCodex = menuItem(page, 'conversation-provider-install-codex')
  const installOpenCode = menuItem(page, 'conversation-provider-install-opencode')
  await expect(installClaude, 'Install AI provider lists Claude, Codex and OpenCode.').toBeVisible({ timeout: 5_000 })
  await expect(installCodex).toBeVisible()
  await expect(installOpenCode).toBeVisible()
  await expect(installClaude).toHaveText('Claude')
  await expect(installCodex).toHaveText('Codex')
  await expect(installOpenCode).toHaveText('OpenCode')
  await expect(menuItem(page, 'conversation-provider-codex'), 'Nothing to switch to before an install.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'install-ai-provider-lists-the-providers-to-install')
  await attachRegionScreenshot(page, [installClaude, installCodex, installOpenCode], 'install-ai-provider-menu-claude-codex-and-opencode')
  await installCodex.click()
  await expect(providerMenu, 'Installing Codex makes it the task\'s provider.').toHaveAttribute('aria-label', 'Provider: Codex', { timeout: 30_000 })
  await expect(providerMenu).toBeEnabled({ timeout: 30_000 })
  expect(installLog()).toEqual(['codex'])
  expect(statuses().codex?.isInstalled).toBe(true)
  expect(statuses().claude?.isInstalled).toBe(false)
  expect(conversationProvider(firstTaskID)).toBe('codex')
  await expect(modelPicker, 'Once Codex is installed the model and effort picker is back.').toBeVisible({ timeout: 10_000 })

  await openProviderMenu(page)
  await expect(menuItem(page, 'conversation-provider-codex'), 'The menu lists the installed Codex.').toBeVisible({ timeout: 5_000 })
  await expect(menuItem(page, 'conversation-provider-claude'), "Claude isn't offered to switch to while it's missing.").toHaveCount(0)
  await expect(installClaude).toHaveText('Add Claude')
  await attachScreenshot(page, CASE, 'provider-menu-shows-codex-and-add-claude')
  await attachRegionScreenshot(page, [menuItem(page, 'conversation-provider-codex'), installClaude], 'provider-menu-codex-then-add-claude')
  await closeMenu(page)

  // The installed Codex runs the turn, with no restart, in the New Task conversation still open.
  await completeTaskWithFixtureAnswers(playhouse, page, firstTaskID, 'Hello from a freshly installed Codex.')
  // The fixture's answer renames the task; the conversation that stays open is still the New Task's.
  await expect(page.getByTestId('task-view-title'), 'The turn ran in the New Task conversation, which stays open.')
    .toHaveText(String(playhouse.cli<Record<string, any>>('task', 'get', firstTaskID).title), { timeout: 10_000 })
  await expect(page.locator('[data-testid^="user-message-"]').filter({ hasText: 'Hello from a freshly installed Codex.' }).first(),
    'The New Task conversation shows its first turn\'s message without being reopened.').toBeAttached()
  expect(existsSync(join(directory, 'codex.history')), 'The installed Codex ran the turn.').toBe(true)
  await expect(page.getByTestId('conversation-status'), 'The window follows the installed Codex\'s turn.').toHaveText('Review', { timeout: 15_000 })
  await expect(page.getByTestId('model-picker-menu')).toHaveAttribute('aria-label', /GPT-6 Luna/, { timeout: 15000 })
  await attachScreenshot(page, CASE, 'installed-codex-answers-the-turn')

  // A new task whose default provider is missing starts on the installed one, and the saved default stays.
  playhouse.cli('settings', 'set-default-provider', 'claude')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await openNewTaskConversation(page)
  let installTaskID = ''
  await expect.poll(() => (installTaskID = playhouse.tasks().map(task => task.id).find(id => id !== firstTaskID) ?? ''), { timeout: 10_000 }).not.toBe('')
  await expect.poll(() => conversationProvider(installTaskID), { timeout: 15_000, message: 'A new task on the missing Claude should move to the installed Codex.' }).toBe('codex')
  await expect(providerMenu).toHaveAttribute('aria-label', 'Provider: Codex', { timeout: 10_000 })
  await expect(providerMenu).toBeEnabled({ timeout: 10_000 })
  expect(playhouse.cli<Record<string, any>>('settings', 'get').defaultProvider, "Moving to the installed provider isn't the user's choice of default.").toBe('claude')
  await attachScreenshot(page, CASE, 'a-new-task-on-a-missing-default-starts-on-the-installed-codex')

  // A failing installer reports its output and leaves Claude missing.
  writeFileSync(join(directory, 'claude.install-fails'), 'curl: (6) Could not resolve host: claude.ai\n')
  await openProviderMenu(page)
  await expect(installClaude).toBeVisible({ timeout: 5_000 })
  await installClaude.click()
  const error = page.getByTestId('codex-chat-error')
  await expect(error, "The installer's failure is shown.").toContainText('Could not resolve host: claude.ai', { timeout: 20_000 })
  await expect(error).toContainText("Couldn't install Claude Code")
  await expect(providerMenu, "A failed install keeps the task's provider.").toHaveAttribute('aria-label', 'Provider: Codex')
  expect(statuses().claude?.isInstalled).toBe(false)
  await attachScreenshot(page, CASE, 'a-failed-claude-install-shows-the-installers-error')
  await attachRegionScreenshot(page, [error, providerMenu], 'the-installers-error-above-the-composer')

  rmSync(join(directory, 'claude.install-fails'))
  playhouse.cli('settings', 'set-default-provider', 'codex')
  await openProviderMenu(page)
  await expect(installClaude).toBeVisible({ timeout: 5_000 })
  await installClaude.click()
  await expect(providerMenu, 'Adding Claude installs it and switches to it.').toHaveAttribute('aria-label', 'Provider: Claude', { timeout: 30_000 })
  await expect.poll(() => conversationProvider(installTaskID), { timeout: 10_000 }).toBe('claude')
  expect(installLog()).toEqual(['codex', 'claude', 'claude'])
  await expect(error, 'A successful install clears the error.').toHaveCount(0)
  expect(playhouse.cli<Record<string, any>>('settings', 'get').defaultProvider).toBe('claude')
  await openProviderMenu(page)
  await expect(installOpenCode, 'OpenCode is still offered to add.').toBeVisible({ timeout: 5_000 })
  await expect(installOpenCode).toHaveText('Add OpenCode')
  await installOpenCode.click()
  await expect(providerMenu, 'Adding OpenCode installs it and switches to it.').toHaveAttribute('aria-label', 'Provider: OpenCode', { timeout: 30_000 })
  expect(installLog()).toEqual(['codex', 'claude', 'claude', 'opencode'])
  const installed = statuses()
  for (const provider of ['claude', 'codex', 'opencode']) expect(installed[provider]?.isInstalled, `${provider} is installed.`).toBe(true)
  await openProviderMenu(page)
  await expect(menuItem(page, 'conversation-provider-claude')).toBeVisible({ timeout: 5_000 })
  await expect(menuItem(page, 'conversation-provider-codex')).toBeVisible()
  await expect(menuItem(page, 'conversation-provider-opencode')).toBeVisible()
  for (const item of [installClaude, installCodex, installOpenCode]) await expect(item, 'With every provider installed there is nothing to add.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'every-provider-installed-and-opencode-selected')
  await attachRegionScreenshot(page, ['claude', 'codex', 'opencode'].map(id => menuItem(page, `conversation-provider-${id}`)), 'provider-menu-with-every-provider-installed')
  await closeMenu(page)

  // An installed provider isn't installed again, and an unknown provider is rejected.
  playhouse.cli('providers', 'install', 'codex')
  expect(installLog(), "An installed provider isn't installed again.").toEqual(['codex', 'claude', 'claude', 'opencode'])
  const unknown = playhouse.cliFailure('providers', 'install', 'gemini')
  expect(unknown.status).toBe(2)
  expect(unknown.code).toBe('invalid_argument')
})
