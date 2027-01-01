import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { accessSync, chmodSync, constants, existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { accessibilityViolations } from './support/catalog'
import { attachSettings, closeSettings, openSettings, settingsPage } from './support/settings'
import { expect, fixtureTaskPrompt, test as base, type Playhouse } from './support/playhouse'
import { openTask } from './support/transcript'
import { historyTexts, processRunning, streamedEvents, touch } from './support/transcript-resume'
import {
  bundleVersion, checkForUpdatesItem, clickCheckForUpdates, installedCLIVersion, runningUpdateStatus, stagedCopy, previousCopy,
  UpdateFixtures, updateStatus
} from './support/updates'

/**
 * The updater (PlayhouseUITests+Cases33): the title bar's update button and its notice, Settings →
 * Updates and the app menu's Check for Updates…, driven against a stable 0.1.0 copy of the
 * packaged Electron test build and a signed feed served on 127.0.0.1 (tests/support/updates.ts).
 * The window is the development app, which the daemon points at the installed copy through
 * PLAYHOUSE_E2E_UPDATE_TARGET_APP, as the native window is its test build pointed at its copy.
 * The cases where the update replaces the window's own app are in updates-own-app.spec.ts.
 *
 * Native reads the pill's text by OCR and its tooltip from the accessibility help; here the
 * button's rendered text and its title attribute (the atoms' help) are read.
 */

const test = base.extend<{ updates: UpdateFixtures }>({
  updates: async ({ playhouse }, use) => {
    const updates = new UpdateFixtures(playhouse)
    try { await use(updates) } finally { await updates.close() }
  }
})

// These cases install macOS .app bundles, so playwright.config.ts runs them only on macOS. On Linux
// each has an installed-package port on the .deb: scripts/test-linux-electron-update-docker.sh
// (scripts/linux/electron-installed-cases/).

const pill = (page: Page) => page.getByTestId('update-pill')
const notice = (page: Page) => page.getByTestId('update-notice')
const value = (locator: Locator) => locator.getAttribute('data-accessibility-value')
const label = (locator: Locator) => locator.getAttribute('aria-label')

async function launch(playhouse: Playhouse, environment: Record<string, string> = {}): Promise<{ app: ElectronApplication; page: Page }> {
  const saved = { ...playhouse.env }
  Object.assign(playhouse.env, environment)
  try {
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
    return { app, page }
  } finally {
    for (const key of Object.keys(playhouse.env)) if (!(key in saved)) delete playhouse.env[key]
    Object.assign(playhouse.env, saved)
  }
}

/** quits the window the way terminateAppAndWait does, keeping the profile's daemon. */
async function quit(playhouse: Playhouse, app: ElectronApplication) {
  await app.close()
  playhouse.apps.splice(playhouse.apps.indexOf(app), 1)
}

/** openUpdateSettings: Settings… from the app menu, with its Updates section. */
async function openUpdateSettings(app: ElectronApplication, page: Page): Promise<Locator> {
  const settings = settingsPage(await openSettings(app, page))
  await expect(settings.getByTestId('update-settings-summary'), 'Settings should have an Updates section.').toBeVisible({ timeout: 10_000 })
  await settings.getByTestId('update-settings-summary').scrollIntoViewIfNeeded()
  return settings
}

const summary = (settings: Locator) => settings.getByTestId('update-settings-summary')

function expectCLIError(failure: { code?: string }, code: string) {
  expect(failure.code).toBe(code)
}

/** The title-bar button's text as drawn (native reads it by OCR). */
const shownText = async (locator: Locator) => (await locator.innerText()).replace(/\s+/g, ' ').trim()
/** Whether every line of the button's text is drawn whole: none is cut off with an ellipsis. */
const textFits = (locator: Locator) => locator.evaluate(element =>
  [element, ...element.querySelectorAll('*')].every(node => node.scrollWidth <= node.clientWidth + 0.5))

const notes = 'Faster boards and a new update button.'

const CHECK = 'test_update_check_offers_signed_release_on_release_builds'
// case-contract: test_update_check_offers_signed_release_on_release_builds | A development build reports the development phase and refuses to check, download or install, and its Check for Updates menu item is disabled, so it never updates itself. A stable build checks the signed release feed: before a check it is up to date with no offer; a check offers the newer release with its version, release date and notes, shown as a compact Update button at the trailing end of the window's title bar whose tooltip names them, which a fresh read still reports, and finds it through the release's asset list (GitHub's latest-release API) when the feed link fails; the window's check at every launch reaches the feed even within a day, and with the feed gone fails quietly, keeping the offer and the Update button with no error, while the hourly automatic check does not reach the feed again within a day, and a manual check from the app menu then reports the failure; a newer release published within the day is missed by the hourly check but offered at the next launch, where the Update button names it. Update checks can't be turned off: Settings has no daily-check toggle. A newer release built for another architecture or needing a newer macOS is not offered. An app in a folder it can't write to says to move Playhouse to Applications, refuses to check, and doesn't offer even a release it already found, so no update button shows.
test('test_update_check_offers_signed_release_on_release_builds', { annotation: { type: 'app-focus' } }, async ({ playhouse, updates }) => {
  test.setTimeout(20 * 60_000)
  let { app, page } = await launch(playhouse)
  // launch waits for the board. Verify the terminal update state before checking absence.
  expect(updateStatus(playhouse).phase).toBe('development')
  await expect(pill(page), 'A development build never offers an update.').toHaveCount(0)
  let settings = await openUpdateSettings(app, page)
  await expect(summary(settings)).toHaveText('This is a development build. It updates from source, not from releases.')
  await expect(settings.getByTestId('update-check-now-button')).toHaveCount(0)
  await attachSettings(app, settings.page(), CHECK, 'development-build-settings-updates-from-source')
  expect((await checkForUpdatesItem(app))?.enabled, "A development build can't check for updates.").toBe(false)
  expect((await checkForUpdatesItem(app))?.label).toBe('Check for Updates…')
  expect(updateStatus(playhouse).phase).toBe('development')
  for (const command of ['check', 'download', 'install']) expectCLIError(playhouse.cliFailure('update', command), 'development_build')
  await quit(playhouse, app)

  const update = await updates.make()
  expect(updateStatus(playhouse, update.environment).phase, 'Nothing is offered before a check.').toBe('upToDate')
  // The window's automatic check at launch finds the release, here through the release's asset
  // list (GitHub's latest-release API) because the feed link fails.
  const manifestName = update.environment.PLAYHOUSE_E2E_UPDATE_FEED_URL.split('/').pop()!
  expect(manifestName, "Electron continues the native feed.").toBe('playhouse-release.json')
  const brokenLink = { ...update.environment, PLAYHOUSE_E2E_UPDATE_FEED_URL: update.environment.PLAYHOUSE_E2E_UPDATE_FEED_URL.replace(manifestName, 'missing.json') };
  ({ app, page } = await launch(playhouse, brokenLink))
  await expect(pill(page), 'A stable build should show the update button once its check finds 0.2.0.').toBeVisible({ timeout: 30_000 })
  await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')
  expect(await value(pill(page))).toBe('available')
  await expect(pill(page)).toBeEnabled()
  await pill(page).click({ trial: true })
  // It sits on the window's top border: in the title bar at its trailing end, above the board header.
  const box = (await pill(page).boundingBox())!
  const archive = (await page.getByTestId('done-archive-button').boundingBox())!
  const titleBar = (await page.getByTestId('window-title-bar').boundingBox())!
  const width = await page.evaluate(() => innerWidth)
  expect(box.y + box.height, 'The update button sits above the board header.').toBeLessThan(archive.y)
  expect(box.y - titleBar.y, 'The update button sits in the title bar.').toBeLessThan(30)
  expect(box.x + box.width, "The update button sits at the title bar's trailing end.").toBeGreaterThan(width - 40)
  expect(box.height, 'The update button is a compact title-bar pill.').toBeLessThanOrEqual(24)
  expect(await shownText(pill(page)), 'The button reads just Update; its label and tooltip carry the version, not its text.').toBe('Update')
  const help = await pill(page).getAttribute('title')
  expect(help).toContain('Playhouse 0.2.0, released November 18, 2026')
  expect(help).toContain(notes)
  expect(help, 'The tooltip names the release and its notes only.').not.toContain('Click to download')
  expect(await accessibilityViolations(page, '[data-testid="window-title-bar"]'), 'The title bar with its update button has no accessibility violations.').toEqual([])
  await attachScreenshot(page, CHECK, 'update-button-in-the-title-bar')
  await attachElementScreenshot(pill(page), CHECK, 'update-button-close-up')
  let checked: Record<string, any> = {}
  await expect.poll(() => (checked = updateStatus(playhouse, update.environment)).lastCheckedAt, {
    timeout: 5_000, message: 'The check that found the release should be recorded.'
  }).toEqual(expect.any(String))
  expect(checked.available?.notes).toBe(notes)
  const lastChecked = checked.lastCheckedAt

  // Relaunched within the day with the feed gone, the window's check at launch still asks the
  // feed; it fails quietly, so the offer and its button stay and no error is shown.
  await quit(playhouse, app)
  const signedManifest = readFileSync(update.manifest)
  rmSync(update.manifest);
  ({ app, page } = await launch(playhouse, update.environment))
  await expect(pill(page), 'The stored offer should still show.').toBeVisible({ timeout: 20_000 })
  let relaunched: Record<string, any> = {}
  await expect.poll(() => (relaunched = updateStatus(playhouse, update.environment)).lastCheckedAt !== lastChecked, {
    timeout: 15_000, message: 'The check at launch should reach the feed even within a day.'
  }).toBe(true)
  expect(relaunched.phase).toBe('available')
  expect(relaunched.error, 'A failed check at launch must stay quiet.').toBeUndefined()
  await expect(pill(page), 'The offer keeps its button after a quiet failed check.').toHaveAttribute('aria-label', 'Update to 0.2.0')
  await attachScreenshot(page, CHECK, 'relaunch-with-the-feed-gone-keeps-the-update-button')
  await attachElementScreenshot(pill(page), CHECK, 'update-button-kept-after-a-quiet-failed-check')
  // The hourly automatic check after it doesn't reach the feed again within the day.
  const hourly = playhouse.cliWith(update.environment, 'update', 'check', '--automatic', 'true')
  expect(hourly.lastCheckedAt, 'The hourly check must not run again within a day.').toBe(relaunched.lastCheckedAt)
  settings = await openUpdateSettings(app, page)
  await expect(settings.getByTestId('update-current-version')).toHaveText('Playhouse 0.1.0')
  await expect(summary(settings)).toHaveText('Playhouse 0.2.0 is available.')
  expect((await checkForUpdatesItem(app))?.enabled, 'A stable build can check for updates from the app menu.').toBe(true)
  await clickCheckForUpdates(app)
  await expect.poll(() => updateStatus(playhouse, update.environment).phase, { timeout: 15_000, message: 'A manual check with the feed gone should fail.' }).toBe('failed')
  const checkError = updateStatus(playhouse, update.environment).error as string
  expect(checkError).toBeTruthy()
  await expect(summary(settings), `Settings should show why the check failed: ${checkError}`).toHaveText(checkError, { timeout: 10_000 })
  expect(await accessibilityViolations(settings.page(), '[data-testid="update-settings-section"]'), 'Settings → Updates has no accessibility violations.').toEqual([])
  await attachSettings(app, settings.page(), CHECK, 'settings-after-a-manual-check-failed')
  // Update checks can't be turned off.
  await expect(settings.getByTestId('update-auto-check-toggle'), 'Settings has no daily-check toggle.').toHaveCount(0)
  expect(updateStatus(playhouse, update.environment).autoCheck).toBeUndefined()
  await summary(settings).scrollIntoViewIfNeeded()
  await expect(summary(settings), 'The Updates section should be in view.').toBeInViewport({ ratio: 1 })
  await attachSettings(app, settings.page(), CHECK, 'settings-updates-section-check-now-and-no-toggle', settings.getByTestId('update-settings-section'))
  await quit(playhouse, app)

  // A newer release published within the day: the hourly check misses it, and the next launch
  // offers it on the Update button.
  const newer = await updates.make({ root: 'update-fixture-newer', release: { release: '0.3.0' } })
  const missed = playhouse.cliWith(newer.environment, 'update', 'check', '--automatic', 'true')
  expect(missed.available?.version, 'The hourly check must not reach the feed within the day.').toBe('0.2.0');
  ({ app, page } = await launch(playhouse, newer.environment))
  await expect(pill(page), 'The launch check should offer the release published within the day.').toHaveAttribute('aria-label', 'Update to 0.3.0', { timeout: 30_000 })
  const offered = updateStatus(playhouse, newer.environment)
  expect(offered.phase).toBe('available')
  expect(offered.available?.version).toBe('0.3.0')
  expect(offered.error).toBeUndefined()
  expect(await pill(page).getAttribute('title')).toContain('Playhouse 0.3.0, released November 18, 2026')
  await attachScreenshot(page, CHECK, 'relaunch-offers-the-newer-release')
  await attachElementScreenshot(pill(page), CHECK, 'update-to-0.3.0-close-up')
  await quit(playhouse, app)

  // A newer release this Mac can't run is not offered.
  const intel = await updates.make({ root: 'update-fixture-intel', release: { architecture: 'x86_64' } });
  ({ app, page } = await launch(playhouse, intel.environment))
  settings = await openUpdateSettings(app, page)
  await settings.getByTestId('update-check-now-button').click()
  await expect(summary(settings), 'An Intel-only release is not offered on Apple silicon.').toHaveText(/^Up to date\./, { timeout: 15_000 })
  expect(updateStatus(playhouse, intel.environment).available).toBeUndefined()
  await attachSettings(app, settings.page(), CHECK, 'settings-up-to-date-when-the-release-is-intel-only')
  await closeSettings(app, settings.page())
  // The completed check above reports no offer and closeSettings waits for closure.
  await expect(page.getByTestId('board-title')).toBeVisible()
  await expect(pill(page), 'An Intel-only release is never offered.').toHaveCount(0)
  writeFileSync(join(playhouse.dataDirectory, 'Updates/state.json'), '{}')
  const future = await updates.make({ root: 'update-fixture-future-macos', release: { 'minimum-system': '99.0' } })
  const unsupported = playhouse.cliWith(future.environment, 'update', 'check')
  expect(unsupported.phase, 'A release for a future macOS is not offered.').toBe('upToDate')
  expect(unsupported.available).toBeUndefined()
  await quit(playhouse, app)

  // An app in a folder it can't write to, as when run from a disk image, can't replace itself,
  // so even a release it already found isn't offered.
  writeFileSync(update.manifest, signedManifest)
  expect(playhouse.cliWith(update.environment, 'update', 'check').phase).toBe('available')
  const installedFolder = join(update.installedApp, '..')
  chmodSync(installedFolder, 0o555)
  try {
    ({ app, page } = await launch(playhouse, update.environment))
    settings = await openUpdateSettings(app, page)
    await expect(summary(settings), 'Settings should say to move Playhouse to Applications.')
      .toHaveText('Move Playhouse to Applications to receive updates.', { timeout: 15_000 })
    await expect(settings.getByTestId('update-check-now-button')).toHaveCount(0)
    await attachSettings(app, settings.page(), CHECK, 'settings-asks-to-move-playhouse-to-applications')
    const misplaced = updateStatus(playhouse, update.environment)
    expect(misplaced.phase).toBe('misplaced')
    expect(misplaced.available).toBeUndefined()
    expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'check'), 'update_location')
    expect((await checkForUpdatesItem(app))?.enabled, "An app that can't replace itself can't check for updates.").toBe(false)
    await closeSettings(app, settings.page())
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
    await expect(pill(page), "An app that can't replace itself shows no update button.").toHaveCount(0)
    await attachScreenshot(page, CHECK, 'board-without-an-update-button-when-playhouse-cant-replace-itself')
  } finally {
    chmodSync(installedFolder, 0o755)
  }
})

