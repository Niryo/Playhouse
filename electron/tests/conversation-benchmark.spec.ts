import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { captureDirectory, expect, test } from './support/playhouse'
import { conversationExecute, conversationRows, openTask, returnToBoard, scrollValue, scrollView } from './support/transcript'

/**
 * The long-conversation benchmark the Electron POC ran (spikes/electron-poc/REPORT.md), against the
 * production transcript: 1,622 messages stored in the real conversation store, read a page at a
 * time from the daemon. It reports opening time (board click to the second animation frame after
 * the newest page shows), the time to page in the whole history, the POC's sweep (600 frames from
 * the bottom to the top) and 120 endpoint jumps with frame cadence, missing-row samples at 2%, 50%
 * and 98% of the viewport in every frame, peak mounted rows, and the app's working sets.
 *
 * It is not a parity case; playwright.config.ts leaves it out of a run unless it is selected:
 *   scripts/test-ui-tart.sh --electron --case bench_conversation_long_history
 */
const BENCH = 'bench_conversation_long_history'
const TURNS = 811

/** Varied markdown replies: paragraphs, lists, headings and fenced code, as a real long thread has. */
function reply(index: number): string {
  const paragraph = (n: number) => `Paragraph ${n} of reply ${index}: the transcript keeps the row under the reader in place while ` +
    'older pages are prepended and rows above are measured, so scrolling through a long history stays smooth and free of gaps.'
  switch (index % 6) {
    case 0: return `Reply ${index}.`
    case 1: return [paragraph(1), paragraph(2), paragraph(3)].join('\n\n')
    case 2: return `### Step ${index}\n\n- Read the page\n- Measure each row\n- Keep the anchor\n\n${paragraph(1)}`
    case 3: return `Here is the change for ${index}:\n\n\`\`\`swift\nfunc page${index}(before id: String?) async throws -> [Message] {\n    let rows = try await store.read(limit: 80, before: id)\n    return rows.map(Message.init)\n}\n\`\`\`\n\n${paragraph(1)}`
    case 4: return `\`\`\`ts\nexport function settle${index}(rows: number[]) {\n  return rows.reduce((sum, height) => sum + height, 0)\n}\n\`\`\`\n\nThat is **${index}** with \`inline code\` and a [link](https://example.com).`
    default: return Array.from({ length: 6 }, (_, n) => paragraph(n + 1)).join('\n\n')
  }
}

