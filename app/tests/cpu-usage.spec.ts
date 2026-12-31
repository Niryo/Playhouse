import { existsSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { cpus } from 'node:os'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import { dominantPixels, expectDominant, open } from './support/usage'

/**
 * The task card's left-edge CPU bar (TaskItemView, PlayhouseUITests+Cases26): the daemon's
 * process-tree samples for a running Claude Code fixture turn, and per-worktree attribution
 * inside one shared Codex fixture app-server.
 */

const CLAUDE = 'test_task_cpu_usage_reports_claude_process_tree_load'
const CODEX = 'test_task_cpu_usage_attributes_codex_load_by_worktree'

// case-contract: test_task_cpu_usage_reports_claude_process_tree_load | A newly created Claude task reports cpu-usage as not running before any turn starts. While a real Claude Code fixture turn burns CPU in a real child process, two successive `task cpu-usage` reads establish a baseline and then a plausible non-zero percentage for the task's process tree, the task card's CPU bar reads cool green against the default multi-core ceiling and hot red once the ceiling is lowered to match that load, and the reading returns to not-running once the turn completes.
test('test_task_cpu_usage_reports_claude_process_tree_load', async ({ playhouse }) => {
  test.setTimeout(180_000)
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: playhouse.claudeFixture('claude-fixture-ui-cpu-usage'),
    PLAYHOUSE_E2E_CLAUDE_FIXTURE_BURN_CPU: '1', PLAYHOUSE_E2E_CLAUDE_FIXTURE_BURN_CPU_SECONDS: '25'
  })
  const { page } = await open(playhouse)
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Claude CPU usage', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await expect(card(page, 'Claude CPU usage')).toBeVisible({ timeout: 10_000 })

  const bar = page.getByTestId(`task-cpu-usage-bar-${taskID}`)
  const taskCard = page.getByTestId(`task-card-${taskID}`)
  await expect(bar, 'A task with no turn yet should show no CPU bar.').toHaveCount(0)

  const turn = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Tell me a story.')
  await expect.poll(() => playhouse.cli('task', 'get', taskID).claudeSessionID, { timeout: 10_000, message: 'The Claude fixture turn should start a session while it burns CPU.' })
    .toBeTruthy()

  await expect(bar, 'A busy Claude task should show its left-edge CPU bar.').toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, CLAUDE, 'task-card-shows-a-busy-claude-tasks-cpu-bar')
  // Against the default, core-count-scaled ceiling, one burning core is a small fraction of the
  // total, so the bar still reads cool green; sampled off the card's left edge.
  await expectDominant(taskCard, 'green', 'One burning core against the default multi-core ceiling should still read cool green.', 0.06)
  await attachElementScreenshot(taskCard, CLAUDE, 'cpu-bar-reads-green-against-the-default-multi-core-ceiling')

  // A low ceiling guarantees the same load now reads clearly hot, whatever the core count.
  playhouse.cli('settings', 'set-cpu-usage-color-max', '50')
  await expectDominant(taskCard, 'red', 'A single burning core should read hot against a 50% ceiling.', 0.06)
  await attachElementScreenshot(taskCard, CLAUDE, 'cpu-bar-reads-hot-once-usage-reaches-the-lowered-ceiling')

  await turn.finish(90_000)
  await expect(bar, 'The bar should disappear once the turn completes.').toHaveCount(0, { timeout: 15_000 })
})