const TAMPER = 'test_update_rejects_tampered_release'
// case-contract: test_update_rejects_tampered_release | A release whose manifest is signed by another key is refused at check time, so nothing is offered and the failure is shown with the signature reason. A release whose archive grew after signing is offered but refused at download for its size, and one with a changed byte of the same size is refused for its checksum: each time nothing is staged beside the installed app, the failure is shown with its reason, installing reports there is nothing ready, and the installed app is untouched.
test('test_update_rejects_tampered_release', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  let update = await updates.make({ tamper: 'signature' })
  let { app, page } = await launch(playhouse, update.environment)
  let settings = await openUpdateSettings(app, page)
  await settings.getByTestId('update-check-now-button').click()
  await expect.poll(() => updateStatus(playhouse, update.environment).phase, { timeout: 15_000 }).toBe('failed')
  await expect(summary(settings), "Settings should say the release's signature was refused.").toHaveText(/signature/i, { timeout: 10_000 })
  expect(updateStatus(playhouse, update.environment).available).toBeUndefined()
  await attachSettings(app, settings.page(), TAMPER, 'release-signed-by-another-key-is-refused')
  await closeSettings(app, settings.page())
  await page.waitForTimeout(2_000)
  await expect(pill(page), 'A refused release is never offered.').toHaveCount(0)
  await attachScreenshot(page, TAMPER, 'board-without-an-update-button-after-the-refused-release')
  await quit(playhouse, app)

  for (const [tamper, reason] of [['archive', 'bytes'], ['checksum', 'checksum']]) {
    rmSync(join(playhouse.dataDirectory, 'Updates'), { recursive: true, force: true })
    update = await updates.make({ tamper });
    ({ app, page } = await launch(playhouse, update.environment))
    await expect(pill(page)).toBeVisible({ timeout: 30_000 })
    await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')
    await pill(page).click()
    await expect(pill(page), `A changed archive (${tamper}) should fail its download check.`).toHaveAttribute('aria-label', 'Update failed', { timeout: 30_000 })
    expect(await value(pill(page))).toBe('failed')
    expect(await pill(page).getAttribute('title')).toContain('Click to try again.')
    await attachScreenshot(page, TAMPER, `update-failed-after-the-archive-${reason}-did-not-match`)
    const status = updateStatus(playhouse, update.environment)
    const error = String(status.error ?? '')
    expect(error, JSON.stringify(status)).toContain(reason)
    settings = await openUpdateSettings(app, page)
    await expect(summary(settings), `Settings should show why the download was refused: ${error}`).toHaveText(error, { timeout: 10_000 })
    await attachSettings(app, settings.page(), TAMPER, `settings-shows-the-${reason}-reason`)
    expect(existsSync(stagedCopy(update.installedApp))).toBe(false)
    expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'install'), 'no_update')
    expect(bundleVersion(update.installedApp)).toBe('0.1.0')
    await quit(playhouse, app)
  }
})