test(BENCH, async ({ playhouse }) => {
  test.setTimeout(900_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]?.setSize(1280, 820))
  const taskID = playhouse.cli('task', 'create', '--title', 'Long history benchmark', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  playhouse.cli('conversation', 'send', taskID, '--message', 'Seed the segment.')
  // Let any follow-up (an outcome recovery prompt) finish before the store is rewritten.
  const settled = async () => {
    const before = playhouse.cli('conversation', 'history', taskID, '--limit', '1').earlierMessageCount
    await new Promise(resolve => setTimeout(resolve, 3_000))
    return playhouse.cli('task', 'get', taskID).status !== 'In Progress' &&
      playhouse.cli('conversation', 'history', taskID, '--limit', '1').earlierMessageCount === before
  }
  await expect.poll(settled, { timeout: 60_000, intervals: [0] }).toBe(true)
  const key = taskID.toUpperCase()
  const [[segment]] = conversationRows(playhouse, `SELECT segment_id FROM conversation_turns WHERE task_id = '${key}' LIMIT 1`)
  const quote = (text: string) => `'${text.replaceAll("'", "''")}'`
  const statements = ['conversation_turns', 'conversation_messages', 'conversation_activities'].map(table => `DELETE FROM ${table} WHERE task_id = '${key}';`)
  for (let index = 1; index <= TURNS; index++) {
    const turn = `turn_bench_${index}`
    statements.push(`INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES ('${key}', '${turn}', ${quote(segment!)}, ${index});`)
    const messages = [
      { id: `item_bench_user_${index}`, role: 'user', text: `Question ${index}: how should the transcript page this history?` },
      { id: `item_bench_assistant_${index}`, role: 'assistant', text: reply(index), phase: 'final_answer' }
    ]
    messages.forEach((message, position) => {
      const payload = JSON.stringify({ ...message, turnID: turn, imageDataURLs: [], provider: 'claude', modelID: 'sonnet' })
      statements.push(`INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES ('${key}', '${turn}', '${message.id}', ${position}, ${quote(payload)});`)
    })
  }
  conversationExecute(playhouse, statements.join('\n'))
  const total = TURNS * 2
  expect(playhouse.cli('conversation', 'history', taskID, '--limit', '1').earlierMessageCount).toBe(total - 1)

  const frames = () => page.evaluate(() => new Promise<number>(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  async function open(): Promise<number> {
    const started = await page.evaluate(() => performance.now())
    await openTask(page, 'Long history benchmark')
    await page.waitForFunction(() => document.querySelector('[data-testid="conversation-scroll-view"] .row') !== null, undefined, { timeout: 30_000 })
    await expect.poll(() => scrollValue(page)).toMatch(new RegExp(` of ${total} messages$`))
    return (await frames()) - started
  }
  const cold = await open()
  await attachScreenshot(page, BENCH, 'long-history-opens-on-the-latest-turn')
  await returnToBoard(page)
  const warm = await open()

  // Page in the whole history as a reader scrolling up would (each top approach reads 80 earlier).
  const paging = await page.evaluate(async total => {
    const pane = document.querySelector<HTMLElement>('[data-testid="conversation-scroll-view"]')!
    const started = performance.now()
    while (!(pane.dataset.accessibilityValue ?? '').startsWith(`Showing latest ${total} `) && performance.now() - started < 120_000) {
      pane.scrollTop = 0
      await new Promise(resolve => requestAnimationFrame(resolve))
    }
    return performance.now() - started
  }, total)
  expect(await scrollValue(page), 'Every page is loaded.').toMatch(new RegExp(`^Showing latest ${total} `))

  // The POC's sweep: from the bottom to the top over 600 frames, then 120 endpoint jumps.
  await app.evaluate(({ contentTracing }) => contentTracing.startRecording({
    included_categories: ['devtools.timeline', 'toplevel', 'blink.user_timing', 'v8', 'cc', 'gpu']
  }))
  const sweep = await page.evaluate(async () => {
    const pane = document.querySelector<HTMLElement>('[data-testid="conversation-scroll-view"]')!
    const frame = () => new Promise<number>(resolve => requestAnimationFrame(resolve))
    pane.scrollTop = pane.scrollHeight
    for (let settle = 0; settle < 30; settle++) await frame()
    let last = await frame(), gaps = 0, peak = 0, travel = 0, previous = pane.scrollTop
    performance.mark('sweepStart')
    const startTop = previous, startBottom = pane.scrollHeight - pane.clientHeight
    let sweepEnd = 0, missedJumps = 0
    const startedAt = last
    const times: number[] = []
    const channel = new MessageChannel()
    const stalls: { step: number; at: number; ms: number; offset: number; mounted: number }[] = []
    // The first few gaps, for diagnosis: where, and between which rows.
    const gapSamples: { step: number; fraction: number; above?: number; below?: number; space?: number }[] = []
    for (let step = 1; step <= 720; step++) {
      const bottom = pane.scrollHeight - pane.clientHeight
      pane.scrollTop = step <= 600 ? bottom * (1 - step / 600) : step % 2 ? bottom : 0
      const now = await frame()
      travel += Math.abs(pane.scrollTop - previous)
      previous = pane.scrollTop
      times.push(now - last)
      last = now
      // Sample the frame as painted: rows that mount during a scroll are measured by their
      // ResizeObserver after layout, so wait for the task after the frame (as the POC's rows,
      // measured up front, needed no such wait).
      await new Promise<void>(resolve => { channel.port1.onmessage = () => resolve(); channel.port2.postMessage(0) })

      if (step === 600) sweepEnd = pane.scrollTop
      if (step > 600 && Math.abs(pane.scrollTop - (step % 2 ? pane.scrollHeight - pane.clientHeight : 0)) > 1) missedJumps++

      // A gap is blank space where a row is missing: not on a mounted row, nor in the layout's
      // 16px spacing between two of them, nor in the column's padding at either end.
      const box = pane.getBoundingClientRect()
      const mounted = [...pane.querySelectorAll<HTMLElement>('.column > .row')]
      peak = Math.max(peak, mounted.length)
      if (times[step - 1] >= 50) stalls.push({ step, at: now - startedAt, ms: times[step - 1], offset: previous, mounted: mounted.length })
      const rows = mounted.map(row => ({ rect: row.getBoundingClientRect(), index: Number(row.dataset.index) })).sort((a, b) => a.rect.top - b.rect.top)
      const lastIndex = Number(pane.querySelector<HTMLElement>('.column')?.dataset.count) - 1
      for (const fraction of [0.02, 0.5, 0.98]) {
        const y = box.top + pane.clientHeight * fraction
        if (rows.some(({ rect }) => rect.top <= y && y <= rect.bottom)) continue
        const above = rows.filter(({ rect }) => rect.bottom < y).at(-1), below = rows.find(({ rect }) => rect.top > y)
        // Above the first row or below the last (the column's padding and the newest turn's filler).
        const covered = above && below ? below.rect.top - above.rect.bottom <= 18
          : !above ? below?.index === 0 : above.index === lastIndex
        if (covered) continue
        gaps++
        if (gapSamples.length < 12) gapSamples.push({ step, fraction, above: above?.index, below: below?.index,
          space: above && below ? Math.round(below.rect.top - above.rect.bottom) : undefined })
      }
    }
    const summary = (t: number[]) => {
      const sorted = [...t].sort((a, b) => a - b)
      return { fps: 1000 * t.length / t.reduce((a, b) => a + b, 0), p95: sorted[Math.floor(t.length * 0.95)], worst: sorted.at(-1) }
    }
    channel.port1.close()
    channel.port2.close()
    return { startTop, startBottom, sweepEnd, missedJumps, stalls, sweep: summary(times.slice(0, 600)), endpoints: summary(times.slice(600)), gaps, gapSamples, samples: 720 * 3, peak, travel, extent: pane.scrollHeight }
  })
  await app.evaluate(({ contentTracing }, path) => contentTracing.stopRecording(path), join(captureDirectory(BENCH), 'frames.pftrace'))
  const metrics = await app.evaluate(({ app }) => app.getAppMetrics().map(metric => ({ type: metric.type, workingSetKB: metric.memory.workingSetSize })))
  const mib = (kb: number) => Math.round(kb / 1024)
  const result = {
    messages: total, coldOpenMs: Math.round(cold), warmOpenMs: Math.round(warm), pageInAllMs: Math.round(paging), ...sweep,
    rendererMiB: mib(metrics.filter(metric => metric.type === 'Tab').reduce((sum, metric) => sum + metric.workingSetKB, 0)),
    summedMiB: mib(metrics.reduce((sum, metric) => sum + metric.workingSetKB, 0))
  }
  console.log(`BENCH ${JSON.stringify(result)}`)
  writeFileSync(join(captureDirectory(BENCH), 'benchmark.json'), JSON.stringify(result, null, 2))
  await attachScreenshot(page, BENCH, 'long-history-after-the-sweep')
  expect(result.gaps, 'No sampled point of the viewport is left without a row.').toBe(0)
  await expect(scrollView(page)).toBeVisible()
  expect(result.startBottom).toBeGreaterThan(100_000)
  expect(Math.abs(result.startBottom - result.startTop)).toBeLessThanOrEqual(1)
  expect(result.sweepEnd).toBeLessThanOrEqual(1)
  expect(result.missedJumps).toBe(0)
  expect(result.sweep.worst, JSON.stringify(result.stalls)).toBeLessThan(100)
  expect(result.endpoints.worst, JSON.stringify(result.stalls)).toBeLessThan(100)
})
