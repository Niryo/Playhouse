import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, dragToDone } from './support/board'
import { git } from './support/git'
import { holdLock, taskOperationLock } from './support/locks'
import { openMonitors } from './support/monitorsPage'
import { decodePNG, inkWidth } from './support/pixels'
import { activateOtherAppThenReturn } from './support/screen'
import { expect, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'
import { settleFixturePrompt } from './support/transcript'

/**
 * Pull requests on the board, the task header and the Done archive (PlayhouseUITests+Cases03,
 * 04, 05, 30 and 37): linking a worktree's pull request or one by URL alone, detecting pull
 * requests opened outside Playhouse, creating them from the card, the Review probe's colours,
 * cooldown and failure alert, and the archived task's links. Every GitHub call goes to the gh
 * fixture (scripts/fixtures/gh-fixture.sh). Pull requests are owned by Playhouse, not a provider:
 * the one provider turn each case runs (the Codex fixture, sent from the task's composer) only gives
 * the task its started worktree, so one representative provider covers it.
 */

type Row = Record<string, any>
const fixtureURL = (number: number) => `https://github.com/playhouse-test/fixture/pull/${number}`

const record = (playhouse: Playhouse, id: string): Row => playhouse.cli('task', 'get', id)
const worktrees = (playhouse: Playhouse, id: string): Row[] => record(playhouse, id).repositoryWorktrees
const pastNumbers = (playhouse: Playhouse, id: string): number[] =>
  ((record(playhouse, id).pastRepositoryWorktrees ?? []) as Row[]).map(row => row.pullRequestNumber).filter((n): n is number => typeof n === 'number')
const linkedNumbers = (playhouse: Playhouse, id: string): number[] =>
  ((record(playhouse, id).linkedPullRequests ?? []) as Row[]).map(row => row.number)
const prStatus = (playhouse: Playhouse, id: string): Row[] => playhouse.cli('task', 'pr', 'status', id)

/** The gh fixture's state file, written as the native cases write it. */
const writeState = (playhouse: Playhouse, text: string) => writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_STATE_PATH!, text)
const readLog = (path: string | undefined) => path && existsSync(path) ? readFileSync(path, 'utf8') : ''
const logLines = (path: string | undefined) => readLog(path).split('\n').filter(Boolean)
const resolved = (path: string) => { try { return realpathSync(path) } catch { return path } }

/** Opens a task through its card's title: the card's centre can be one of its pull request links. */
async function openTask(page: Page, id: string, title: string) {
  await backToBoard(page)
  // The card's chrome takes the press above its pass-through title; press it where the title is.
  await page.getByTestId(`task-card-${id}`).click({ position: { x: 24, y: 20 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

async function backToBoard(page: Page) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
}

async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  // A window opened after another app's closed one may start behind; the board's hover checks need it in front.
  await page.bringToFront()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}


/**
 * Waits for the board's in-flight pull request probes to finish: the gh fixture's detect log
 * stops growing. A probe the card started before a CLI step (moving the task, linking) would
 * otherwise land in the middle of it.
 */
async function settleProbes(detectLog: string | undefined) {
  let last = readLog(detectLog), stableSince = Date.now()
  const deadline = Date.now() + 15_000
  while (Date.now() - stableSince < 1_500 && Date.now() < deadline) {
    await new Promise(resolve => setTimeout(resolve, 250))
    const now = readLog(detectLog)
    if (now !== last) { last = now; stableSince = Date.now() }
  }
}

/** element.isHittable: the control itself takes a click at its centre, not what lies under it. */
async function expectHittable(control: Locator, message: string) {
  // Polled: a sliding drawer (the Done archive) carries the control in from off screen.
  const over = async () => {
    const box = (await control.boundingBox())!
    return control.evaluate((element, [x, y]) => {
      const top = document.elementFromPoint(x, y)
      if (top !== null && element.contains(top)) return ''
      return top ? `${top.tagName.toLowerCase()} ${top.getAttribute('data-testid') ?? top.getAttribute('aria-label') ?? top.className}` : 'nothing'
    }, [box.x + box.width / 2, box.y + box.height / 2])
  }
  await expect.poll(over, { timeout: 5_000 }).toBe('').catch(() => undefined)
  const top = await over()
  expect(top, `${message} The centre is over ${top}.`).toBe('')
}

async function expectHitTarget(control: Locator, what: string, minimum = 30) {
  const box = (await control.boundingBox())!
  expect(box.width, `${what} should have a comfortable horizontal hit target.`).toBeGreaterThanOrEqual(minimum)
  expect(box.height, `${what} should have a comfortable vertical hit target.`).toBeGreaterThanOrEqual(minimum)
}

/**
 * assertHoverEmphasis: with the pointer parked elsewhere, hovering just inside the control's
 * leading edge (its outer padding) visibly changes it.
 */
async function expectHoverEmphasis(page: Page, control: Locator) {
  await control.scrollIntoViewIfNeeded()
  const [width, height] = await page.evaluate(() => [innerWidth, innerHeight])
  await page.mouse.move(width / 2, height * 0.97)
  await page.waitForTimeout(300)
  const resting = await hoverFill(control)
  const before = decodePNG(await control.screenshot({ scale: 'css', animations: 'disabled' }))
  const box = (await control.boundingBox())!
  // In the VM a capture can drop the page's hover before it draws, so the hover fill is also read
  // as the pointer arrives, before any capture; the pointer moves in again (by a point, then back)
  // before the control is judged unchanged.
  let changed = 0
  for (let attempt = 0; attempt < 6 && changed <= 5; attempt++) {
    if (attempt > 0) {
      // Out and back in, by the locator's own hover: a window just reopened can miss the first moves.
      await page.mouse.move(width / 2, height * 0.97)
      await page.waitForTimeout(250 * attempt)
      await control.hover({ position: { x: box.width * 0.05, y: box.height / 2 } })
    } else {
      await page.mouse.move(box.x + box.width * 0.05, box.y + box.height / 2)
    }
    await page.waitForTimeout(250)
    const hovered = await hoverFill(control)
    if (hovered.hovered && hovered.fill !== resting.fill) { changed = Infinity; break }
    const after = decodePNG(await control.screenshot({ scale: 'css', animations: 'disabled' }))
    changed = 0
    for (let index = 0; index < Math.min(before.rgba.length, after.rgba.length); index += 4) {
      const difference = Math.max(...[0, 1, 2].map(channel => Math.abs(before.rgba[index + channel] - after.rgba[index + channel])))
      if (difference / 255 > 0.08) changed++
    }
  }
  // Names what the pointer is over, so a failure tells a missing hover style from a covered control.
  const over = changed > 5 ? '' : await page.evaluate(([x, y]) => {
    const element = document.elementFromPoint(x, y)
    return element ? `${element.tagName.toLowerCase()} ${element.getAttribute('data-testid') ?? element.getAttribute('aria-label') ?? element.className}` : 'nothing'
  }, [box.x + box.width * 0.05, box.y + box.height / 2]) + ' (' + await control.evaluate(element => {
    const emphasis = element.querySelector('.emphasis')
    return `hovered ${element.matches(':hover')}, disabled ${(element as HTMLButtonElement).disabled === true}, ` +
      `emphasis ${emphasis ? getComputedStyle(emphasis).backgroundColor : 'none'}, connected ${element.isConnected}, ` +
      `focus ${document.hasFocus()}, ${document.visibilityState}, hovering ${[...document.querySelectorAll(':hover')].map(node => node.getAttribute('data-testid') ?? node.tagName.toLowerCase()).join(' > ')}`
  }) + ')'
  expect(changed, `Hovering the control should visibly change its appearance.${over && ` The pointer is over ${over}.`}`).toBeGreaterThan(5)
}

/** Whether the pointer is on the control, and the fill its hover capsule (or the control) draws. */
const hoverFill = (control: Locator) => control.evaluate(element => {
  const surface = element.querySelector('.emphasis') ?? element
  const style = getComputedStyle(surface)
  return { hovered: element.matches(':hover'), fill: `${style.backgroundColor} ${style.transform}` }
})

/** assertNativeHelpText and the pointing hand: the control's hover help and its cursor. */
async function expectHelpAndHand(control: Locator, help: string) {
  await expect(control).toHaveAttribute('title', help)
  expect(await control.evaluate(element => getComputedStyle(element).cursor)).toBe('pointer')
}

/**
 * assertPointingHandCursor's first steps: the pointer resting on the control keeps the hand for as
 * long as its help would take to show, read from whatever the page draws under the pointer.
 */
async function expectHandStays(page: Page, control: Locator, name: string) {
  let box = (await control.boundingBox())!
  const cursor = () => page.evaluate(([x, y]) => {
    const element = document.elementFromPoint(x, y)
    return element ? getComputedStyle(element).cursor : 'none'
  }, [box.x + box.width / 2, box.y + box.height / 2])
  // The board can still move the card a moment after its turn ends, so the pointer goes to where it is now.
  await expect.poll(async () => {
    await control.hover()
    box = (await control.boundingBox())!
    return cursor()
  }, { timeout: 5_000, message: `${name} should show the pointing hand.` }).toBe('pointer')
  await page.waitForTimeout(1_500)
  expect(await cursor(), `${name} should keep the pointing hand while the pointer stays on it.`).toBe('pointer')
}

/**
 * assertPullRequestNumberColor: the number's drawn colour, green open or passing (--ph-color-green),
 * red failing or conflicted (--ph-color-red), purple merged and grey closed, judged by hue dominance.
 */
async function expectNumberColor(link: Locator, state: 'open' | 'green' | 'red' | 'merged' | 'closed') {
  const number = link.locator('[data-atom="Text"]').first()
  const drawn = async () => {
    const text = await number.evaluate(element => getComputedStyle(element).color)
    const numbers = (text.match(/[\d.]+/g) ?? []).map(Number)
    const scale = text.startsWith('color(') ? 1 : 255
    const [red, green, blue] = numbers.slice(0, 3).map(value => value / scale)
    return { text, red, green, blue }
  }
  const matches = ({ red, green, blue }: Awaited<ReturnType<typeof drawn>>) => {
    if (state === 'closed') return Math.max(red, green, blue) - Math.min(red, green, blue) < 0.12
    if (state === 'merged') return red > green && blue > green
    if (state === 'red') return red > green + 0.3 && red > blue + 0.3
    return green > red + 0.1 && green > blue + 0.1
  }
  const name = { open: 'An open', green: 'A passing', red: 'A failing or conflicted', merged: 'A merged', closed: 'A closed' }[state]
  const hue = { open: 'green', green: 'green', red: 'red', merged: 'purple', closed: 'grey' }[state]
  // The colour follows the probed health, so wait out a repaint that trails the value attribute.
  await expect.poll(async () => matches(await drawn()), { timeout: 5_000 }).toBe(true)
    .catch(async error => {
      const { text } = await drawn()
      throw new Error(`${name} pull request's number is ${hue}: ${text}.\n${error}`)
    })
}

/**
 * assertPointingHandCursor's last step: clear of the window's top edge, the title bar shows the
 * arrow, neither the hand nor a resize cursor (the cursor the page draws at that point).
 */
async function expectTitleBarArrow(page: Page) {
  const [width, height] = await page.evaluate(() => [innerWidth, innerHeight])
  const point = { x: width / 2, y: Math.max(4, height * 0.02) }
  await page.mouse.move(point.x, point.y)
  const over = await page.evaluate(({ x, y }) => {
    const element = document.elementFromPoint(x, y)
    return { cursor: element ? getComputedStyle(element).cursor : 'none', bar: element?.closest('[data-testid="window-title-bar"]') !== null }
  }, point)
  expect(over.bar, "The window's top edge is its title bar.").toBe(true)
  expect(['auto', 'default'], `The window's title bar should show the arrow, not the pointing hand: ${over.cursor}.`).toContain(over.cursor)
}

/** frame.insetBy(dx: -1, dy: -1).contains(other) */
async function contains(outer: Locator, inner: Locator): Promise<boolean> {
  const a = await outer.boundingBox(), b = await inner.boundingBox()
  if (!a || !b) return false
  return b.x >= a.x - 1 && b.y >= a.y - 1 && b.x + b.width <= a.x + a.width + 1 && b.y + b.height <= a.y + a.height + 1
}

/**
 * The task-store seeder the native cases use for a second repository's pull request and for
 * clearing a fixture provider session (seedTaskPullRequest's repositoryIndex and
 * clearTaskProviderSession), compiled into the same cache as playhouse.ts compiles it.
 */
function prLinkSeeder(): string {
  const sources = ['scripts/task-store-seeding.swift', 'scripts/seed-task-pr-link.swift'].map(path => join(repositoryRoot, path))
  const digest = createHash('sha256')
  for (const source of sources) digest.update(readFileSync(source))
  digest.update(process.platform + process.arch)
  const cache = join(tmpdir(), 'playhouse-electron-seeders')
  mkdirSync(cache, { recursive: true, mode: 0o700 })
  const executable = join(cache, `seed-task-pr-link-${digest.digest('hex').slice(0, 16)}`)
  if (!existsSync(executable)) {
    const partial = `${executable}.${process.pid}`
    const flags = ['-parse-as-library', '-swift-version', '5', '-O']
    const [command, args] = process.platform === 'darwin'
      ? ['xcrun', ['swiftc', ...flags, ...sources, '-o', partial]]
      : ['swiftc', [...flags, '-I', join(repositoryRoot, 'Vendor/GRDB.swift/Sources/GRDBSQLite'), ...sources, '-o', partial]]
    const result = spawnSync(command, args, { encoding: 'utf8', timeout: 600_000 })
    if (result.status !== 0) throw Error(`Could not compile seed-task-pr-link: ${result.stderr}`)
    renameSync(partial, executable)
  }
  return executable
}

function seedPullRequestAt(playhouse: Playhouse, taskID: string, number: number, url: string, repositoryIndex: number) {
  const result = spawnSync(prLinkSeeder(), [playhouse.dataDirectory, taskID, String(number), url, String(repositoryIndex)], { encoding: 'utf8' })
  expect(result.status, `The task's pull request should be seeded: ${result.stdout}${result.stderr}`).toBe(0)
  expect(result.stdout + result.stderr).toContain(`Seeded linked PR #${number}`)
}

function clearProviderSession(playhouse: Playhouse, taskID: string) {
  const result = spawnSync(prLinkSeeder(), [playhouse.dataDirectory, taskID, '--clear-provider-session'], { encoding: 'utf8' })
  expect(result.status, `The isolated task session should be cleared: ${result.stdout}${result.stderr}`).toBe(0)
  expect(result.stdout).toContain('Cleared provider sessions')
}

/** monitorConfig and monitorID: a monitor woken by a daemon event, whose action notifies. */
function eventMonitor(playhouse: Playhouse, name: string, fields: Record<string, unknown>): string {
  const file = join(playhouse.root, `monitor-${createHash('sha1').update(name).digest('hex').slice(0, 8)}.json`)
  writeFileSync(file, JSON.stringify({
    name, workingDirectory: join(playhouse.root, 'fixtures'), intervalSeconds: 60,
    action: { kind: 'script', text: '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran"' },
    timeoutSeconds: 60, deleteWhenDone: false, stopCondition: { kind: 'script', text: 'exit 1' },
    eventTrigger: { name: 'task.pullRequestMerged', fields }
  }))
  const id = playhouse.cli<{ id: string }>('monitor', 'create', '--config', file).id
  expect(id).toBeTruthy()
  return id
}

/** Gives every started worktree of the task an origin remote, with main pushed (the native multi-pr remotes). */
function addOrigins(playhouse: Playhouse, records: Row[], folder: string) {
  const remoteRoot = join(playhouse.dataDirectory, 'fixtures', folder)
  expect(existsSync(remoteRoot), 'Each case must start with isolated PR remotes.').toBe(false)
  mkdirSync(remoteRoot, { recursive: true })
  for (const repository of [playhouse.repository('primary'), playhouse.repository('secondary')]) {
    expect(git(repository, 'remote').split('\n'), 'The isolated source fixture must not already have an origin remote.').not.toContain('origin')
  }
  records.forEach((row, index) => {
    const remote = join(remoteRoot, `repository-${index}.git`)
    mkdirSync(remote, { recursive: true })
    git(remote, 'init', '--bare')
    git(row.worktreePath, 'remote', 'add', 'origin', remote)
    git(row.worktreePath, 'push', 'origin', 'main')
  })
}

/** The worktrees gh create ran in, in order (the create log's create lines, optionally failed ones too). */
function createTargets(playhouse: Playhouse, withFailures = false): string[] {
  return logLines(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_LOG)
    .filter(line => line.startsWith('create\t') || (withFailures && line.startsWith('failed\t')))
    .map(line => resolved(line.split('\t')[1]))
}

/** Moves a card to Done by dragging it to the Done drawer (moveTaskToDone). */
async function moveCardToDone(page: Page, playhouse: Playhouse, taskID: string) {
  const source = page.getByTestId(`task-card-${taskID}`)
  await expect(source, 'The reviewed task card should remain available by its stable task identifier.').toBeVisible({ timeout: 5_000 })
  await source.scrollIntoViewIfNeeded()
  await dragToDone(page, source)
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 15_000, message: `Dropping task ${taskID} on the Done target should persist its Done status.` })
    .toBe('Done')
}