const DOWNLOAD = 'test_update_download_reports_progress_and_cancels'
// case-contract: test_update_download_reports_progress_and_cancels | Downloading a checked release from a feed served over HTTP reports its progress while it runs, rising to the whole archive, and a second download meanwhile is refused as busy. Canceling stops it, keeps the release offered without a failure, and leaves nothing staged or half-downloaded; canceling with no download running is refused. A check when the feed is gone is reported as unreachable and shown as a failed update that keeps the release offered. Retrying once the feed is back downloads and stages the release with progress rising to the whole archive, and a half-written message then holds the restart: it waits to restart into the staged release while the installed app stays the old version.
test('test_update_download_reports_progress_and_cancels', { annotation: { type: 'app-focus' } }, async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  // Slow enough that the download is still running while it is inspected and canceled.
  const update = await updates.make({ servedSeconds: 40 })
  expect(update.environment.PLAYHOUSE_E2E_UPDATE_FEED_URL.startsWith('http://127.0.0.1:')).toBe(true)
  const staged = stagedCopy(update.installedApp)
  const { app, page } = await launch(playhouse, update.environment)
  await expect(pill(page), "The window's check finds 0.2.0 on the served feed.").toBeVisible({ timeout: 30_000 })
  await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')
  expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'cancel'), 'no_download')

  // The download reports how far it got while it runs; clicking again cancels it and keeps the offer.
  await pill(page).click()
  await expect.poll(async () => {
    const text = await label(pill(page)) ?? ''
    return text.startsWith('Downloading ') && text !== 'Downloading 0%'
  }, { timeout: 15_000, message: 'The button should show how far the download got.' }).toBe(true)
  expect(await value(pill(page))).toBe('downloading')
  await expect(pill(page), 'A running download can be canceled.').toBeEnabled()
  const downloading = updateStatus(playhouse, update.environment)
  expect(downloading.phase).toBe('downloading')
  expect(downloading.progress > 0 && downloading.progress < 1, JSON.stringify(downloading)).toBe(true)
  expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'download'), 'update_busy')
  await attachScreenshot(page, DOWNLOAD, 'downloading-the-update-with-its-progress')
  await attachElementScreenshot(pill(page), DOWNLOAD, 'downloading-button-close-up')
  expect(await pill(page).getAttribute('title')).toContain('Click to cancel.')
  expect(await value(pill(page)), 'The download should still be running when it is canceled.').toBe('downloading')
  await pill(page).click()
  await expect(pill(page), 'Canceling should offer the release again.').toHaveAttribute('aria-label', 'Update to 0.2.0', { timeout: 15_000 })
  expect(await value(pill(page))).toBe('available')
  const canceled = updateStatus(playhouse, update.environment)
  expect(canceled.phase).toBe('available')
  expect(canceled.error, "A canceled download isn't a failure.").toBeUndefined()
  expect(existsSync(staged), 'A canceled download stages nothing.').toBe(false)
  expect(existsSync(join(playhouse.dataDirectory, 'Updates/download'))).toBe(false)
  await attachScreenshot(page, DOWNLOAD, 'update-offered-again-after-canceling')

  // A feed that isn't there is reported as unreachable, and the release stays offered to retry.
  const signed = readFileSync(update.manifest)
  rmSync(update.manifest)
  const settings = await openUpdateSettings(app, page)
  expect((await checkForUpdatesItem(app))?.enabled).toBe(true)
  await clickCheckForUpdates(app)
  await expect.poll(() => updateStatus(playhouse, update.environment).phase, { timeout: 15_000, message: 'A check with the feed gone should fail.' }).toBe('failed')
  const error = updateStatus(playhouse, update.environment).error as string
  await expect(summary(settings), `Settings should show why the check failed: ${error}`).toHaveText(error, { timeout: 10_000 })
  expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'check'), 'update_unreachable')
  await attachSettings(app, settings.page(), DOWNLOAD, 'settings-after-the-served-feed-went-away')
  await closeSettings(app, settings.page())
  await expect(pill(page), 'The button should say the update failed.').toHaveAttribute('aria-label', 'Update failed', { timeout: 10_000 })
  expect(await value(pill(page))).toBe('failed')
  expect(await pill(page).getAttribute('title')).toContain('Click to try again.')
  await attachScreenshot(page, DOWNLOAD, 'update-failed-click-to-try-again')

  // Retrying once the feed is back downloads the release; a half-written message then holds the restart.
  writeFileSync(update.manifest, signed)
  // This download runs to its end, so it needn't last as long as the one inspected and canceled above.
  writeFileSync(join(update.feed, '.seconds'), '8')
  const drafted = playhouse.cli('task', 'create', '--title', 'Update download waits for a draft', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'))
  expect(playhouse.cli('task', 'draft', drafted.id, '--text', 'Half-written message').hasUnsentDraft).toBe(true)
  await pill(page).click()
  await expect.poll(async () => (await label(pill(page)) ?? '').startsWith('Downloading '), { timeout: 15_000, message: 'Clicking Update failed retries the download.' }).toBe(true)
  await expect.poll(() => value(pill(page)), { timeout: 90_000, message: 'The finished download should wait for the half-written message.' }).toBe('waiting')
  await expect(pill(page)).toHaveAttribute('aria-label', 'Restart to update')
  expect(await pill(page).getAttribute('title')).toContain('message is being written')
  await attachScreenshot(page, DOWNLOAD, 'downloaded-update-waiting-for-a-half-written-message')
  const waiting = updateStatus(playhouse, update.environment)
  expect(waiting.phase).toBe('waiting')
  expect(waiting.unsentDrafts).toBe(1)
  expect(waiting.error).toBeUndefined()
  expect(waiting.lastInstall).toBeUndefined()
  expect(bundleVersion(staged)).toBe('0.2.0')
  expect(bundleVersion(update.installedApp)).toBe('0.1.0')
  expectCLIError(playhouse.cliFailureWith(update.environment, 'update', 'cancel'), 'no_download')
})