// case-contract: test_task_cpu_usage_attributes_codex_load_by_worktree | Two Codex tasks rooted in different repository folders share one real fixture app-server. Before any turn each reports cpu-usage as not running. While task A's turn runs a real CPU-burning child process in A's folder and task B's concurrent turn runs an idle child in B's folder, both children belong to the same app-server process; once a baseline is sampled, `task cpu-usage` attributes a plausible non-zero percentage to A and a near-zero one to B, and the task cards show A's CPU bar reading hot against a lowered ceiling beside B's visible but empty bar. Both readings return to not-running once the turns complete.
test('test_task_cpu_usage_attributes_codex_load_by_worktree', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('cpu-attribution')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await open(playhouse)
  const primary = playhouse.repository('primary'), secondary = playhouse.repository('secondary')
  const create = (title: string, root: string) => playhouse.cli<{ id: string }>('task', 'create', '--title', title,
    '--prompt', 'Fixture task description.', '--root', root, '--provider', 'codex').id
  const busyID = create('Codex busy worktree', primary)
  const idleID = create('Codex idle worktree', secondary)
  await expect(card(page, 'Codex busy worktree')).toBeVisible({ timeout: 10_000 })
  await expect(card(page, 'Codex idle worktree')).toBeVisible({ timeout: 10_000 })

  const busyBar = page.getByTestId(`task-cpu-usage-bar-${busyID}`), idleBar = page.getByTestId(`task-cpu-usage-bar-${idleID}`)
  const busyCard = page.getByTestId(`task-card-${busyID}`), idleCard = page.getByTestId(`task-card-${idleID}`)
  for (const taskID of [busyID, idleID]) {
    const before = playhouse.cli('task', 'cpu-usage', taskID)
    expect(before.cpuPercent ?? null, 'A Codex task with no turn yet has nothing to sample.').toBeNull()
    expect(before.reason).toBe('not_running')
  }
  await expect(busyBar, 'A Codex task with no turn yet should show no CPU bar.').toHaveCount(0)
  await expect(idleBar, 'A Codex task with no turn yet should show no CPU bar.').toHaveCount(0)

  const busy = playhouse.startCLI({}, 'conversation', 'send', busyID, '--message', 'Please burn cpu for 25 seconds.')
  const idle = playhouse.startCLI({}, 'conversation', 'send', idleID, '--message', 'Please idle cpu for 25 seconds.')
  const childRecord = (kind: string): { pid: number; parentPID: number; workingDirectory: string } | undefined => {
    const path = `${executable}.cpu-child-${kind}.json`
    if (!existsSync(path)) return undefined
    try { return JSON.parse(readFileSync(path, 'utf8')) } catch { return undefined }
  }
  try {
    await expect.poll(() => !!childRecord('burn') && !!childRecord('idle'), { timeout: 15_000, message: "Both tasks' turns should be running their command children." }).toBe(true)
    const burn = childRecord('burn')!, rest = childRecord('idle')!
    expect(burn.parentPID, "Both tasks' commands should run under one shared app-server.").toBe(rest.parentPID)
    expect(realpathSync(burn.workingDirectory), 'The busy command runs in its task\'s folder.').toBe(realpathSync(primary))
    expect(realpathSync(rest.workingDirectory), 'The idle command runs in its task\'s folder.').toBe(realpathSync(secondary))

    await expect(busyBar, 'The busy Codex task should show its left-edge CPU bar.').toBeAttached({ timeout: 15_000 })
    await expect(idleBar, 'A running Codex task with an idle command still shows its (empty) CPU bar.').toBeAttached({ timeout: 15_000 })
    await attachScreenshot(page, CODEX, 'busy-and-idle-codex-task-cards-both-show-a-cpu-bar')

    await expect.poll(() => [busyID, idleID].every(taskID => typeof playhouse.cli('task', 'cpu-usage', taskID).cpuPercent === 'number'),
      { timeout: 10_000, message: 'Both running Codex tasks should be sampled.' }).toBe(true)
    await page.waitForTimeout(1_000)
    let busyReading = playhouse.cli('task', 'cpu-usage', busyID)
    await expect.poll(() => {
      busyReading = playhouse.cli('task', 'cpu-usage', busyID)
      return busyReading.cpuPercent
    }, { timeout: 5_000, message: 'The busy child should produce a hot CPU interval.' }).toBeGreaterThan(20)
    const idleReading = playhouse.cli('task', 'cpu-usage', idleID)
    expect(typeof busyReading.cpuPercent, JSON.stringify(busyReading)).toBe('number')
    expect(typeof idleReading.cpuPercent, `A running Codex task with an idle command still reports a value: ${JSON.stringify(idleReading)}`).toBe('number')
    expect(busyReading.cpuPercent, "The busy-looping command's CPU should be attributed to its own task.").toBeGreaterThan(20)
    expect(busyReading.cpuPercent, "One busy loop can't exceed every core.").toBeLessThan(cpus().length * 100 + 50)
    expect(idleReading.cpuPercent, "The other task's busy command must not leak into the idle task's reading.").toBeLessThan(5)
    // The bars' own labels carry the streamed reading: the idle card's is present but empty.
    await expect(idleBar, "The idle Codex task's bar should read 0%.").toHaveAttribute('aria-label', 'CPU 0%', { timeout: 10_000 })
    await expect.poll(async () => {
      const label = await busyBar.getAttribute('aria-label').catch(() => null)
      return !!label && label.startsWith('CPU ') && label !== 'CPU 0%'
    }, { timeout: 10_000, message: "The busy Codex task's bar should report its load." }).toBe(true)

    // A ceiling below one busy core makes the busy task's bar read clearly hot while the idle
    // task's bar stays empty, sampled off each card's left edge.
    playhouse.cli('settings', 'set-cpu-usage-color-max', '50')
    await expectDominant(busyCard, 'red', 'The busy Codex task should read hot against a 50% ceiling.', 0.06)
    await expect(idleBar, 'The idle Codex task keeps its bar while its turn runs.').toBeAttached()
    expect(await dominantPixels(idleCard, 'red', 0.06), "The idle Codex task's bar should stay empty, not inherit the busy task's load.").toBeLessThanOrEqual(4)
    await attachScreenshot(page, CODEX, 'busy-codex-tasks-bar-reads-hot-beside-the-idle-tasks-empty-bar')

    // The readings are in, so both commands can end now instead of running out their time.
    writeFileSync(`${executable}.cpu-release`, 'Playhouse test owns this fixture marker.\n')
    await busy.finish(90_000)
    await idle.finish(90_000)
  } finally {
    // A failed assertion must not leave the daemon-side burn running into later cases.
    const burner = childRecord('burn')
    if (burner) try { process.kill(burner.pid, 'SIGTERM') } catch {}
  }
  await expect(busyBar, 'Both bars should disappear once the turns complete.').toHaveCount(0, { timeout: 15_000 })
  await expect(idleBar, 'Both bars should disappear once the turns complete.').toHaveCount(0, { timeout: 15_000 })
  for (const taskID of [busyID, idleID]) {
    const finished = playhouse.cli('task', 'cpu-usage', taskID)
    expect(finished.cpuPercent ?? null, 'A finished Codex turn is no longer running.').toBeNull()
    expect(finished.reason).toBe('not_running')
  }
  await attachScreenshot(page, CODEX, 'both-codex-task-cards-drop-their-cpu-bars-once-the-turns-finish')
})