const LINK = 'test_task_pr_link_registers_pull_request_for_worktree_branch'
// case-contract: test_task_pr_link_registers_pull_request_for_worktree_branch | `task pr link <task-id> --worktree <path> --url <pr-url>` reads the pull request from GitHub and records it on that worktree when its head branch is the worktree's checked-out branch, so `task get` and `task pr status` list it. A pull request for another branch is rejected with an error naming both branches, an invalid URL and a pull request GitHub can't find are rejected, and each failure leaves the task unchanged. With one worktree of the repository `--repo` selects it; a pull request GitHub later closes is recorded as closed on the next read, and the worktree's chip settings in the task header show it as #N · closed, linking to it; the task header links every pull request inside its repository's chip, right of the repository name, as a #N link valued its recorded state, and no separate pull request link stands outside the chips; the earlier pull request comes first. Linking again replaces the link and keeps the earlier pull request listed with the task's past pull requests, and the header then links both in that worktree's chip (the retired record keeps the worktree's path), the new one valued open and the earlier one closed. A worktree switched by hand to a branch that can't be a task branch (the repository's default branch) keeps its recorded branch and pull request on a read, and linking that branch's pull request is rejected. Linking is rejected on a Done task.
test('test_task_pr_link_registers_pull_request_for_worktree_branch', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const { page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Link pull requests UI', '--prompt', 'Fixture task description.', '--repo', primary).id as string
  await openTask(page, taskID, 'Link pull requests UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  const first = worktrees(playhouse, taskID)[0]
  const branch = first.branch as string
  const worktreePath = first.worktreePath as string
  // Only the other branch's PR exists yet, so the card's own probe has nothing to detect.
  writeState(playhouse, 'head.someone-else=622\n')
  const link = ['task', 'pr', 'link', taskID, '--worktree', worktreePath, '--url']

  const invalid = playhouse.cliFailure(...link, 'not a url')
  expect([invalid.status, invalid.code]).toEqual([2, 'invalid_argument'])
  const mismatch = playhouse.cliFailure(...link, fixtureURL(622))
  expect([mismatch.status, mismatch.code]).toEqual([2, 'invalid_argument'])
  expect(mismatch.message).toContain("is for branch 'someone-else'")
  expect(mismatch.message).toContain(`is on branch '${branch}'`)
  const missing = playhouse.cliFailure(...link, fixtureURL(699))
  expect(missing.status).toBe(1)
  expect(worktrees(playhouse, taskID)[0].pullRequestNumber, 'Failed links change nothing.').toBeUndefined()
  await expect(page.getByTestId(`task-pr-link-${taskID}-622`)).toHaveCount(0)

  writeState(playhouse, `head.${branch}=621\nhead.someone-else=622\nhead.${branch}-later=623\n`)
  const linked = playhouse.cli(...link, fixtureURL(621)).repositoryWorktrees[0]
  expect(linked.pullRequestNumber).toBe(621)
  expect(linked.pullRequestURL).toBe(fixtureURL(621))
  const status = prStatus(playhouse, taskID)
  expect(status.map(item => item.number)).toEqual([621])
  expect(status[0].worktreePath).toBe(worktreePath)
  const link621 = page.getByTestId(`task-pr-link-${taskID}-621`)
  await expect(link621).toBeVisible({ timeout: 15_000 })
  await link621.scrollIntoViewIfNeeded()
  await attachScreenshot(page, LINK, 'linked-pull-request-on-the-card')

  // GitHub closes the linked PR: the next read records it as closed.
  writeState(playhouse, `head.${branch}=621\n621.closed=true\nhead.someone-else=622\nhead.${branch}-later=623\n`)
  prStatus(playhouse, taskID)
  const closed = worktrees(playhouse, taskID)[0]
  expect(closed.pullRequestNumber).toBe(621)
  expect(closed.isPullRequestClosed, 'A PR closed on GitHub is recorded as closed.').toBe(true)
  expect(closed.isPullRequestMerged).toBe(false)
  await expect(link621, 'The card reads the PR as closed.').toHaveAttribute('data-accessibility-value', 'closed', { timeout: 15_000 })

  // The task header's chip settings show the worktree's pull request and its state.
  await openTask(page, taskID, 'Link pull requests UI')
  const badge = page.getByTestId('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 10_000 })
  // The repository chip itself links the pull request, right of the repository name.
  const chip = page.getByTestId('conversation-repository-chip-primary')
  const headerLink621 = page.getByTestId('task-header-pr-link-621')
  await expect(headerLink621).toBeVisible({ timeout: 10_000 })
  await expect(headerLink621, "The chip's link reads the recorded state.").toHaveAttribute('data-accessibility-value', 'closed')
  await expect(headerLink621, 'The link names its pull request.').toHaveAttribute('aria-label', 'Pull request #621')
  const badgeBox = (await badge.boundingBox())!
  expect((await headerLink621.boundingBox())!.x, 'The link sits right of the repository name.').toBeGreaterThanOrEqual(badgeBox.x + badgeBox.width - 1)
  expect(await contains(chip, headerLink621), 'The link sits inside the repository chip.').toBe(true)
  expect(await contains(chip, badge), 'The chip holds its name too.').toBe(true)
  await expect(page.getByTestId('task-header-pr-link-621'), 'No separate link stands outside the chip.').toHaveCount(1)
  await expectNumberColor(headerLink621, 'closed')
  await attachScreenshot(page, LINK, 'task-header-links-its-closed-pull-request-inside-the-repository-chip')
  await attachElementScreenshot(chip, LINK, 'the-repository-chip-with-its-closed-pull-request-link')
  await badge.click()
  // A recorded URL makes the row a link to the pull request on GitHub.
  const headerPullRequest = page.getByTestId('conversation-repository-pull-request')
  await expect(headerPullRequest).toBeVisible({ timeout: 5_000 })
  await expect(headerPullRequest, "The worktree's settings name its pull request and state.").toHaveAttribute('aria-label', '#621 · closed')
  await expect(headerPullRequest).toHaveAttribute('data-accessibility-value', 'closed')
  await expect(headerPullRequest).toHaveAttribute('href', fixtureURL(621))
  await attachScreenshot(page, LINK, 'worktree-settings-list-its-closed-pull-request')
  await page.keyboard.press('Escape')
  await expect(headerPullRequest).toHaveCount(0, { timeout: 5_000 })
  await backToBoard(page)

  // With a single worktree of the repository, --repo selects it.
  git(worktreePath, 'checkout', '-q', '-b', `${branch}-later`)
  const relinked = playhouse.cli('task', 'pr', 'link', taskID, '--repo', primary, '--url', fixtureURL(623)).repositoryWorktrees[0]
  expect(relinked.pullRequestNumber).toBe(623)
  expect(relinked.branch, 'Linking records the branch the PR is for.').toBe(`${branch}-later`)
  expect(pastNumbers(playhouse, taskID)).toEqual([621])
  const link623 = page.getByTestId(`task-pr-link-${taskID}-623`)
  await expect(link623).toBeVisible({ timeout: 15_000 })
  await expect(link621, 'The earlier linked PR stays on the card.').toBeVisible()
  await attachScreenshot(page, LINK, 'relinked-pull-request-beside-the-earlier-one')
  // The chip links the relinked PR beside the earlier, closed one.
  await openTask(page, taskID, 'Link pull requests UI')
  const headerLink623 = page.getByTestId('task-header-pr-link-623')
  await expect(headerLink623).toBeVisible({ timeout: 10_000 })
  await expect(headerLink623).toHaveAttribute('data-accessibility-value', 'open')
  const earlierHeaderLink = page.getByTestId('task-header-pr-link-621')
  await expect(earlierHeaderLink, 'The earlier PR stays linked in the header.').toHaveAttribute('data-accessibility-value', 'closed')
  await expect(headerLink623, 'The link names its pull request.').toHaveAttribute('aria-label', 'Pull request #623')
  const earlierBox = (await earlierHeaderLink.boundingBox())!
  expect(earlierBox.x + earlierBox.width, 'The earlier PR comes first.').toBeLessThanOrEqual((await headerLink623.boundingBox())!.x + 1)
  const relinkedBadge = (await page.getByTestId('conversation-repository-badge-primary').boundingBox())!
  expect(earlierBox.x, 'Both links sit right of the repository name.').toBeGreaterThanOrEqual(relinkedBadge.x + relinkedBadge.width - 1)
  const relinkedChip = page.getByTestId('conversation-repository-chip-primary')
  expect(await contains(relinkedChip, headerLink623), "The relinked PR sits in the worktree's chip.").toBe(true)
  expect(await contains(relinkedChip, earlierHeaderLink), 'The earlier PR stays in the same chip.').toBe(true)
  await expectNumberColor(headerLink623, 'open')
  await expectNumberColor(earlierHeaderLink, 'closed')
  await attachScreenshot(page, LINK, 'task-header-links-the-relinked-and-earlier-pull-requests-inside-the-repository-chip')
  await attachElementScreenshot(relinkedChip, LINK, 'the-repository-chip-with-its-open-and-closed-pull-request-links')
  await backToBoard(page)

  // A worktree switched to a branch that can't be a task branch (the default branch) keeps its record.
  const defaultBranch = git(primary, 'branch', '--show-current').trim()
  git(worktreePath, 'checkout', '-q', '--ignore-other-worktrees', defaultBranch)
  writeState(playhouse, `head.${branch}-later=623\nhead.${defaultBranch}=624\n`)
  prStatus(playhouse, taskID)
  const guarded = worktrees(playhouse, taskID)[0]
  expect(guarded.branch, "A read doesn't adopt the default branch.").toBe(`${branch}-later`)
  expect(guarded.pullRequestNumber).toBe(623)
  const refused = playhouse.cliFailure(...link, fixtureURL(624))
  expect([refused.status, refused.code]).toEqual([2, 'invalid_argument'])
  expect(refused.message).toContain(`is on branch '${defaultBranch}', which can't be a task branch`)
  await page.waitForTimeout(3_000)
  await expect(page.getByTestId(`task-pr-link-${taskID}-624`), "The default branch's PR never reaches the card.").toHaveCount(0)
  git(worktreePath, 'checkout', '-q', `${branch}-later`)

  writeState(playhouse, '623=merged\n')
  expect(playhouse.cli('task', 'move', taskID, 'Done').status).toBe('Done')
  const done = playhouse.cliFailure(...link, fixtureURL(621))
  expect([done.status, done.code]).toEqual([1, 'invalid_transition'])
})

const BY_URL = 'test_task_pr_link_by_url_without_worktree'
// case-contract: test_task_pr_link_by_url_without_worktree | Above three header chips the repository menu includes URL-only chips and groups exclusively merged PRs below pending repositories. `task pr link <task-id> --url <pr-url>` with no `--worktree` or `--repo` links any GitHub pull request to the task by its URL alone, reading it from GitHub without a checkout, and `task get` lists it under linkedPullRequests with its repository (owner/name), number and head branch while no worktree holds it; a URL that isn't a GitHub pull request is rejected as invalid_argument and one GitHub can't find fails, each leaving the task unchanged, and linking the same URL again keeps one record. `task pr status` lists it as linkOnly with its checks and health read from GitHub by URL (red for failing checks), and one GitHub reports closed is listed closed; `task pr conflicts` names a conflicting one as owner/name#N. The task card shows it as a #N link valued by that health, and the task header shows it beside the repository chips in a chip like theirs that shows the GitHub repository's name without its owner, `linked`, as text before its #N link, one chip per repository holding each of that repository's URL-linked pull requests. `task repository add-worktree --existing-branch <branch>` checks out the branch origin already has, tracking it, with no new branch, and the link-only pull request of that repository and branch moves onto the new worktree so one record remains, after which the header links it inside that worktree's chip; linking a pull request whose repository and branch match a worktree the task already has attaches it to that worktree at once. `task pr unlink` removes a link-only pull request and refuses one a worktree holds. Moving the task to Done is refused while a link-only pull request is unmerged, naming it, and cancelling leaves it unchanged. Confirmation (--allow-unmerged) closes open links only and a failure prevents Done. A confirmed merge stays a single event when its linked record moves onto a worktree, and a closed unmerged link emits no merge event.
test('test_task_pr_link_by_url_without_worktree', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const detectLog = playhouse.env.PLAYHOUSE_E2E_GH_DETECT_LOG
  // makeGitHubRemote: a bare repository standing in for GitHub, each branch one commit ahead of main.
  const fixtures = join(playhouse.root, 'fixtures')
  const seed = join(fixtures, 'linked-remote-seed')
  mkdirSync(seed, { recursive: true })
  const identity = ['-c', 'user.email=playhouse-electron-test@example.invalid', '-c', 'user.name=Playhouse Electron Test']
  git(seed, 'init', '-q', '--initial-branch=main')
  writeFileSync(join(seed, 'README.md'), 'linked-remote baseline.\n')
  git(seed, 'add', 'README.md')
  git(seed, ...identity, 'commit', '-q', '-m', 'Baseline')
  for (const name of ['feature-731', 'feature-735']) {
    git(seed, 'checkout', '-q', '-b', name, 'main')
    writeFileSync(join(seed, `${name}.txt`), `${name} change.\n`)
    git(seed, 'add', `${name}.txt`)
    git(seed, ...identity, 'commit', '-q', '-m', `Work on ${name}`)
  }
  git(seed, 'checkout', '-q', 'main')
  const bare = join(playhouse.dataDirectory, 'linked-remote.git')
  git(fixtures, 'clone', '-q', '--bare', seed, bare)
  // cloneAsGitHub: origin reads as GitHub while fetches and pushes go to the bare repository.
  const local = join(fixtures, 'linked-local')
  git(fixtures, 'clone', '-q', bare, local)
  git(local, 'remote', 'set-url', 'origin', 'https://github.com/playhouse-test/linked.git')
  git(local, 'config', `url.${bare}.insteadOf`, 'https://github.com/playhouse-test/linked.git')

  // launchApp(defaultParent:): the rootless task's turn runs in the default parent folder.
  playhouse.cli('settings', 'set-parent', dirname(playhouse.repository('primary')))
  const { page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Link by URL UI', '--prompt', 'Fixture task description.').id as string
  await openTask(page, taskID, 'Link by URL UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  const base = 'https://github.com/playhouse-test/linked/pull/'
  const states = 'head.feature-731=731\n731.checks=failure\nhead.gone-branch=732\n732.closed=true\nhead.feature-735=735\nhead.elsewhere=736\n'
  writeState(playhouse, states)
  const mergedEvent = eventMonitor(playhouse, 'Confirmed merge #731', { taskID, number: 731 })
  const closedEvent = eventMonitor(playhouse, 'Confirmed merge #732', { taskID, number: 732 })
  const link = ['task', 'pr', 'link', taskID, '--url']

  const notPullRequest = playhouse.cliFailure(...link, 'https://github.com/playhouse-test/linked/issues/731')
  expect([notPullRequest.status, notPullRequest.code]).toEqual([2, 'invalid_argument'])
  const notFound = playhouse.cliFailure(...link, base + '799')
  expect([notFound.status, notFound.ok]).toEqual([1, false])
  expect(linkedNumbers(playhouse, taskID), 'Failed links change nothing.').toEqual([])

  const linked = playhouse.cli(...link, base + '731')
  expect(linked.repositoryWorktrees, 'A URL-only link needs no worktree.').toHaveLength(0)
  const linkedRecord = linked.linkedPullRequests[0]
  expect(linkedRecord.repository).toBe('playhouse-test/linked')
  expect(linkedRecord.number).toBe(731)
  expect(linkedRecord.headRefName).toBe('feature-731')
  expect(readLog(detectLog), 'The pull request is read from GitHub by its URL.').toContain(`\tpr view ${base}731 --json`)
  playhouse.cli(...link, base + '731')
  expect(linkedNumbers(playhouse, taskID), 'Linking the same URL again keeps one record.').toEqual([731])
  playhouse.cli(...link, base + '732')
  expect(linkedNumbers(playhouse, taskID)).toEqual([731, 732])

  const status = prStatus(playhouse, taskID)
  const open = status.find(item => item.number === 731)!
  expect(open.linkOnly).toBe(true)
  expect(open.worktreePath).toBe('')
  expect(open.repositoryPath).toBe('playhouse-test/linked')
  expect(open.branch).toBe('feature-731')
  expect(open.health).toBe('red')
  expect(open.failingChecks).toEqual(['fixture-ci'])
  expect(status.find(item => item.number === 732)?.closed, 'A closed link-only pull request is listed closed.').toBe(true)
  writeState(playhouse, states + '731=conflicting\n')
  expect(playhouse.cli('task', 'pr', 'conflicts', taskID).repositories).toEqual(['playhouse-test/linked#731'])
  writeState(playhouse, states)

  // The card shows the link-only pull request, valued by the checks GitHub reports.
  const cardLink = page.getByTestId(`task-pr-link-${taskID}-731`)
  await expect(cardLink).toBeVisible({ timeout: 15_000 })
  await expect(cardLink, 'Failing checks colour the link-only pull request red.').toHaveAttribute('data-accessibility-value', 'red', { timeout: 20_000 })
  await expectNumberColor(cardLink, 'red')
  await cardLink.scrollIntoViewIfNeeded()
  await attachScreenshot(page, BY_URL, 'link-only-pull-request-on-the-card')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), BY_URL, 'the-cards-link-only-pull-request-red-for-failing-checks')

  // The header shows them in one chip like a repository's, naming their GitHub repository before
  // their numbers, since no worktree holds them.
  await openTask(page, taskID, 'Link by URL UI')
  const headerLink = page.getByTestId('task-header-pr-link-731')
  await expect(headerLink).toBeVisible({ timeout: 10_000 })
  await expect(headerLink).toHaveAttribute('data-accessibility-value', 'open')
  await expect(headerLink).toHaveAttribute('aria-label', 'Pull request #731')
  await expect(page.getByTestId('conversation-repository-chip-linked-local'), 'No worktree holds it yet.').toHaveCount(0)
  const linkOnlyChip = page.getByTestId('task-header-pr-chip-linked')
  const linkOnlyName = page.getByTestId('task-header-pr-repository-linked')
  await expect(linkOnlyChip).toBeVisible({ timeout: 10_000 })
  await expect(linkOnlyName, 'The chip names the GitHub repository, without its owner.').toHaveText('linked')
  expect(await contains(linkOnlyChip, headerLink), 'The number is linked inside the chip.').toBe(true)
  expect(await contains(linkOnlyChip, linkOnlyName)).toBe(true)
  const nameBox = (await linkOnlyName.boundingBox())!
  expect(nameBox.x + nameBox.width, 'The name comes before the number.').toBeLessThanOrEqual((await headerLink.boundingBox())!.x + 1)
  const secondLink = page.getByTestId('task-header-pr-link-732')
  expect(await contains(linkOnlyChip, secondLink), "Both of the repository's pull requests share its one chip.").toBe(true)
  const headerBox = (await headerLink.boundingBox())!
  expect(headerBox.x + headerBox.width, 'In the order they were linked.').toBeLessThanOrEqual((await secondLink.boundingBox())!.x + 1)
  await expect(page.getByTestId('task-header-pr-repository-linked'), 'One chip for the repository.').toHaveCount(1)
  await attachScreenshot(page, BY_URL, 'task-header-shows-the-link-only-pull-request-in-a-repository-chip')
  await attachElementScreenshot(linkOnlyChip, BY_URL, 'the-headers-link-only-pull-request-chip')

  writeState(playhouse, states + '731=merged\n')
  prStatus(playhouse, taskID)
  await expect.poll(() => playhouse.cli('monitor', 'get', mergedEvent).unreadCount, { timeout: 10_000 }).toBe(1)

  // A worktree added by hand on the pull request's existing branch takes it over.
  const added = playhouse.cli('task', 'repository', 'add-worktree', taskID, '--repo', local, '--existing-branch', 'feature-731')
  const worktree = added.repositoryWorktrees[0]
  expect(worktree.branch).toBe('feature-731')
  expect(worktree.pullRequestNumber).toBe(731)
  expect(worktree.pullRequestURL).toBe(base + '731')
  expect(((added.linkedPullRequests ?? []) as Row[]).map(row => row.number), 'The attached pull request has one record.').toEqual([732])
  expect(git(worktree.worktreePath, 'branch', '--show-current').trim(), 'No new branch is made.').toBe('feature-731')
  expect(git(worktree.worktreePath, 'rev-parse', 'HEAD').trim(), "The worktree is origin's branch.")
    .toBe(spawnSync('git', ['--git-dir', bare, 'rev-parse', 'refs/heads/feature-731'], { encoding: 'utf8' }).stdout.trim())
  expect(git(worktree.worktreePath, 'rev-parse', '--abbrev-ref', '@{upstream}').trim()).toBe('origin/feature-731')
  const chip = page.getByTestId('conversation-repository-chip-linked-local')
  await expect(chip).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => contains(chip, headerLink), { timeout: 10_000, message: "The header now links the pull request inside the worktree's chip." }).toBe(true)
  await expect(page.getByTestId('task-header-pr-link-731'), 'One record, one link.').toHaveCount(1)
  // The closed URL-linked pull request keeps the repository's chip, beside the worktree's and alike.
  const closedChip = page.getByTestId('task-header-pr-chip-linked')
  await expect.poll(() => contains(closedChip, headerLink), { timeout: 10_000, message: 'The attached pull request left the URL-linked chip.' }).toBe(false)
  await expect(closedChip).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('task-header-pr-repository-linked')).toHaveText('linked')
  await expect(page.getByTestId('task-header-pr-link-732')).toHaveAttribute('data-accessibility-value', 'closed')
  expect(await contains(closedChip, page.getByTestId('task-header-pr-link-732'))).toBe(true)
  const closedBox = (await closedChip.boundingBox())!, chipBox = (await chip.boundingBox())!
  expect(Math.abs(closedBox.height - chipBox.height), 'Both kinds of chip have the same height.').toBeLessThanOrEqual(1)
  expect(Math.abs((closedBox.y + closedBox.height / 2) - (chipBox.y + chipBox.height / 2)), 'Both kinds of chip sit on one line.').toBeLessThanOrEqual(1)
  await attachScreenshot(page, BY_URL, 'the-attached-pull-request-moves-into-the-worktrees-chip')
  await attachElementScreenshot(chip, BY_URL, 'the-worktrees-chip-links-the-attached-pull-request')
  await attachElementScreenshot(page.getByTestId('conversation-header'), BY_URL, 'the-headers-worktree-chip-beside-a-url-linked-pull-requests-chip')
  const extras = [playhouse.repository('primary'), playhouse.repository('secondary')]
  for (const repo of extras) playhouse.cli('task', 'repository', 'add', taskID, '--repo', repo)
  await page.getByTestId('conversation-repository-overflow-button').click()
  const menu = page.getByTestId('conversation-repository-overflow-list')
  await expect(menu).toHaveText(/Pending *\(3\).*linked.*Merged *\(1\).*linked-local/s)
  await expect(closedChip).toBeVisible()
  await expect(chip).toBeVisible()
  await attachElementScreenshot(menu, BY_URL, 'grouped-repositories')
  await page.keyboard.press('Escape')
  for (const repo of extras) playhouse.cli('task', 'repository', 'remove', taskID, '--repo', repo)
  await expect(chip).toBeVisible()
  await backToBoard(page)
  await settleProbes(detectLog)

  prStatus(playhouse, taskID)
  // A pull request whose branch a worktree already has attaches to it at once.
  const withWorktree = playhouse.cli('task', 'repository', 'add-worktree', taskID, '--repo', local, '--existing-branch', 'feature-735')
  expect(withWorktree.repositoryWorktrees[1].pullRequestNumber).toBeUndefined()
  const attached = playhouse.cli(...link, base + '735')
  expect(attached.repositoryWorktrees[1].pullRequestNumber).toBe(735)
  expect(linkedNumbers(playhouse, taskID)).toEqual([732])

  const heldByWorktree = playhouse.cliFailure('task', 'pr', 'unlink', taskID, '--url', base + '731')
  expect([heldByWorktree.status, heldByWorktree.code]).toEqual([2, 'invalid_argument'])
  const unknown = playhouse.cliFailure('task', 'pr', 'unlink', taskID, '--url', base + '798')
  expect([unknown.status, unknown.code]).toEqual([3, 'not_found'])
  playhouse.cli('task', 'pr', 'unlink', taskID, '--url', base + '732')
  expect(linkedNumbers(playhouse, taskID), 'Unlinking persists.').toEqual([])

  // An unmerged link-only pull request holds Done back like any other.
  playhouse.cli(...link, base + '736')
  writeState(playhouse, states + '731=merged\n735=merged\n')
  const refused = playhouse.cliFailure('task', 'move', taskID, 'Done')
  expect([refused.status, refused.code]).toEqual([1, 'invalid_transition'])
  expect(refused.message).toContain('#736')
  expect(refused.message).not.toContain('#731')
  const card = page.getByTestId(`task-card-${taskID}`)
  const confirmation = alertNamed(page, 'This task has an unmerged pull request')
  const closes = () => logLines(playhouse.env.PLAYHOUSE_E2E_GH_CALL_LOG).filter(line => line.startsWith('close '))
  await dragToDone(page, card)
  await expect(confirmation).toContainText('close all open linked pull requests')
  await attachScreenshot(page, BY_URL, 'confirm-close')
  await confirmation.getByRole('button', { name: 'Cancel' }).click()
  expect(record(playhouse, taskID).status).toBe('Review')
  expect(closes()).toEqual([])
  const mergedState = states + '731=merged\n735=merged\n'
  writeState(playhouse, mergedState + '736.fail-close=true\n')
  await dragToDone(page, card)
  await confirmation.getByRole('button', { name: 'Mark Done Anyway' }).click()
  const failure = alertNamed(page, "Couldn't move task to Done")
  await expect(failure).toContainText('close failed')
  expect(record(playhouse, taskID).status).toBe('Review')
  expect(existsSync(worktree.worktreePath)).toBe(true)
  await failure.getByRole('button', { name: 'OK' }).click()
  writeState(playhouse, mergedState)
  await dragToDone(page, card)
  await confirmation.getByRole('button', { name: 'Mark Done Anyway' }).click()
  await expect.poll(() => record(playhouse, taskID).status).toBe('Done')
  expect(closes()).toEqual(['close 736', 'close 736'])
  const done = record(playhouse, taskID)
  expect(done.status).toBe('Done')
  expect(((done.linkedPullRequests ?? []) as Row[]).map(row => row.number), 'The Done task keeps its link-only pull request listed.').toEqual([736])
  await openMonitors(page)
  await expect(page.getByTestId(`monitor-unread-${mergedEvent}`), "The Monitors page shows the confirmed merge's unread run.").toBeVisible({ timeout: 10_000 })
  expect(playhouse.cli('monitor', 'get', mergedEvent).unreadCount).toBe(1)
  expect((playhouse.cli('monitor', 'history', mergedEvent) as Row[]).map(entry => entry.message)).toEqual(['Poll action ran'])
  await expect(page.getByTestId(`monitor-status-${closedEvent}`), 'A closed unmerged link emits no merge event.').toContainText('Never run', { timeout: 5_000 })
  expect(playhouse.cli('monitor', 'get', closedEvent).lastRun ?? null, 'A closed unmerged link emits no merge event.').toBeNull()
  await attachScreenshot(page, BY_URL, 'only-the-confirmed-linked-pull-request-merge-woke-its-monitor')
})