const INSTALL = 'test_update_install_replaces_app_cli_and_daemon'
// case-contract: test_update_install_replaces_app_cli_and_daemon | Downloading a checked release reports progress and stages it beside the installed app, ready to restart. Installing swaps the whole bundle in place, so the app, CLI and embedded worker are updated together. The separate test app remains open until restarted, and a new process reads the saved task and edits its draft. The staged and previous copies are cleaned up; the app is told it was updated, with the release notes, until the notice is opened, which saves it as seen, or a day has passed; the offer is gone, and checking the same feed again reports it up to date.
test('test_update_install_replaces_app_cli_and_daemon', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  const saved = playhouse.cli('task', 'create', '--title', 'Before upgrade', '--prompt', 'Keep this draft')
  // This window watches an external target. Self-replacement has its own case.
  const update = await updates.make({ bundleIdentifier: playhouse.electronID })
  expect(playhouse.cliWith(update.environment, 'update', 'check').phase).toBe('available')
  const download = await playhouse.startCLI(update.environment, 'update', 'download').finish(300_000)
  expect(download.response.result?.phase).toBe('ready')
  const progress = streamedEvents(download.stdout).filter(event => event.type === 'update_progress').map(event => event.payload?.progress)
  expect(progress.at(-1), `The download should report progress up to 1: ${download.stdout}`).toBe(1)
  expect(bundleVersion(stagedCopy(update.installedApp))).toBe('0.2.0')
  expect(bundleVersion(update.installedApp)).toBe('0.1.0')
  let { app, page } = await launch(playhouse, update.environment)
  await expect(pill(page)).toBeVisible({ timeout: 30_000 })
  await expect(pill(page), 'A downloaded release is ready to restart into.').toHaveAttribute('aria-label', 'Restart to update')
  expect(await value(pill(page))).toBe('ready')
  expect(await pill(page).getAttribute('title')).toContain('restart into it')
  expect(await shownText(pill(page)), 'The title-bar button grows to show its longer text in full.').toBe('Restart to update')
  expect(await textFits(pill(page)), 'Restart to update is drawn whole, not cut off.').toBe(true)
  await attachScreenshot(page, INSTALL, 'restart-to-update-with-the-release-downloaded')
  await attachElementScreenshot(pill(page), INSTALL, 'restart-to-update-button-close-up')
  const daemonBefore = playhouse.cli('status').processID as number
  await pill(page).click()
  // The window watches the installer, which updates the copy this test installed.
  await expect(notice(page), 'The window should say the update installed.').toBeVisible({ timeout: 90_000 })
  await expect(notice(page)).toHaveAttribute('aria-label', 'Updated to 0.2.0')
  expect(await value(notice(page))).toBe('installed')
  await expect(pill(page), 'The offer is gone once the update installed.').toHaveCount(0)
  expect(await shownText(notice(page)), 'The notice shows its text in full in the title bar.').toContain('Updated to 0.2.0')
  expect(await textFits(notice(page)), 'Updated to 0.2.0 is drawn whole, not cut off.').toBe(true)
  await attachScreenshot(page, INSTALL, 'updated-to-0.2.0-notice-after-the-install')
  await attachElementScreenshot(notice(page), INSTALL, 'updated-to-0.2.0-notice-close-up')

  expect(bundleVersion(update.installedApp)).toBe('0.2.0')
  expect(installedCLIVersion(update.installedApp)).toBe('0.2.0')
  expect(existsSync(join(update.installedApp, 'Contents/MacOS/playhouse-daemon'))).toBe(false)
  accessSync(join(update.installedApp, 'Contents/Resources/runtime/core/worker.cjs'), constants.R_OK)
  expect(existsSync(stagedCopy(update.installedApp))).toBe(false)
  expect(existsSync(previousCopy(update.installedApp))).toBe(false)
  expect(processRunning(daemonBefore)).toBe(true)
  await quit(playhouse, app)
  ;({ app, page } = await launch(playhouse, update.environment))
  await expect(notice(page)).toBeVisible()
  const daemonAfter = playhouse.cli('status').processID as number
  expect(daemonAfter, 'Relaunch starts a new app worker.').not.toBe(daemonBefore)
  await expect.poll(() => processRunning(daemonBefore), { timeout: 25_000, message: 'The previous app exits.' }).toBe(false)

  const status = updateStatus(playhouse, update.environment)
  expect(status.currentVersion).toBe('0.2.0')
  expect(status.phase).toBe('upToDate')
  expect(status.lastInstall?.acknowledged, 'The notice shows until it is opened.').toBe(false)
  const launched = playhouse.cliWith(update.environment, 'update', 'launched')
  expect(launched.lastInstall?.notes, "Until it is opened, the notice comes back with the release's notes.").toBe(notes)
  expect(await notice(page).getAttribute('title')).toContain("Click to see what's new.")
  await notice(page).click()
  const notesTitle = page.getByTestId('update-notes-title')
  await expect(notesTitle, "Clicking the notice shows what's new.").toBeVisible({ timeout: 10_000 })
  await expect(notesTitle).toHaveText("What's new in Playhouse 0.2.0")
  await expect(page.getByTestId('update-notes-body')).toHaveText(notes)
  await expect(page.getByRole('dialog', { name: "What's new in Playhouse 0.2.0" }), 'The What\'s new popover is named by its title.').toBeVisible()
  expect(await accessibilityViolations(page, '[data-testid="window-title-bar"]'), 'The title bar with its notice has no accessibility violations.').toEqual([])
  expect(await accessibilityViolations(page, '[data-testid="update-notes-popover"]'), "The What's new popover has no accessibility violations.").toEqual([])
  await attachScreenshot(page, INSTALL, 'whats-new-in-playhouse-0.2.0')
  await page.keyboard.press('Escape')
  await expect(notesTitle, 'Closing the notes dismisses the notice.').toBeHidden({ timeout: 5_000 })
  await expect(notice(page)).toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => updateStatus(playhouse, update.environment).lastInstall?.acknowledged, { timeout: 10_000, message: 'The opened notice is saved as seen.' }).toBe(true)
  expect(playhouse.cliWith(update.environment, 'update', 'launched').lastInstall, "An opened notice isn't shown again.").toBeUndefined()
  await page.waitForTimeout(2_000)
  await expect(pill(page), 'Nothing is offered once the update is installed and its notice dismissed.').toHaveCount(0)
  await attachScreenshot(page, INSTALL, 'board-after-dismissing-the-update-notice')
  const settings = await openUpdateSettings(app, page)
  await settings.getByTestId('update-check-now-button').click()
  await expect(summary(settings), 'Checking the same feed again should report it up to date.').toHaveText(/^Up to date\./, { timeout: 15_000 })
  await expect(settings.getByTestId('update-current-version')).toHaveText('Playhouse 0.2.0')
  await attachSettings(app, settings.page(), INSTALL, 'settings-reports-playhouse-0.2.0-up-to-date')
  await quit(playhouse, app)

  // An unopened notice from more than a day ago isn't shown when the window opens.
  const recordFile = join(playhouse.dataDirectory, 'Updates/last-install.json')
  const record = JSON.parse(readFileSync(recordFile, 'utf8'))
  record.acknowledged = false
  record.finishedAt = '2026-01-01T00:00:00Z'
  writeFileSync(recordFile, JSON.stringify(record));
  ({ app, page } = await launch(playhouse, update.environment))
  await expect(page.getByText('Before upgrade', { exact: true }).first()).toBeVisible()
  expect(playhouse.cli('task', 'get', saved.id).savedPrompt).toBe('Keep this draft')
  await expect.poll(() => updateStatus(playhouse, update.environment).lastInstall !== undefined, { timeout: 5_000, message: 'The old install is still on record.' }).toBe(true)
  await page.waitForTimeout(5_000)
  await expect(notice(page), "A notice older than a day isn't shown.").toHaveCount(0)
  await attachScreenshot(page, INSTALL, 'board-without-a-notice-a-day-after-the-install')
  await openTask(page, 'Before upgrade', { promptCleared: false })
  const composer = page.getByTestId('message-composer')
  await expect(composer).toHaveText('Keep this draft')
  await composer.fill('Edited after upgrade')
  await expect.poll(() => playhouse.cli('task', 'get', saved.id).savedPrompt).toBe('Edited after upgrade')
})

const OLDER = 'test_update_notice_keeps_notes_from_older_installer'
// case-contract: test_update_notice_keeps_notes_from_older_installer | An update started by a version that didn't keep the release it was installing still shows its notes: when the new version reports its launch before the installer has recorded a result, it keeps the offered release, so after its launch check finds nothing newer and clears the offer and the installer then records the install, the Updated notice carries the release's notes and What's new shows them.
test('test_update_notice_keeps_notes_from_older_installer', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  const update = await updates.make()
  expect(playhouse.cliWith(update.environment, 'update', 'check').phase).toBe('available')
  expect(playhouse.cliWith(update.environment, 'update', 'download').phase).toBe('ready')
  expect(playhouse.cliWith(update.environment, 'update', 'install').started).toBe(true)
  const updatesFolder = join(playhouse.dataDirectory, 'Updates')
  const recordFile = join(updatesFolder, 'last-install.json')
  let heldRecord = ''
  await expect.poll(() => {
    heldRecord = existsSync(recordFile) ? readFileSync(recordFile, 'utf8') : ''
    try { return JSON.parse(heldRecord).status } catch { return undefined }
  }, { timeout: 90_000, message: 'The installer should record the install.' }).toBe('installed')
  // Recreate a relaunch after an install that an older version started: the installer hasn't
  // recorded a result yet, and the state doesn't name the release being installed.
  rmSync(recordFile)
  const stateFile = join(updatesFolder, 'state.json')
  const state = JSON.parse(readFileSync(stateFile, 'utf8'))
  expect(state.installing?.version, 'The installing version keeps the release it installs.').toBe('0.2.0')
  state.available = state.installing
  delete state.installing
  const legacy = JSON.parse(heldRecord)
  delete legacy.notes
  heldRecord = JSON.stringify(legacy)
  writeFileSync(stateFile, JSON.stringify(state))

  // The window reports its launch, then its launch check clears the offer.
  const { app, page } = await launch(playhouse, update.environment)
  await expect.poll(() => {
    const status = runningUpdateStatus(playhouse, update.environment)
    return status?.lastCheckedAt !== undefined && status?.available === undefined
  }, { timeout: 30_000, message: 'The launch check finds nothing newer than 0.2.0 and clears the offer.' }).toBe(true)
  await expect(notice(page), 'Nothing is recorded before the installer finishes.').toHaveCount(0)
  writeFileSync(recordFile, heldRecord)
  await expect(notice(page), 'The window should say the update installed once it is recorded.').toBeVisible({ timeout: 30_000 })
  await expect(notice(page)).toHaveAttribute('aria-label', 'Updated to 0.2.0')
  await notice(page).click()
  const notesBody = page.getByTestId('update-notes-body')
  await expect(notesBody, "Clicking the notice shows what's new.").toBeVisible({ timeout: 10_000 })
  await expect(notesBody, "The notice keeps the release's notes.").toHaveText(notes)
  await attachScreenshot(page, OLDER, 'whats-new-after-an-install-an-older-version-started')
  await attachElementScreenshot(notesBody, OLDER, 'whats-new-notes-close-up')
  await quit(playhouse, app)
})