const FAILURE = 'test_task_pr_create_reports_real_gh_failure'
// case-contract: test_task_pr_create_reports_real_gh_failure | The CLI confirms a new repository-backed task persists in Backlog; the UI shows no PR control there, then shows the active-card PR action after the conversation completes with a minimum 30-point hit target, on its own last row below the card title and time row and on the right, with that row absent while the task sits in Backlog. The active-card PR control visibly presents its native help on hover and keeps showing the pointing-hand cursor while its tooltip is up, with the arrow over the window's title bar, while hovering the card itself shows no tooltip and the card remains an openable control; the Done archive PR action remains available with its completed-task label and visibly presents its native help on hover with the pointing-hand cursor, then waits for the task lock before a real GitHub CLI or branch publication failure without saving a PR link or changing Done status. The card's PR button shows its full PR label with its hover capsule around it, not a truncated ellipsis; the button is the built-in pull requests plugin's, which `plugin list` reports as an enabled inline task card plugin.
test('test_task_pr_create_reports_real_gh_failure', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // As the native suite's default gh fixture: the board's probes find no pull request on GitHub.
  // Creating one still fails for real, since the task branch has no remote to publish to.
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const { page } = await launch(playhouse)
  const created = playhouse.cli('task', 'create', '--title', 'PR failure UI', '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`)
  const taskID = created.id as string
  // Manual, the default, kept explicit: this case drives the manual PR path.
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', '"manual"')
  expect(created.status).toBe('Backlog')
  const cardElement = page.getByTestId(`task-card-${taskID}`)
  await expect(cardElement, 'The backlog task card should render before checking its PR controls.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId(`task-create-pr-${taskID}`), 'Backlog cards must not expose a PR action.').toHaveCount(0)
  expect(created.repositoryWorktrees[0].mergeTarget).toBe('main')
  expect(playhouse.cli('task', 'pr', 'conflicts', taskID).repositories).toEqual([])
  await openTask(page, taskID, 'PR failure UI')
  await page.getByTestId('conversation-repository-badge-primary').click()
  const mergeTargetValue = page.getByTestId('conversation-repository-merge-target-value')
  await expect(mergeTargetValue).toBeVisible({ timeout: 5_000 })
  await expect(mergeTargetValue).toHaveText('main')
  await page.keyboard.press('Escape')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  const activeCreateButton = page.getByTestId(`task-create-pr-${taskID}`)
  await expect(activeCreateButton, 'An active repository task should expose its PR action on the card.').toBeVisible({ timeout: 5_000 })
  await activeCreateButton.scrollIntoViewIfNeeded()
  await expectHitTarget(activeCreateButton, 'The PR action')
  // The button draws its full PR label, not a truncated ellipsis.
  const label = activeCreateButton.locator('[data-atom="Text"]').first()
  await expect(label).toHaveText('PR')
  const labelFits = await label.evaluate(element => {
    const context = document.createElement('canvas').getContext('2d')!
    const style = getComputedStyle(element)
    context.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`
    return { text: context.measureText('PR').width, clipped: element.scrollWidth > element.clientWidth + 0.5 }
  })
  expect(labelFits.clipped, 'The PR button should not clip its label.').toBe(false)
  const ink = inkWidth(decodePNG(await label.screenshot({ scale: 'css', animations: 'disabled' })))
  expect(ink, `The PR button should draw its full PR label: ${ink} for ${labelFits.text}.`).toBeGreaterThanOrEqual(labelFits.text * 0.8)
  await attachScreenshot(page, FAILURE, 'active-card-shows-the-full-pr-button')
  // The button is the built-in pull requests plugin's, an inline task card plugin.
  const plugin = (playhouse.cli('plugin', 'list').plugins as Row[]).find(item => item.id === 'pull-requests')!
  expect(plugin.placement).toBe('taskItem')
  expect(plugin.presentation).toBe('inline')
  expect(plugin.builtIn).toBe(true)
  expect(plugin.enabled).toBe(true)
  // The control sits on its own last row, below the title and the time row, on the right; Backlog had no such row.
  // The time row holds the card's date and its token counter, as the native case measures it.
  const counter = page.getByTestId(`task-token-usage-counter-${taskID}`)
  await expect(counter, 'The finished turn recorded tokens, so the time row shows its counter.').toBeVisible({ timeout: 10_000 })
  const button = (await activeCreateButton.boundingBox())!
  const title = (await page.getByTestId(`task-title-${taskID}`).boundingBox())!
  const time = (await page.getByTestId(`task-created-time-${taskID}`).boundingBox())!
  const counterBox = (await counter.boundingBox())!
  const cardBox = (await cardElement.boundingBox())!
  expect(button.y, 'The pull-request row should sit below the title.').toBeGreaterThanOrEqual(title.y + title.height)
  expect(button.y, 'The pull-request row should sit below the time row.').toBeGreaterThanOrEqual(counterBox.y + counterBox.height)
  expect(button.y, "The pull-request row should sit below the time row's date.").toBeGreaterThanOrEqual(time.y + time.height)
  expect(button.y + button.height, "The pull-request row should be the card's last row.").toBeLessThanOrEqual(cardBox.y + cardBox.height + 1)
  expect(button.x + button.width / 2, 'The pull-request control should sit on the right.').toBeGreaterThan(cardBox.x + cardBox.width / 2)
  await expectHoverEmphasis(page, activeCreateButton)
  await expect(activeCreateButton).toHaveAttribute('aria-label', 'PR. Create a pull request for each repository linked to this task')
  await expectHelpAndHand(activeCreateButton, 'Create a pull request for each repository linked to this task')
  await expectHandStays(page, activeCreateButton, "The active card's PR button")
  await attachScreenshot(page, FAILURE, 'active-task-pr-control-shows-its-help-text')
  await expectTitleBarArrow(page)
  // Hovering the card itself shows no tooltip, and the card stays an openable control.
  await expect(cardElement, 'Hovering a task card shows no tooltip.').not.toHaveAttribute('title', /.+/)
  await expect(page.getByTestId(`task-title-${taskID}`)).not.toHaveAttribute('title', /.+/)
  await expect(cardElement).toBeEnabled()
  await expect(cardElement, 'The card keeps its accessibility label.').toHaveAccessibleName('PR failure UI')
  // The title lets the pointer through to the card (passThrough), so hover the card where the title sits.
  await cardElement.hover({ position: { x: 24, y: 20 } })
  // isHittable: a click there would reach the card (trial checks it without pressing).
  await cardElement.click({ position: { x: 24, y: 20 }, trial: true, timeout: 5_000 })
  const hovered = (await cardElement.boundingBox())!
  expect(await page.evaluate(({ x, y }) => document.elementFromPoint(x, y)?.closest('[title]')?.getAttribute('title') ?? null, { x: hovered.x + 24, y: hovered.y + 20 }),
    'Nothing under the resting pointer has a tooltip.').toBeNull()
  await attachScreenshot(page, FAILURE, 'hovering-a-task-card-shows-no-tooltip')
  await moveCardToDone(page, playhouse, taskID)
  expect(record(playhouse, taskID).status).toBe('Done')
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`), 'The completed task should be listed in the archive.').toBeVisible({ timeout: 10_000 })
  const createButton = page.getByTestId(`done-archive-create-pr-${taskID}`)
  await expect(createButton).toBeVisible({ timeout: 5_000 })
  await expectHoverEmphasis(page, createButton)
  await expect(createButton).toHaveAttribute('aria-label', 'PR. Create a pull request for each repository linked to this completed task')
  await expectHelpAndHand(createButton, 'Create a pull request for each repository linked to this completed task')
  await expectHandStays(page, createButton, "The archived task's PR action")
  await attachScreenshot(page, FAILURE, 'completed-task-pr-action-shows-its-help-text-in-the-archive')
  await attachElementScreenshot(createButton, FAILURE, 'completed-task-pr-action-help-text')
  await expectTitleBarArrow(page)
  const operationLock = await holdLock(taskOperationLock(playhouse.dataDirectory, taskID))
  try {
    await createButton.click()
    await page.waitForTimeout(250)
    await expect(page.getByRole('alertdialog'), 'The UI should wait on the task operation lock before starting the real gh lookup.').toHaveCount(0)
    const waiting = record(playhouse, taskID)
    expect(waiting.status).toBe('Done')
    expect(waiting.repositoryWorktrees[0].pullRequestNumber).toBeUndefined()
    expect(waiting.repositoryWorktrees[0].pullRequestURL).toBeUndefined()
  } finally {
    await operationLock.release()
  }
  const alert = page.getByRole('alertdialog')
  await expect(alert, "The archived task should report gh's inability to create a PR.").toBeVisible({ timeout: 20_000 })
  await expect(alert).toContainText(/gh auth login|publish the task branch/, { timeout: 5_000 })
  await alert.getByRole('button', { name: 'OK' }).click()
  const current = record(playhouse, taskID)
  expect(current.repositoryWorktrees[0].pullRequestNumber).toBeUndefined()
  expect(current.repositoryWorktrees[0].pullRequestURL).toBeUndefined()
  expect(current.repositoryWorktrees[0].mergeTarget).toBe('main')
  expect(current.status).toBe('Done')
})

const SKIPS = 'test_task_pr_create_skips_unchanged_repositories'
// case-contract: test_task_pr_create_skips_unchanged_repositories | PR creation opens a pull request only for repositories whose task branch has commits its merge target lacks: in a two-repository task where only the primary worktree changed, gh create runs once, against the primary worktree, the primary saves its PR number on a fresh read, and the unchanged secondary keeps no PR link instead of failing the whole operation with GitHub's no-commits error and is remembered as skipped at its branch head, so the card offers no further create action; a review sync with no change keeps the skip, and once the primary's pull request merges and the task moves to Done, the Done archive shows the primary's PR link and no create action either. A two-repository task whose every repository is unchanged is rejected with a message saying no repository has changes to open a pull request for, with no gh create call and no PR link saved, and both repositories are remembered as skipped. After the task changes one of them, the review sync clears only that repository's skip, the card's create action counts it alone as a single PR, and creating it opens exactly one more pull request, for that repository. A later change to the still-skipped repository beside that linked PR brings back a single create action for the repository without a linked pull request, and creating it with a given --title and --body opens that repository's pull request with that title and body and links it too. The UI shows the primary's PR link after clicking the PRs action and reports the all-unchanged message in the failure alert.
test('test_task_pr_create_skips_unchanged_repositories', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary'), secondary = playhouse.repository('secondary')
  let { app, page } = await launch(playhouse)
  const taskIDs: string[] = []
  for (const title of ['Skip unchanged UI', 'Nothing to propose UI']) {
    const id = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--repo', primary, '--repo', secondary,
      '--merge-target', `${primary}=main`, '--merge-target', `${secondary}=main`).id as string
    // Manual, the default, kept explicit: this case drives the manual PR path.
    playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', id, '--value', '"manual"')
    await openTask(page, id, title)
    await completeTaskWithFixtureAnswers(playhouse, page, id)
    await backToBoard(page)
    expect(record(playhouse, id).status).toBe('Review')
    taskIDs.push(id)
  }
  const [taskID, unchangedID] = taskIDs
  // Close the window before clearing the fixture provider sessions, as the native case quits.
  await app.close()
  for (const id of taskIDs) clearProviderSession(playhouse, id)
  ;({ app, page } = await launch(playhouse))

  const records = worktrees(playhouse, taskID)
  // Remotes live in the source repositories' shared config, so the second task's worktrees see them too.
  addOrigins(playhouse, records, 'skip-unchanged-remotes')
  const primaryWorktree = records[0].worktreePath as string
  const secondaryWorktree = records[1].worktreePath as string
  writeFileSync(join(primaryWorktree, 'task-change.txt'), 'Only the primary repository changed.\n')

  const createPRButton = page.getByTestId(`task-create-pr-${taskID}`)
  await expect(createPRButton, 'The two-repository task should expose its PRs action.').toBeVisible({ timeout: 5_000 })
  await createPRButton.scrollIntoViewIfNeeded()
  await createPRButton.click()
  const primaryLink = page.getByTestId(`task-pr-link-${taskID}-501`)
  await expect(primaryLink, 'The changed repository should get its pull request.').toBeVisible({ timeout: 30_000 })
  // The only repository without a PR is the unchanged one, so no create action remains.
  await expect(createPRButton, 'The card must not offer a pull request for the unchanged repository.').toHaveCount(0, { timeout: 30_000 })
  await expect(page.getByRole('alertdialog'), 'An unchanged repository must not fail the PR operation.').toHaveCount(0)
  const createdRecords = worktrees(playhouse, taskID)
  expect(createdRecords[0].pullRequestNumber).toBe(501)
  expect(createdRecords[1].pullRequestNumber, 'The unchanged repository must keep no PR link.').toBeUndefined()
  const secondaryHead = git(secondaryWorktree, 'rev-parse', 'HEAD').trim()
  expect(createdRecords[1].pullRequestSkippedHead, 'The unchanged repository must be remembered as skipped.').toBe(secondaryHead)
  expect(createTargets(playhouse), 'gh create must run only for the changed repository.').toEqual([resolved(primaryWorktree)])
  await attachScreenshot(page, SKIPS, 'only-the-changed-repository-gets-a-pull-request')

  // The review sync keeps the skip while the repository stays unchanged.
  playhouse.cli('task', 'pr', 'sync', taskID)
  expect(worktrees(playhouse, taskID)[1].pullRequestSkippedHead).toBe(secondaryHead)
  await page.waitForTimeout(3_000)
  await expect(createPRButton, 'A sync with no change must keep the create action hidden.').toHaveCount(0)

  // The Done archive reads the same skip, so it offers no create action either.
  writeState(playhouse, '501=merged\n')
  await moveCardToDone(page, playhouse, taskID)
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-pr-link-${taskID}-501`), 'The archived task should show its pull request.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId(`done-archive-create-pr-${taskID}`), 'The archive must not offer a pull request for the unchanged repository.').toHaveCount(0)
  await attachScreenshot(page, SKIPS, 'done-archive-offers-no-pr-for-the-unchanged-repository')
  // The open archive panel covers the Review column, so close it before using the board.
  await page.getByTestId('close-done-archive-button').click()
  await expect(page.getByTestId('done-archive-panel'), 'The Done archive should close before the board is used again.').toHaveCount(0, { timeout: 10_000 })

  // A task whose every repository is unchanged explains why no pull request was opened.
  const unchangedButton = page.getByTestId(`task-create-pr-${unchangedID}`)
  await expect(unchangedButton).toBeVisible({ timeout: 10_000 })
  await expect(unchangedButton).toHaveAttribute('aria-label', 'PRs. Create pull requests for each repository linked to this task')
  await unchangedButton.scrollIntoViewIfNeeded()
  await unchangedButton.click()
  const alert = alertNamed(page, 'Pull request operation failed')
  await expect(alert, 'A task with no changes should report why no pull request was opened.').toBeVisible({ timeout: 30_000 })
  await expect(alert).toContainText('No repository in this task has changes', { timeout: 5_000 })
  await attachScreenshot(page, SKIPS, 'a-task-with-no-changes-explains-why-no-pull-request-was-opened')
  await alert.getByRole('button', { name: 'OK' }).click()
  const skipped = worktrees(playhouse, unchangedID)
  expect(skipped.every(row => row.pullRequestNumber === undefined)).toBe(true)
  expect(skipped.every(row => typeof row.pullRequestSkippedHead === 'string' && row.pullRequestSkippedHead !== ''),
    'Both unchanged repositories must be remembered as skipped.').toBe(true)
  expect(createTargets(playhouse), 'An all-unchanged task must not call gh create.').toHaveLength(1)

  // Once the task changes one repository, the review sync offers that one a single PR.
  const laterWorktree = skipped[1].worktreePath as string
  writeFileSync(join(laterWorktree, 'later-change.txt'), 'The secondary repository changed later.\n')
  playhouse.cli('task', 'pr', 'sync', unchangedID)
  await expect(unchangedButton, 'Only the changed repository should count toward the PR action.')
    .toHaveAttribute('aria-label', 'PR. Create a pull request for each repository linked to this task', { timeout: 30_000 })
  const reopened = worktrees(playhouse, unchangedID)
  expect(reopened[0].pullRequestSkippedHead, 'The still-unchanged repository stays skipped.').toBe(skipped[0].pullRequestSkippedHead)
  expect(reopened[1].pullRequestSkippedHead, 'A changed repository must await a pull request again.').toBeUndefined()
  await attachScreenshot(page, SKIPS, 'a-later-change-to-one-skipped-repository-offers-a-single-pr')
  await unchangedButton.scrollIntoViewIfNeeded()
  await unchangedButton.click()
  await expect(page.getByTestId(`task-pr-link-${unchangedID}-502`), 'The later-changed repository should get its pull request.').toBeVisible({ timeout: 30_000 })
  await expect(unchangedButton, 'Every changed repository has a pull request, so no create action remains.').toHaveCount(0, { timeout: 30_000 })
  await expect(page.getByRole('alertdialog')).toHaveCount(0)
  expect(createTargets(playhouse), 'The later change must open exactly one more pull request, for the changed repository.')
    .toEqual([resolved(primaryWorktree), resolved(laterWorktree)])
  await attachScreenshot(page, SKIPS, 'only-the-later-changed-repository-gets-the-new-pull-request')

  // Beside a linked PR, a later change to the still-skipped repository brings back a single PR action.
  const laterPrimaryWorktree = skipped[0].worktreePath as string
  writeFileSync(join(laterPrimaryWorktree, 'later-change.txt'), 'The primary repository changed later.\n')
  playhouse.cli('task', 'pr', 'sync', unchangedID)
  await expect(unchangedButton, 'A repository changed beside a linked PR should be offered a pull request again.').toBeVisible({ timeout: 30_000 })
  await expect(unchangedButton).toHaveAttribute('aria-label', 'PR. Create a pull request for the repository without a linked pull request')
  await expect(page.getByTestId(`task-pr-link-${unchangedID}-502`)).toBeVisible()
  await attachScreenshot(page, SKIPS, 'a-later-change-beside-a-linked-pr-offers-a-single-pr')
  // Creating it with a given title and body opens the pull request with them.
  playhouse.cli('task', 'pr', 'create', unchangedID, '--title', 'Explain the later change', '--body', 'Why the primary changed later.')
  await expect(page.getByTestId(`task-pr-link-${unchangedID}-503`), 'The repository changed beside a linked PR should get its pull request.').toBeVisible({ timeout: 30_000 })
  await expect(unchangedButton, 'Both repositories now have pull requests, so no create action remains.').toHaveCount(0, { timeout: 30_000 })
  expect(createTargets(playhouse)).toEqual([resolved(primaryWorktree), resolved(laterWorktree), resolved(laterPrimaryWorktree)])
  const lastCreate = logLines(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_LOG).filter(line => line.startsWith('create\t')).at(-1)!
  expect(lastCreate, 'A given title and body open the pull request.').toContain('--title Explain the later change --body Why the primary changed later.')
})

const ARCHIVE = 'test_done_archive_displays_existing_pull_request_link'
// case-contract: test_done_archive_displays_existing_pull_request_link | CLI/XPC creates PRs for two repositories, verifies the first PR persists when the second creation fails, retries only the missing repository, confirms each gh create call targets the corresponding repository worktree, and confirms both saved numbers on fresh reads. The UI labels active-card and Done-archive multi-repository creation actions PRs, clicks the active action, verifies the partial-success retry action, confirms the gh create calls target both repository worktrees and retry only the failed one, then shows exact PR numbers on the active task and Done archive, including four-digit values without grouping separators, each with a hit target at least 30 points wide and tall. Hovering the outer padded edge of each PR link triggers its feedback.
test('test_done_archive_displays_existing_pull_request_link', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // The fixture `gh` handles list/create and merged-state calls without GitHub sign-in.
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary'), secondary = playhouse.repository('secondary')
  let { app, page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Archived linked PR UI', '--prompt', 'Fixture task description.', '--repo', primary, '--repo', secondary).id as string
  await openTask(page, taskID, 'Archived linked PR UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  await moveCardToDone(page, playhouse, taskID)
  expect(record(playhouse, taskID).status).toBe('Done')
  await page.getByTestId('done-archive-button').click()
  const archiveCreatePRButton = page.getByTestId(`done-archive-create-pr-${taskID}`)
  await expect(archiveCreatePRButton).toBeVisible({ timeout: 10_000 })
  await expect(archiveCreatePRButton).toHaveAttribute('aria-label', 'PRs. Create pull requests for each repository linked to this completed task')
  await attachScreenshot(page, ARCHIVE, 'done-archive-labels-its-multi-repository-action-prs')
  await page.getByTestId('close-done-archive-button').click()
  await expect(page.getByTestId('done-archive-panel'), 'Close the archive before returning to the active task board.').toHaveCount(0, { timeout: 5_000 })

  const activeTaskID = playhouse.cli('task', 'create', '--title', 'Active linked PR UI', '--prompt', 'Fixture task description.', '--repo', primary, '--repo', secondary).id as string
  // Manual, the default, kept explicit: this case drives the manual PR path.
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', activeTaskID, '--value', '"manual"')
  await openTask(page, activeTaskID, 'Active linked PR UI')
  await completeTaskWithFixtureAnswers(playhouse, page, activeTaskID)
  await backToBoard(page)
  expect(record(playhouse, activeTaskID).status).toBe('Review')
  // Close the window before clearing the fixture provider session, as the native case quits.
  await app.close()
  clearProviderSession(playhouse, activeTaskID)
  ;({ app, page } = await launch(playhouse))
  const createPRButton = page.getByTestId(`task-create-pr-${activeTaskID}`)
  await expect(createPRButton, 'An active repository task should expose its Create PR button.').toBeVisible({ timeout: 5_000 })
  await expect(createPRButton).toHaveAttribute('aria-label', 'PRs. Create pull requests for each repository linked to this task')
  await createPRButton.scrollIntoViewIfNeeded()
  await expectHoverEmphasis(page, createPRButton)
  await attachScreenshot(page, ARCHIVE, 'multi-repository-task-labels-its-action-prs')
  const records = worktrees(playhouse, activeTaskID)
  addOrigins(playhouse, records, 'multi-pr-remotes')
  records.forEach((row, index) => writeFileSync(join(row.worktreePath, 'task-change.txt'), `Repository ${index} task change.\n`))
  writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH!, '2\n')
  await createPRButton.click()
  const partialFailure = alertNamed(page, 'Pull request operation failed')
  await expect(partialFailure, "The second repository's configured gh failure should surface in the task.").toBeVisible({ timeout: 30_000 })
  await partialFailure.getByRole('button', { name: 'OK' }).click()
  const firstCreatedLink = page.getByTestId(`task-pr-link-${activeTaskID}-501`)
  await expect(firstCreatedLink, "The first repository's successful PR should persist after the second fails.").toBeVisible({ timeout: 10_000 })
  await expect(firstCreatedLink).toHaveAttribute('aria-label', '#501')
  const retryPRButton = page.getByTestId(`task-create-pr-${activeTaskID}`)
  await expect(retryPRButton, 'The task should keep a PR action while another repository has no PR.').toBeVisible({ timeout: 10_000 })
  // Only the repository still without a PR is counted, so the retry reads as a single PR.
  await expect(retryPRButton).toHaveAttribute('aria-label', 'PR. Create a pull request for the repository without a linked pull request')
  await attachScreenshot(page, ARCHIVE, 'task-shows-its-pr-and-retry-action-after-partial-creation')
  writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH!, '\n')
  await retryPRButton.click()
  const secondCreatedLink = page.getByTestId(`task-pr-link-${activeTaskID}-502`)
  // On failure, says what the retry reached: the saved worktrees and the gh fixture's create log.
  const retryState = () => JSON.stringify({ worktrees: worktrees(playhouse, activeTaskID), creates: logLines(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_LOG) })
  await expect(secondCreatedLink, 'Retry should create a PR for the repository still missing one.').toBeVisible({ timeout: 30_000 })
    .catch(error => { throw new Error(`${error.message}\nAfter the retry: ${retryState()}`) })
  await expect(secondCreatedLink).toHaveAttribute('aria-label', '#502')
  expect(worktrees(playhouse, activeTaskID).map(row => row.pullRequestNumber)).toEqual([501, 502])
  const createLog = logLines(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_LOG)
  expect(createLog.filter(line => line.startsWith('created\t'))).toHaveLength(2)
  expect(createLog.filter(line => line.startsWith('failed\t'))).toHaveLength(1)
  expect(createTargets(playhouse, true), 'The action should create one PR per repository and retry only the repository whose first create failed.')
    .toEqual([records[0], records[1], records[1]].map(row => resolved(row.worktreePath)))
  await attachScreenshot(page, ARCHIVE, 'task-shows-pr-numbers-for-both-repositories')

  // The app closes its window before the archived store is seeded.
  await app.close()
  playhouse.seedTaskPullRequest(activeTaskID, 1234, fixtureURL(1234))
  playhouse.seedTaskPullRequest(taskID, 1234, fixtureURL(1234))
  seedPullRequestAt(playhouse, taskID, 1235, fixtureURL(1235), 1)
  const persisted = record(playhouse, taskID)
  expect(persisted.status).toBe('Done')
  expect(persisted.repositoryWorktrees[0].pullRequestNumber).toBe(1234)
  expect(persisted.repositoryWorktrees[0].pullRequestURL).toBe(fixtureURL(1234))
  expect(persisted.repositoryWorktrees).toHaveLength(2)

  ;({ app, page } = await launch(playhouse))
  const firstActiveLink = page.getByTestId(`task-pr-link-${activeTaskID}-1234`)
  const secondActiveLink = page.getByTestId(`task-pr-link-${activeTaskID}-502`)
  await expect(firstActiveLink).toBeVisible({ timeout: 10_000 })
  await expect(secondActiveLink, "The active task card should show each repository's created PR number.").toBeVisible({ timeout: 10_000 })
  await expect(firstActiveLink).toHaveAttribute('aria-label', '#1234')
  await expect(firstActiveLink).toHaveText('#1234')
  await expect(secondActiveLink).toHaveAttribute('aria-label', '#502')
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`)).toBeVisible({ timeout: 10_000 })
  const prLink = page.getByTestId(`done-archive-pr-link-${taskID}-1234`)
  await expect(prLink, 'The Done archive should show the saved PR number as a link.').toBeVisible({ timeout: 10_000 })
  const secondPRLink = page.getByTestId(`done-archive-pr-link-${taskID}-1235`)
  await expect(secondPRLink, "The Done archive should show every repository's saved PR number.").toBeVisible({ timeout: 10_000 })
  await expect(prLink).toHaveAccessibleName('#1234')
  await expect(secondPRLink).toHaveAccessibleName('#1235')
  for (const link of [prLink, secondPRLink]) {
    await expectHitTarget(link, 'A Done archive PR link')
    await expectHittable(link, 'A Done archive PR link must be reachable at its own position, not resolved to the board under the archive.')
  }
  await expectHoverEmphasis(page, prLink)
  await attachScreenshot(page, ARCHIVE, 'done-archive-shows-the-linked-pull-request')
})