const ROLLBACK = 'test_update_install_rolls_back_broken_release'
// case-contract: test_update_install_rolls_back_broken_release | A release whose app worker doesn't run passes download verification but fails the installer's health check after the swap, so the installer puts the previous version back: the installed app, command-line tool and embedded worker are the old version again, nothing is left staged, and the app is told that the update didn't install and why until that is dismissed, while the release stays offered. A release whose command-line tool doesn't run can't start its own installer, so the install is reported as failed until dismissed and the installed app is untouched.
test('test_update_install_rolls_back_broken_release', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  const update = await updates.make({ tamper: 'broken' })
  let { app, page } = await launch(playhouse, update.environment)
  await expect(pill(page)).toBeVisible({ timeout: 30_000 })
  await pill(page).click()
  await expect(notice(page), "The window should say the update didn't install.").toBeVisible({ timeout: 90_000 })
  await expect(notice(page)).toHaveAttribute('aria-label', "Update didn't install")
  expect(await value(notice(page))).toBe('rolledBack')
  const help = await notice(page).getAttribute('title')
  expect(help).toContain('so 0.1.0 was put back.')
  expect(help).toContain('app worker')
  await attachScreenshot(page, ROLLBACK, 'update-didnt-install-notice-after-the-rollback')
  await attachElementScreenshot(notice(page), ROLLBACK, 'update-didnt-install-rolled-back-close-up')

  expect(bundleVersion(update.installedApp)).toBe('0.1.0')
  expect(installedCLIVersion(update.installedApp)).toBe('0.1.0')
  expect(existsSync(stagedCopy(update.installedApp))).toBe(false)
  expect(existsSync(previousCopy(update.installedApp))).toBe(false)
  const updater = readFileSync(join(playhouse.dataDirectory, 'Updates/Updater.log'), 'utf8')
  expect(updater).toContain('rolling back')
  const status = updateStatus(playhouse, update.environment)
  expect(status.currentVersion).toBe('0.1.0')
  expect(status.lastInstall?.status).toBe('rolledBack')
  expect(playhouse.cliWith(update.environment, 'update', 'launched').lastInstall?.status, 'The rollback is shown until it is dismissed.').toBe('rolledBack')
  expect(await notice(page).getAttribute('title')).toContain('Click to dismiss.')
  await notice(page).click()
  await expect(notice(page), 'Clicking the notice dismisses it.').toHaveCount(0, { timeout: 5_000 })
  expect(playhouse.cliWith(update.environment, 'update', 'launched').lastInstall, "A dismissed rollback isn't shown again.").toBeUndefined()
  await expect(pill(page), 'Dismissing the notice shows the release still on offer.').toBeVisible({ timeout: 10_000 })
  await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')
  expect(await value(pill(page))).toBe('available')
  await attachScreenshot(page, ROLLBACK, 'release-still-offered-after-the-rollback-notice-is-dismissed')
  await quit(playhouse, app)

  // A release whose command-line tool can't run can't start its own installer.
  rmSync(join(playhouse.dataDirectory, 'Updates'), { recursive: true, force: true })
  const unrunnable = await updates.make({ root: 'update-fixture-installer', tamper: 'installer' });
  ({ app, page } = await launch(playhouse, unrunnable.environment))
  await expect(pill(page)).toBeVisible({ timeout: 30_000 })
  await pill(page).click()
  await expect(notice(page), "The window should say the update didn't install.").toBeVisible({ timeout: 90_000 })
  await expect(notice(page)).toHaveAttribute('aria-label', "Update didn't install")
  expect(await value(notice(page))).toBe('failed')
  expect(await notice(page).getAttribute('title')).toContain('0.1.0 is unchanged.')
  await attachScreenshot(page, ROLLBACK, 'update-didnt-install-when-the-installer-cant-run')
  await attachElementScreenshot(notice(page), ROLLBACK, 'update-didnt-install-failed-close-up')
  expect(bundleVersion(unrunnable.installedApp)).toBe('0.1.0')
  expect(installedCLIVersion(unrunnable.installedApp)).toBe('0.1.0')
  expect(existsSync(previousCopy(unrunnable.installedApp))).toBe(false)
  expect(playhouse.cliWith(unrunnable.environment, 'update', 'launched').lastInstall?.status, 'The failure is shown until it is dismissed.').toBe('failed')
  await notice(page).click()
  await expect(notice(page), 'Clicking the notice dismisses it.').toHaveCount(0, { timeout: 5_000 })
  expect(playhouse.cliWith(unrunnable.environment, 'update', 'launched').lastInstall, "A dismissed failure isn't shown again.").toBeUndefined()
})

const WAITS = 'test_update_waits_for_running_agents_before_installing'
// case-contract: test_update_waits_for_running_agents_before_installing | While an agent is running a turn and a message typed in another task is unsent, installing a downloaded release once agents are idle doesn't start the installer: it reports one running agent and one message being written, the update is saved as waiting with Restart to update and a tooltip giving both reasons, and the installed app stays the old version. A task's unsent description that was never typed in the composer doesn't hold it. When the turn finishes the half-written message still holds the install across an app restart. Once it is cleared, Playhouse installs the release by itself without another request, the turn's answer is kept once, and the installed app and its command-line tool are the new version.
test('test_update_waits_for_running_agents_before_installing', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  for (const marker of ['ready', 'release', 'raise', 'raised']) rmSync(`${executable}.reattach-${marker}`, { force: true })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const update = await updates.make()
  const taskID = playhouse.cli('task', 'create', '--title', 'Update waits for agents', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id as string
  let { app, page } = await launch(playhouse, update.environment)
  await expect(pill(page)).toBeVisible({ timeout: 30_000 })
  await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')

  const sender = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Keep working while an update waits.')
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: 'The turn should be running.' }).toBe(true)
  await expect.poll(() => (playhouse.cli('conversation', 'runtime').activeThreadIDs ?? []).length > 0, { timeout: 15_000, message: 'The turn is active.' }).toBe(true)
  // A message typed in another task but not sent holds the install too. That task's unsent
  // description was never typed in the composer, so it doesn't.
  const draftedID = playhouse.cli('task', 'create', '--title', 'Update waits for drafts', '--prompt', 'Unsent description.',
    '--root', playhouse.repository('primary')).id as string
  await openTask(page, 'Update waits for drafts')
  let composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('Half-written message')
  await expect.poll(() => playhouse.cli('task', 'get', draftedID).savedPrompt, { timeout: 10_000, message: "The typed message is saved as the task's unsent draft." })
    .toBe('Half-written message')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await pill(page).click()
  await expect.poll(() => value(pill(page)), { timeout: 60_000, message: 'The downloaded update should wait for the running agent.' }).toBe('waiting')
  await expect(pill(page)).toHaveAttribute('aria-label', 'Restart to update')
  expect(await pill(page).getAttribute('title')).toContain('1 agent is still working and a message is being written')
  await attachScreenshot(page, WAITS, 'restart-to-update-waiting-for-a-running-agent-and-a-draft')
  await attachElementScreenshot(pill(page), WAITS, 'restart-to-update-waiting-close-up')
  // Longer than the daemon's idle check: it keeps waiting while the agent works.
  await page.waitForTimeout(3_000)
  const waiting = updateStatus(playhouse, update.environment)
  expect(waiting.phase).toBe('waiting')
  expect(waiting.activeTurns).toBe(1)
  expect(waiting.unsentDrafts).toBe(1)
  expect(waiting.lastInstall).toBeUndefined()
  expect(bundleVersion(update.installedApp)).toBe('0.1.0')
  expect(bundleVersion(stagedCopy(update.installedApp))).toBe('0.2.0')
  expect(await value(pill(page))).toBe('waiting')

  touch(executable + '.reattach-release')
  const sent = await sender.finish(60_000)
  expect(sent.response.ok).toBe(true)
  // The turn is over, but the half-written message still holds the install.
  await expect.poll(() => updateStatus(playhouse, update.environment).activeTurns, { timeout: 20_000, message: 'The finished turn no longer holds the install.' }).toBe(0)
  await page.waitForTimeout(3_000)
  const drafting = updateStatus(playhouse, update.environment)
  expect(drafting.phase, JSON.stringify(drafting)).toBe('waiting')
  expect(drafting.unsentDrafts).toBe(1)
  expect(bundleVersion(update.installedApp)).toBe('0.1.0')
  expect(await value(pill(page))).toBe('waiting')
  await expect.poll(() => pill(page).getAttribute('title'), { timeout: 10_000 })
    .toContain('A message is being written, so Playhouse restarts by itself when no message has been edited for 10 minutes.')
  await attachScreenshot(page, WAITS, 'restart-to-update-waiting-for-a-half-written-message')
  await app.close()
  ;({ app, page } = await launch(playhouse, update.environment))
  await expect.poll(() => value(pill(page)), {timeout:30000}).toBe('waiting')
  expect(updateStatus(playhouse, update.environment).unsentDrafts).toBe(1)
  await openTask(page, 'Update waits for drafts')
  composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await expect.poll(() => playhouse.cli('task', 'get', draftedID).hasUnsentDraft, { timeout: 10_000, message: 'Clearing the message leaves no unsent draft.' }).toBe(false)
  await page.getByTestId('back-to-board-button').click()
  // Nothing is clicked again: the daemon installs once nothing holds it.
  await expect(notice(page), 'The window should say the update installed once the agent finished.').toBeVisible({ timeout: 90_000 })
  await expect(notice(page)).toHaveAttribute('aria-label', 'Updated to 0.2.0')
  expect(await value(notice(page))).toBe('installed')
  await attachScreenshot(page, WAITS, 'updated-to-0.2.0-after-the-running-agent-finished')
  await attachElementScreenshot(notice(page), WAITS, 'updated-to-0.2.0-after-the-agent-close-up')
  expect(bundleVersion(update.installedApp)).toBe('0.2.0')
  expect(installedCLIVersion(update.installedApp)).toBe('0.2.0')
  const diagnostics = readFileSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'), 'utf8')
  expect(diagnostics, 'The daemon started the install by itself.').toContain('update.install_when_idle')
  expect(historyTexts(playhouse, taskID).filter(text => text === 'After restart.').length).toBe(1)
  const after = updateStatus(playhouse, update.environment)
  expect(after.phase).not.toBe('waiting')
  expect(after.activeTurns).toBeUndefined()
})