const CONFLICTS = 'test_review_pr_conflicts_probe_shows_red_link'
// case-contract: test_review_pr_conflicts_probe_shows_red_link | Separate Review task cards probe their linked pull requests concurrently on app focus, with refreshes limited to one per 20 seconds, with focus events during cooldown coalesced into one trailing refresh. `task pr status` reports a conflicting pull request with hasConflicts and red health beside a mergeable green one, and a mergeable pull request whose remote head is not pushed locally with its differing remote and local heads and no conflict. The board colours the conflicting pull request's number red and the mergeable one's green, with no separate conflict action on either card (Green mode fixes conflicts), and gives each PR link a hit target of at least 30×30 points. `task pr verify` is no longer a command: it fails as invalid_argument pointing at help.
test('test_review_pr_conflicts_probe_shows_red_link', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // Both probes must start before either answers (PLAYHOUSE_E2E_GH_EXPECTED_IDS), and the cooldown is 3 s.
  playhouse.ghFixture([123, 456])
  const cooldown = Number(playhouse.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS) * 1_000
  const primary = playhouse.repository('primary'), secondary = playhouse.repository('secondary')
  let { app, page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Review PR conflict UI', '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`).id as string
  await openTask(page, taskID, 'Review PR conflict UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 10_000 })
  const secondTaskID = playhouse.cli('task', 'create', '--title', 'Second Review PR conflict UI', '--prompt', 'Fixture task description.', '--repo', secondary,
    '--merge-target', `${secondary}=main`).id as string
  await openTask(page, secondTaskID, 'Second Review PR conflict UI')
  await completeTaskWithFixtureAnswers(playhouse, page, secondTaskID)
  await backToBoard(page)
  await expect(page.getByTestId(`task-card-${secondTaskID}`)).toBeVisible({ timeout: 10_000 })
  await app.close()
  playhouse.seedTaskPullRequest(taskID, 123, fixtureURL(123))
  playhouse.seedTaskPullRequest(secondTaskID, 456, fixtureURL(456))
  ;({ app, page } = await launch(playhouse))

  const link = page.getByTestId(`task-pr-link-${taskID}-123`)
  const conflictActions = page.locator('[data-testid^="task-resolve-pr-conflicts-"]')
  await expect(link).toBeVisible({ timeout: 10_000 })
  const secondLink = page.getByTestId(`task-pr-link-${secondTaskID}-456`)
  await expect(secondLink).toBeVisible({ timeout: 10_000 })
  await expectHitTarget(secondLink, "The second task's PR link")
  const started = playhouse.env.PLAYHOUSE_E2E_GH_STARTED_DIRECTORY!
  const marker = (number: number) => join(started, String(number))
  await expect.poll(() => existsSync(marker(123)), { timeout: 10_000 }).toBe(true)
  await expect.poll(() => existsSync(marker(456)), { timeout: 10_000, message: 'Both Review task probes should overlap on focus.' }).toBe(true)
  await expect(link, "A mergeable PR's number shows green.").toHaveAttribute('data-accessibility-value', 'green', { timeout: 10_000 })
  await expectNumberColor(link, 'green')
  const callCount = () => logLines(playhouse.env.PLAYHOUSE_E2E_GH_CALL_LOG).length
  // The cooldown is timed from a probe the app starts once it is idle: wait for the launch's probes to stop.
  let settledCalls = callCount()
  let callsSettled = false
  for (let attempt = 0; attempt < 8 && !callsSettled; attempt++) {
    await page.waitForTimeout(cooldown + 100)
    const calls = callCount()
    callsSettled = calls === settledCalls
    settledCalls = calls
  }
  expect(callsSettled, `The launch's GitHub probes should stop within the cooldown before it is timed; calls=${settledCalls}.`).toBe(true)
  for (const number of [123, 456]) rmSync(marker(number), { force: true })
  await activateOtherAppThenReturn(app)
  await expect.poll(() => [123, 456].every(number => existsSync(marker(number))) && callCount() === settledCalls + 2, {
    timeout: 10_000, message: 'Returning to the app after the cooldown probes both PRs at once.'
  }).toBe(true)
  writeState(playhouse, '123=conflicting\n')
  // The fixture touches started/<number> as each probe starts, so the marker's date is when the
  // last probe began. The trailing probe the focus events schedule may start only once the
  // cooldown since then has passed.
  const lastProbeStart = statSync(marker(123)).mtimeMs
  for (const number of [123, 456]) rmSync(marker(number), { force: true })
  const callsBeforeCooldownFocus = callCount()
  for (let index = 0; index < 4; index++) await activateOtherAppThenReturn(app)
  expect(Date.now() - lastProbeStart, 'The four focus changes should fit in the cooldown they test.').toBeLessThan(cooldown)
  await expect.poll(() => existsSync(marker(123)), { timeout: 25_000, message: 'Cooldown focus events should schedule a trailing GitHub probe.' }).toBe(true)
  const trailingProbeStart = statSync(marker(123)).mtimeMs
  expect(trailingProbeStart - lastProbeStart, 'Cooldown focus events should not start an immediate GitHub probe.').toBeGreaterThanOrEqual(cooldown - 250)
  await expect.poll(callCount, { timeout: 25_000, message: 'Cooldown focus events should coalesce into one trailing probe.' }).toBe(callsBeforeCooldownFocus + 2)
  await page.waitForTimeout(500)
  expect(callCount(), 'Four focus changes should produce exactly one probe per linked PR.').toBe(callsBeforeCooldownFocus + 2)
  await expect(link, 'Focus should discover the conflicting PR and colour its number red.').toHaveAttribute('data-accessibility-value', 'red', { timeout: 10_000 })
  await expect(secondLink, 'The mergeable PR stays green.').toHaveAttribute('data-accessibility-value', 'green')
  await expectNumberColor(link, 'red')
  await expectNumberColor(secondLink, 'green')
  await expect(conflictActions, 'The card offers no separate conflict action; Green mode fixes conflicts.').toHaveCount(0)
  await expectHitTarget(link, 'A PR link')
  expect(existsSync(marker(123))).toBe(true)
  expect(existsSync(marker(456)), 'Focus refresh should probe separate Review cards concurrently.').toBe(true)
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), CONFLICTS, 'a-conflicting-prs-number-shows-red-with-no-conflict-action-card')
  await attachScreenshot(page, CONFLICTS, 'review-cards-with-a-conflicting-red-pr-and-a-mergeable-green-pr')

  // A remote head not pushed locally is reported, and is not a conflict.
  const states = prStatus(playhouse, taskID)
  expect(states[0].hasConflicts).toBe(true)
  expect(states[0].health).toBe('red')
  writeState(playhouse, '123=unmerged\n456=head-mismatch\n')
  const mismatch = prStatus(playhouse, secondTaskID)[0]
  expect(mismatch.headRefOid, 'A remote head not pushed locally is reported as such.').not.toBe(mismatch.localHeadOid)
  expect(mismatch.hasConflicts, 'An unpushed head is not a conflict.').toBe(false)
  await expect(conflictActions).toHaveCount(0)
  const verify = playhouse.cliFailure('task', 'pr', 'verify', taskID)
  expect([verify.status, verify.code]).toEqual([2, 'invalid_argument'])
})

const PROBE_FAILURE = 'test_review_probe_failure_alerts_only_while_in_review'
// case-contract: test_review_probe_failure_alerts_only_while_in_review | A Review task whose linked pull request probe fails reports it: `task pr status` fails as operation_failed with the GitHub CLI's error, and the board raises its Pull request operation failed alert naming that error. Once the task moves to Done with --allow-unmerged, which removes its worktree, it is Done with no worktree left, a board probe that was already running when it moved raises no alert, and `task pr status` of the Done task lists only its recorded pull request, without probing, instead of the GitHub CLI's error. An event monitor for a confirmed merge of that task remains idle.
test('test_review_probe_failure_alerts_only_while_in_review', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // PR 999 is never probed, so every probe of 123 waits for it, then fails: a probe error that
  // holds for about two seconds before it is reported.
  playhouse.ghFixture([123, 999])
  const cooldown = Number(playhouse.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS) * 1_000
  const primary = playhouse.repository('primary')
  let { app, page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Review probe failure UI', '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`).id as string
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', '"manual"')
  await openTask(page, taskID, 'Review probe failure UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 10_000 }).toBe('Review')
  const worktreePath = worktrees(playhouse, taskID)[0].worktreePath as string
  await app.close()
  playhouse.seedTaskPullRequest(taskID, 123, fixtureURL(123))
  const monitorID = eventMonitor(playhouse, 'Wait for confirmed merge', { taskID })
  const started = join(playhouse.env.PLAYHOUSE_E2E_GH_STARTED_DIRECTORY!, '123')
  ;({ app, page } = await launch(playhouse))
  const alert = alertNamed(page, 'Pull request operation failed')
  await expect(alert, 'A failed probe of a task in Review raises the board\'s alert.').toBeVisible({ timeout: 15_000 })
  await expect(alert, "The alert names the probe's error.").toContainText('did not run in parallel')
  await attachScreenshot(page, PROBE_FAILURE, 'a-failed-probe-of-a-review-task-raises-the-alert')
  await alert.getByRole('button', { name: 'OK' }).click()
  await expect(alert).toHaveCount(0)
  // A trailing probe may still be held; let it report before the probe this step times against the move.
  if (await alert.waitFor({ state: 'visible', timeout: 4_000 }).then(() => true, () => false)) {
    await alert.getByRole('button', { name: 'OK' }).click()
    await expect(alert).toHaveCount(0)
  }

  // A probe already running when the task moves to Done fails after its worktree is gone.
  rmSync(started, { force: true })
  await expect.poll(async () => {
    if (existsSync(started)) return true
    await activateOtherAppThenReturn(app)
    const deadline = Date.now() + cooldown + 1_000
    while (Date.now() < deadline) {
      if (existsSync(started)) return true
      await new Promise(resolve => setTimeout(resolve, 50))
    }
    return false
  }, { timeout: 20_000, message: 'A focus probe of the Review task should start.' }).toBe(true)
  expect(playhouse.cli('task', 'move', taskID, 'Done', '--allow-unmerged').status).toBe('Done')
  expect(existsSync(worktreePath), 'Moving to Done removes the worktree the running probe reads.').toBe(false)
  await expect(page.getByTestId(`task-card-${taskID}`), 'The Done task leaves the board.').toHaveCount(0, { timeout: 10_000 })
  // The held probe fails about two seconds after it started; give its result time to land.
  await page.waitForTimeout(5_000)
  await expect(alert, 'A probe that failed after its task left Review raises no alert.').toHaveCount(0)
  await expect(page.getByRole('alertdialog'), 'Nor any other alert.').toHaveCount(0)
  await attachScreenshot(page, PROBE_FAILURE, 'no-alert-for-a-probe-that-failed-after-the-task-moved-to-done')
  const doneStates = prStatus(playhouse, taskID)
  expect(doneStates.map(item => item.number), 'A Done task whose worktree was removed lists only its recorded pull request, without probing GitHub.').toEqual([123])
  expect(doneStates[0].past).toBeUndefined()
  await openMonitors(page)
  await expect(page.getByTestId(`monitor-status-${monitorID}`), 'The merge monitor stays idle.').toContainText('Never run', { timeout: 5_000 })
  expect(playhouse.cli('monitor', 'get', monitorID).lastRun ?? null, 'The merge monitor stays idle.').toBeNull()
  await attachScreenshot(page, PROBE_FAILURE, 'the-merge-monitor-has-never-run')
})

const DETECT = 'test_task_pr_status_detects_branch_pull_requests_and_switched_branches'
// case-contract: test_task_pr_status_detects_branch_pull_requests_and_switched_branches | A pull request status read looks up the pull request GitHub has for each started worktree's checked-out branch, so one opened outside Playhouse (for example with gh pr create) is recorded with its number and URL and listed by `task get` and `task pr status` with the worktree it belongs to. Two worktrees of one repository each get their own. When a worktree's branch was switched by hand, the read records the branch actually checked out, keeps the earlier pull request listed with the task's past pull requests, and finds the new branch's pull request; a closed pull request is recorded as closed, and `task pr status` lists it with closed health beside the open one and the earlier one marked past; a later one for that branch replaces it. After one worktree's pull request merges, `task repository renew --worktree <path>` gives just that worktree a fresh branch, lists the merged pull request once with the past ones, and leaves the other worktree and its pull request as they were. Once that one merges too, the repository's single chip opens the renewed worktree, the one whose pull request isn't merged, and its branch menu lists the other with its merged pull request, whose settings show read-only. A read that finds nothing leaves the task unchanged, and a Done task is never probed: its status read lists only its recorded pull requests. The task card has room for two pull request numbers: up to two show on it as they are; with more, a single open one stays on the card beside an "N past" button whose popover lists the merged, closed and earlier ones, and with several open ones every pull request moves into the popover of an "N PRs" button, open ones first and each group oldest first.
test('test_task_pr_status_detects_branch_pull_requests_and_switched_branches', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const detectLog = playhouse.env.PLAYHOUSE_E2E_GH_DETECT_LOG
  const primary = playhouse.repository('primary')
  const { page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', 'Detect pull requests UI', '--prompt', 'Fixture task description.', '--repo', primary).id as string
  await openTask(page, taskID, 'Detect pull requests UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  const first = worktrees(playhouse, taskID)[0]
  const firstBranch = first.branch as string
  const firstPath = first.worktreePath as string
  const second = (playhouse.cli('task', 'repository', 'add-worktree', taskID, '--repo', primary, '--branch', 'detect-second').repositoryWorktrees as Row[]).at(-1)!
  const secondPath = second.worktreePath as string

  expect(prStatus(playhouse, taskID), 'No pull request exists yet.').toHaveLength(0)
  const probes = readLog(detectLog)
  expect(probes).toContain(`--head ${firstBranch} --state all`)
  expect(probes).toContain('--head detect-second --state all')
  expect(worktrees(playhouse, taskID).map(row => row.pullRequestNumber).filter(Boolean)).toEqual([])

  // Both PRs were opened with gh pr create, outside Playhouse. The card's own probe finds them:
  // a third worktree changes its branches, so it looks again without any CLI status read.
  writeState(playhouse, `head.${firstBranch}=611\nhead.detect-second=612\n`)
  const probe = (playhouse.cli('task', 'repository', 'add-worktree', taskID, '--repo', primary, '--branch', 'detect-probe').repositoryWorktrees as Row[]).at(-1)!
  const prLink = (number: number) => page.getByTestId(`task-pr-link-${taskID}-${number}`)
  await expect(prLink(611), 'The card probed its worktrees\' branches.').toBeVisible({ timeout: 30_000 })
  await expect(prLink(612), "The card lists each worktree's detected pull request.").toBeVisible({ timeout: 15_000 })
  expect(worktrees(playhouse, taskID).map(row => row.pullRequestNumber).filter(Boolean)).toEqual([611, 612])
  playhouse.cli('task', 'repository', 'remove', taskID, '--worktree', probe.worktreePath)
  const status = prStatus(playhouse, taskID)
  expect(new Set(status.map(item => `${item.number} ${item.worktreePath}`))).toEqual(new Set([`611 ${firstPath}`, `612 ${secondPath}`]))
  const listButton = page.getByTestId(`task-pr-list-button-${taskID}`)
  await expect(listButton, 'Two PRs fit on the card, so no list button shows.').toHaveCount(0)
  await prLink(612).scrollIntoViewIfNeeded()
  await attachScreenshot(page, DETECT, 'card-lists-both-detected-pull-requests')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), DETECT, 'the-cards-pull-request-links-one-per-worktree')

  // Someone switches the second worktree to another branch by hand and opens a PR there, later closed.
  git(secondPath, 'checkout', '-q', '-b', 'detect-switched')
  writeState(playhouse, `head.${firstBranch}=611\nhead.detect-second=612\nhead.detect-switched=613\n613.closed=true\n`)
  const switchedStatus = prStatus(playhouse, taskID)
  expect(switchedStatus.map(item => `${item.number} closed=${item.closed ?? false} past=${item.past ?? false}`).sort(),
    'The status read lists the open PR, the closed one and the earlier branch\'s PR, marked past.')
    .toEqual(['611 closed=false past=false', '612 closed=false past=true', '613 closed=true past=false'])
  expect(switchedStatus.find(item => item.number === 613)?.health).toBe('closed')
  const switched = worktrees(playhouse, taskID).at(-1)!
  expect(switched.branch, 'The checked-out branch replaces the recorded one.').toBe('detect-switched')
  expect(switched.pullRequestNumber).toBe(613)
  expect(switched.isPullRequestClosed).toBe(true)
  expect(pastNumbers(playhouse, taskID), "The earlier branch's PR stays listed.").toEqual([612])
  expect(worktrees(playhouse, taskID)[0].pullRequestNumber, 'The other worktree keeps its PR.').toBe(611)
  // Three PRs don't fit on the card: the open one stays and the earlier and closed ones move behind a button listing them.
  await expect(listButton).toHaveAttribute('data-accessibility-value', 'past', { timeout: 15_000 })
  await expect(listButton).toHaveAttribute('aria-label', '2 past. Show past pull requests')
  await expect(prLink(611), 'The open PR stays on the card.').toBeVisible()
  await expect(prLink(612), 'The past PRs leave the card for the list.').toHaveCount(0)
  await expect(prLink(613)).toHaveCount(0)
  await listButton.scrollIntoViewIfNeeded()
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), DETECT, 'the-open-pr-stays-on-the-card-beside-the-past-prs-button')
  await listButton.click()
  await expect(prLink(613)).toBeVisible({ timeout: 5_000 })
  await expect(prLink(613), 'A closed PR reads as closed.').toHaveAttribute('data-accessibility-value', 'closed', { timeout: 10_000 })
  await expect(prLink(612), 'The earlier PR is listed.').toBeVisible()
  expect((await prLink(612).boundingBox())!.y, 'The list is oldest first.').toBeLessThan((await prLink(613).boundingBox())!.y)
  await attachScreenshot(page, DETECT, 'switched-branch-earlier-and-closed-prs-listed')
  await attachElementScreenshot(page.getByTestId(`task-pr-list-${taskID}`), DETECT, 'the-past-prs-list-the-earlier-pr-above-the-closed-one')
  await page.keyboard.press('Escape')
  await expect(prLink(613), 'Escape closes the list.').toHaveCount(0, { timeout: 5_000 })

  // The closed PR is replaced by a fresh one for the same branch.
  writeState(playhouse, `head.${firstBranch}=611\nhead.detect-switched=614\n`)
  prStatus(playhouse, taskID)
  expect(worktrees(playhouse, taskID).at(-1)!.pullRequestNumber).toBe(614)
  expect(pastNumbers(playhouse, taskID)).toEqual([612, 613])
  // With two open PRs, every PR moves into the list: the open ones first, then the past ones.
  await expect(listButton).toHaveAttribute('data-accessibility-value', 'all', { timeout: 15_000 })
  await expect(listButton).toHaveAttribute('aria-label', '4 PRs. Show pull requests')
  await expect(prLink(611), 'Several open PRs leave the card for the list.').toHaveCount(0)
  await listButton.scrollIntoViewIfNeeded()
  await listButton.click()
  await expect(prLink(614)).toBeVisible({ timeout: 5_000 })
  const listedOrder: number[] = []
  for (const number of [611, 614, 612, 613]) listedOrder.push((await prLink(number).boundingBox())!.y)
  expect(listedOrder, `Open PRs come first, then the past ones, each oldest first: ${listedOrder}`).toEqual([...listedOrder].sort((a, b) => a - b))
  await attachScreenshot(page, DETECT, 'two-open-prs-every-pr-listed-open-ones-first')
  const checkStatuses = async () => {
    const ends = await page.getByTestId(`task-pr-list-${taskID}`).locator('a').evaluateAll(links =>
      links.map(link => {
        const status = link.querySelectorAll('[data-atom="Text"]')[2]
        const edge = link.closest('.ph-popover')!.getBoundingClientRect().right
        return { inset: edge - status.getBoundingClientRect().right, clipped: status.scrollWidth > status.clientWidth }
      }))
    expect(ends.length).toBeGreaterThan(1)
    for (const { inset, clipped } of ends) {
      expect(clipped).toBe(false)
      expect(inset).toBeGreaterThan(0)
      expect(Math.abs(inset - ends[0].inset)).toBeLessThanOrEqual(1)
    }
  }
  await checkStatuses()
  await attachElementScreenshot(page.getByTestId(`task-pr-list-${taskID}`), DETECT, 'the-pull-request-list-open-ones-above-the-past-ones')
  await page.keyboard.press('Escape')
  await expect(prLink(614), 'Escape closes the list.').toHaveCount(0, { timeout: 5_000 })

  // The first worktree's PR merges; renewing just that worktree gives it a fresh branch.
  writeState(playhouse, `611=merged\nhead.${firstBranch}=611\nhead.detect-switched=614\n`)
  prStatus(playhouse, taskID)
  expect(worktrees(playhouse, taskID)[0].isPullRequestMerged).toBe(true)
  const renewed = playhouse.cli('task', 'repository', 'renew', taskID, '--worktree', firstPath).repositoryWorktrees as Row[]
  expect(renewed).toHaveLength(2)
  expect(renewed[0].branch, 'The renewed worktree is on a fresh branch.').not.toBe(firstBranch)
  expect(renewed[0].pullRequestNumber).toBeUndefined()
  expect(renewed[1].worktreePath).toBe(secondPath)
  expect(renewed[1].branch).toBe('detect-switched')
  expect(renewed[1].pullRequestNumber, 'The other worktree and its PR are unchanged.').toBe(614)
  expect(pastNumbers(playhouse, taskID).sort(), 'The merged PR is listed once with the past ones.').toEqual([611, 612, 613])
  // One open PR is left: it shows on the card again, and the merged one joins the past ones.
  await expect(listButton).toHaveAttribute('data-accessibility-value', 'past', { timeout: 15_000 })
  await expect(prLink(614), "The sibling's open PR stays on the card.").toBeVisible({ timeout: 15_000 })
  await expect(listButton).toHaveAttribute('aria-label', '3 past. Show past pull requests')
  await listButton.scrollIntoViewIfNeeded()
  await listButton.click()
  await expect(prLink(611), 'The list keeps the merged PR, read as merged.').toHaveAttribute('data-accessibility-value', 'merged', { timeout: 15_000 })
  await checkStatuses()
  await attachScreenshot(page, DETECT, 'renewed-worktree-merged-pr-listed-sibling-on-the-card')
  await page.keyboard.press('Escape')
  await expect(prLink(611), 'Escape closes the list.').toHaveCount(0, { timeout: 5_000 })

  writeState(playhouse, '611=merged\n614=merged\nhead.detect-switched=614\n')
  // Once the sibling's PR merges too, the repository's one chip opens the renewed worktree, the
  // active one, and its branch menu shows the merged worktree's locked settings.
  prStatus(playhouse, taskID)
  await expect.poll(() => worktrees(playhouse, taskID).at(-1)!.isPullRequestMerged, { timeout: 15_000 }).toBe(true)
  const renewedBranch = renewed[0].branch as string
  await openTask(page, taskID, 'Detect pull requests UI')
  const chip = page.getByTestId('conversation-repository-badge-primary')
  await expect(chip).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-badge-primary-detect-switched'), "One chip for the repository's two worktrees.").toHaveCount(0)
  await expect(chip).toHaveAccessibleName('primary')
  const chipCapsule = page.getByTestId('conversation-repository-chip-primary')
  for (const number of [611, 614]) {
    const links = page.getByTestId(`task-header-pr-link-${number}`)
    await expect(links.first(), `The header links #${number}.`).toBeVisible({ timeout: 10_000 })
    await expect(links, `#${number} is linked once.`).toHaveCount(1)
    expect(await contains(chipCapsule, links.first()), `#${number} sits inside the repository's one chip.`).toBe(true)
  }
  await attachElementScreenshot(chipCapsule, DETECT, 'one-chip-links-the-pull-requests-of-both-worktrees')
  await chip.click()
  const branchValue = page.getByTestId('conversation-repository-branch-value')
  await expect(branchValue, "The chip opens the worktree whose pull request isn't merged.").toHaveText(renewedBranch, { timeout: 5_000 })
  const worktreeMenu = page.getByTestId('conversation-repository-worktree-menu')
  await expect(worktreeMenu).toBeVisible({ timeout: 5_000 })
  await worktreeMenu.click()
  const mergedChoice = page.getByTestId('conversation-repository-worktree-detect-switched')
  await expect(mergedChoice).toBeVisible({ timeout: 5_000 })
  await expect(mergedChoice, 'The menu marks the merged worktree.').toContainText('#614 merged')
  await attachScreenshot(page, DETECT, 'the-branch-menu-lists-the-merged-worktree')
  await mergedChoice.click()
  await expect(branchValue).toHaveText('detect-switched', { timeout: 5_000 })
  await expect(page.getByTestId('conversation-repository-settings-locked'), "A merged worktree's settings are read-only.").toBeVisible()
  await expect(page.getByTestId('conversation-repository-branch-edit')).toHaveCount(0)
  await attachScreenshot(page, DETECT, 'the-merged-worktrees-read-only-settings')
  await page.keyboard.press('Escape')
  await backToBoard(page)
  await settleProbes(detectLog)
  expect(playhouse.cli('task', 'move', taskID, 'Done').status).toBe('Done')
  const probesAtDone = readLog(detectLog)
  expect(prStatus(playhouse, taskID).map(item => `${item.number} past=${item.past ?? false}`).sort(), 'A Done task lists its recorded pull requests without probing.')
    .toEqual(['611 past=true', '612 past=true', '613 past=true', '614 past=false'])
  expect(readLog(detectLog), 'A Done task is never probed.').toBe(probesAtDone)
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`)).toBeVisible({ timeout: 10_000 })
  for (const number of [611, 612, 613, 614]) {
    const archived = page.getByTestId(`done-archive-pr-link-${taskID}-${number}`)
    await expect(archived, `The Done archive row lists PR #${number}.`).toBeVisible({ timeout: 10_000 })
    // Four links beside the title keep each number on one line: a wrapped number would shrink its link to the 30 pt minimum.
    expect((await archived.boundingBox())!.width, `PR #${number} isn't wrapped.`).toBeGreaterThan(31)
  }
  await expect(page.getByTestId(`done-archive-pr-link-${taskID}-613`)).toHaveAttribute('data-accessibility-value', 'closed')
  await expect(page.getByTestId(`done-archive-pr-link-${taskID}-614`)).toHaveAttribute('data-accessibility-value', 'merged')
  await attachElementScreenshot(page.getByTestId(`done-archive-task-${taskID}`), DETECT, 'the-done-archive-rows-pull-request-links')
  await attachScreenshot(page, DETECT, 'done-archive-lists-every-pull-request-of-the-task')
})
