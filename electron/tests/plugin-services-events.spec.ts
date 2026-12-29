import { writeFileSync } from 'node:fs'
import { createServer, type AddressInfo, type Socket } from 'node:net'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import {
  cliResponse, pluginState, pluginTreeText, refocusApp, serviceFocusPluginSource, serviceHeadlessHandlersSource, servicePingPongSource,
  servicePopoverCallsSource, serviceQuietPluginSource, serviceSlowTimerPluginSource, sleep
} from './support/pluginServices'

/**
 * Plugins' background halves (PlayhouseUITests+Cases33): the daemon's plugin services hear app
 * events (app.focus from the window coming back to the front, raised by the main process as the
 * native board raises it), state changes targeted at their plugin, and moves; `plugin service`
 * and `plugin render` run them headlessly. No provider takes part: mcp.call and agent.run are
 * only refused or mocked here.
 */

const CASE = 'test_plugin_service_events_targeting_and_state'
// case-contract: test_plugin_service_events_targeting_and_state | A plugin.json may list "events" (app events from PluginEvent's names, agent.finished included) for a background half next to any presentation, and a headless plugin is valid with only events; an unknown or repeated event, an mcpTools entry that isn't mcp__<server>__<tool>, or a headless plugin with neither commands nor events is reported in its errors. `plugin service --file` runs the script's Playhouse.service.on handlers headlessly in a fresh service runtime per event, where Playhouse.render does nothing: bridge calls are answered, ui calls are refused as unavailable, plugin.services is refused as invalid_argument, mcp.call and agent.run are unavailable unless --mock answers them (also by tool), agent.finished is injected with a fake result whose fields and context reach the handler beside payload, an unknown event is invalid_argument, and the report lists each event's handler count, the bridge calls, the state written and a throwing handler's error (exit 1). In a mounted UI (plugin render) Playhouse.service.on does nothing and mcp.call or agent.run is unavailable unless mocked. In the daemon, app.focus (from the window's activation or plugin event) wakes only the enabled plugins whose manifest lists it, collapsing quick repeats into one trailing run after the cooldown; a plugin's state change is targeted at it, so its own service hears a change made elsewhere while another plugin's service doesn't, and a service never hears its own writes, so a handler that saves on every change doesn't loop; two services that each write the other's state whenever their own changes stop after a bounded chain of events, each running four times for the eight events a chain may reach, instead of waking each other for as long as the daemon lives; the service writes state that the popover shows from its props, and a disabled plugin's service isn't woken by a focus that still reaches an enabled one. The first schedule tick of each minute delivers plugin.timer only to subscribed services. The popover shows two ticks after three calls across two minutes. A service whose previous timer run is still going skips that minute, so its runs never overlap, and hears the next one after it finishes. A timer sent with plugin event reaches the same services, and no domain event subscriber or mounted UI hears it. An enabled plugin that lists the timer counts as scheduled work in schedule agent, enabling or disabling a plugin rechecks the scheduler, and with every such plugin disabled no scheduled work is left.
test('test_plugin_service_events_targeting_and_state', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  writeInstalledPlugin(playhouse, 'bad-events', serviceQuietPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['app.focus', 'app.focus', 'nope'], mcpTools: ['slack_read'] } })
  writeInstalledPlugin(playhouse, 'bare-headless', serviceQuietPluginSource, { placement: 'composerActions', presentation: 'headless' })
  writeInstalledPlugin(playhouse, 'headless-service', serviceQuietPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['task.statusChanged', 'agent.finished'], mcpTools: ['mcp__claude_ai_Slack__slack_read_channel'] } })
  writeInstalledPlugin(playhouse, 'focus-service', serviceFocusPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Focus Service', icon: 'bolt', extra: { events: ['app.focus', 'plugin.stateChanged', 'plugin.timer'] } })
  writeInstalledPlugin(playhouse, 'slow-timer', serviceSlowTimerPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['plugin.timer'] } })
  writeInstalledPlugin(playhouse, 'other-service', serviceQuietPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Other Service', icon: 'moon', extra: { events: ['plugin.stateChanged', 'task.statusChanged'] } })
  writeInstalledPlugin(playhouse, 'focus-control', serviceFocusPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Focus Control', icon: 'bolt.circle', extra: { events: ['app.focus'] } })
  playhouse.env.PLAYHOUSE_E2E_PLUGIN_SERVICE_COOLDOWN_SECONDS = '5'
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const listed = refreshPlugins(playhouse) as Record<string, any>[]
  const plugin = (id: string) => {
    const found = listed.find(candidate => candidate.id === id)
    expect(found, `${id} is listed`).toBeTruthy()
    return found!
  }
  const badErrors: string[] = plugin('bad-events').errors ?? []
  expect(plugin('bad-events').valid).toBe(false)
  expect(badErrors.some(error => error.includes('Unknown event "nope"')) && badErrors.some(error => error.includes('app.focus is listed twice'))
    && badErrors.some(error => error.includes('"slack_read" in "mcpTools"')), JSON.stringify(badErrors)).toBe(true)
  expect((plugin('bare-headless').errors ?? []).some((error: string) => error.includes('an event in "events"'))).toBe(true)
  expect(plugin('headless-service').valid, 'A headless plugin with only events is valid.').toBe(true)
  expect(plugin('headless-service').events).toEqual(['task.statusChanged', 'agent.finished'])

  // Headless runs of a file, with faked provider calls.
  const file = join(playhouse.dataDirectory, 'service-handlers.js')
  writeFileSync(file, serviceHeadlessHandlersSource)
  const finished = 'agent.finished:{"runID":"run-1","status":"done","result":{"title":"Reply to Dana"},"error":null,"context":{"kind":"slack-task","userId":"U7"}}'
  const report = playhouse.cli<Record<string, any>>('plugin', 'service', '--file', file, '--event', 'app.focus', '--event', finished)
  expect(report.errors?.length, JSON.stringify(report)).toBe(0)
  const state = report.state as Record<string, any>
  expect(state.ui, 'A background half has no window.').toBe('unavailable')
  expect(state.mcp, 'mcp.call is faked headlessly.').toBe('unavailable')
  expect(state.run).toBe('unavailable')
  expect(state.internal, 'Only the daemon delivers events to background halves.').toBe('invalid_argument')
  const heardFinish = state.finished as Record<string, any>
  expect(heardFinish.kind).toBe('slack-task')
  expect(heardFinish.same, "The injected result's fields sit beside payload.").toBe(true)
  const mocked = playhouse.cli<Record<string, any>>('plugin', 'service', '--file', file, '--event', 'app.focus',
    '--mock', 'mcp.call:mcp__claude_ai_Slack__slack_read_user_profile={"content":[{"type":"text","text":"Nir"}]}',
    '--mock', 'agent.run={"runID":"run-mocked"}')
  expect(mocked.state?.mcp).toBe('Nir')
  expect(mocked.state?.run).toBe('run-mocked')
  const broken = playhouse.cliFailure('plugin', 'service', '--file', file, '--event', 'task.statusChanged:{"taskID":"t","from":"Backlog","to":"Review"}')
  expect(broken.status).toBe(1)
  const brokenRun = cliResponse(playhouse, ['plugin', 'service', '--file', file, '--event', 'task.statusChanged:{"taskID":"t","from":"Backlog","to":"Review"}'])
  expect((brokenRun.response.result?.errors ?? []).some((error: string) => error.includes('The move handler broke.')), JSON.stringify(brokenRun)).toBe(true)
  const unknown = playhouse.cliFailure('plugin', 'service', '--file', file, '--event', 'app.nope')
  expect(unknown.status).toBe(2)
  expect(unknown.code).toBe('invalid_argument')
  // A mounted UI's provider calls need a mock too, and its service.on does nothing.
  const popover = join(playhouse.dataDirectory, 'popover-calls.js')
  writeFileSync(popover, servicePopoverCallsSource)
  const callResult = (options: string[]) => pluginTreeText(playhouse.cli<{ tree: unknown }>('plugin', 'render', '--file', popover, ...options).tree, 'call-result')
  expect(callResult(['--event', 'call-mcp:onPress', '--event', '@app.focus'])).toBe('mcp unavailable')
  expect(callResult(['--event', 'call-agent:onPress', '--mock', 'agent.run={"runID":"run-ui"}'])).toBe('run run-ui')
  const services = playhouse.cli<{ services: { pluginID: string }[] }>('plugin', 'services').services
  expect(new Set(services.map(service => service.pluginID)), 'Only valid, enabled plugins with events have a background half.')
    .toEqual(new Set(['focus-service', 'other-service', 'focus-control', 'headless-service', 'slow-timer']))

  const focusCount = (id = 'focus-service') => {
    try { return (pluginState(playhouse, id).focused as number | undefined) ?? 0 } catch { return 0 }
  }
  // The launch's own focus may run first; once any trailing run is over, start from a known count.
  await refocusApp(app)
  await expect.poll(() => focusCount(), { timeout: 20_000, message: "The window's focus reaches the service." }).toBeGreaterThanOrEqual(1)
  // A trailing run restarts the cooldown, so wait until the count holds still past one.
  let base = focusCount()
  for (let index = 0; index < 6; index++) {
    await sleep(5_500)
    const now = focusCount()
    if (now === base) break
    base = now
  }
  expect(pluginState(playhouse, 'other-service').focused, "A plugin whose manifest doesn't list app.focus isn't woken by it.").toBeUndefined()
  expect(pluginState(playhouse, 'headless-service').focused).toBeUndefined()
  // Two quick activations: one run at once, one trailing run after the cooldown, no more.
  const focusTimeline = () => playhouse.diagnostics().flatMap(event => {
    const kind = event.event
    if (event.name !== 'app.focus' || !(kind === 'plugin.event.published' || (kind === 'plugin.service.handled' && event.pluginID === 'focus-service'))) return []
    return [`${kind} ${event.timestamp ?? ''}`]
  })
  const publishedCount = () => focusTimeline().filter(entry => entry.startsWith('plugin.event.published')).length
  const publishedBefore = publishedCount()
  const quickRepeatStart = Date.now()
  await refocusApp(app)
  await expect.poll(publishedCount, { timeout: 10_000, message: `The first quick activation publishes app.focus: ${focusTimeline()}` }).toBeGreaterThanOrEqual(publishedBefore + 1)
  await refocusApp(app)
  await expect.poll(publishedCount, { timeout: 10_000, message: `Each quick activation publishes app.focus: ${focusTimeline()}` }).toBeGreaterThanOrEqual(publishedBefore + 2)
  expect(Date.now() - quickRepeatStart, 'Both activations fall within one cooldown, so the second can only run as the trailing run.').toBeLessThan(5_000)
  await expect.poll(() => focusCount(), { timeout: 20_000, message: 'Quick repeats collapse into one trailing run.' }).toBe(base + 2)
  await sleep(6_000)
  expect(focusCount(), 'Two activations in one cooldown run the service twice, not more.').toBe(base + 2)
  // The second run trails the first by the cooldown, rather than running at once.
  const runs = focusTimeline().filter(entry => entry.startsWith('plugin.service.handled'))
    .map(entry => Date.parse(entry.split(' ').pop() ?? '')).filter(time => !Number.isNaN(time)).slice(-2)
  expect(runs.length, `Both runs are in the timeline: ${focusTimeline()}`).toBe(2)
  // Diagnostics timestamps are whole seconds, so a 5 s cooldown reads as at least 4 s.
  expect(runs[1] - runs[0], `Quick repeats run once at once and once after the cooldown: ${focusTimeline()}`).toBeGreaterThanOrEqual(4_000)
  const entry = el('plugin-entry-focus-service')
  await expect(entry, 'The popover plugin has its sidebar button.').toBeVisible({ timeout: 10_000 })
  await entry.click()
  const focused = el('service-focused')
  await expect.poll(async () => (await focused.count()) ? pluginText(focused) : '', { timeout: 10_000, message: "The popover shows the service's state." })
    .toBe(`focused ${focusCount()}`)
  expect(await pluginText(el('service-active')), 'Playhouse.service.on does nothing in the mounted UI.').toBe('service false')
  await attachScreenshot(page, CASE, 'The popover shows the focus count its background half saved')
  // A server that never answers: a request waits until it closes, then later ones fail at once.
  const held = new Set<Socket>()
  const hold = createServer(socket => { held.add(socket); socket.on('error', () => {}) })
  await new Promise<void>(resolve => hold.listen(0, '127.0.0.1', resolve))
  const release = () => { hold.close(); for (const socket of held) socket.destroy() }
  playhouse.cli('plugin', 'state', '--id', 'slow-timer', '--key', 'holdURL', '--value', `"http://127.0.0.1:${(hold.address() as AddressInfo).port}/"`)
  // The open popover shows each timer its background half hears: one per minute.
  const timer = el('service-timer')
  for (const [second, count] of [['00:01', 1], ['00:31', 1], ['01:01', 2]] as const) {
    playhouse.cli('schedule', 'tick', '--now', `2026-01-01T10:${second}Z`)
    await expect.poll(() => pluginText(timer), { timeout: 15_000, message: 'The first tick of each minute runs.' }).toBe(`ticks ${count}`)
    if (second === '00:31') {
      // A second run in this minute would take a moment to show.
      await sleep(1_000)
      expect(await pluginText(timer), 'The same minute runs once.').toBe('ticks 1')
    }
  }
  await sleep(1_000)
  expect(await pluginText(timer)).toBe('ticks 2')
  expect(pluginState(playhouse, 'focus-control').ticks, "A plugin whose manifest doesn't list the timer isn't woken by it.").toBeUndefined()
  await attachScreenshot(page, CASE, 'The service receives one timer event per minute')
  await attachElementScreenshot(el('plugin-surface-focus-service'), CASE, 'The popover counts two timer events after three ticks')
  // The slow service's first run was still going at the second minute, so it skipped that one.
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'plugin.event.dropped' && event.target === 'slow-timer'
    && event.reason === 'previous-timer-running'), { timeout: 15_000, message: 'A timer that arrives during the last run is skipped.' }).toBe(true)
  expect(pluginState(playhouse, 'slow-timer').started).toBe(1)
  expect(pluginState(playhouse, 'slow-timer').finished).toBeUndefined()
  release()
  await expect.poll(() => pluginState(playhouse, 'slow-timer').finished, { timeout: 15_000, message: 'The slow run finishes once.' }).toBe(1)
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'plugin.service.handled' && event.pluginID === 'slow-timer'),
    { timeout: 15_000, message: 'The slow run ends without an error.' }).toBe(true)
  // Sent by hand, the timer reaches the same services, and the open popover's own listener never hears it.
  playhouse.cli('plugin', 'event', 'plugin.timer')
  await expect.poll(() => pluginText(timer), { timeout: 15_000, message: 'The timer sent by hand wakes its services.' }).toBe('ticks 3')
  await expect.poll(() => pluginState(playhouse, 'slow-timer').finished, { timeout: 15_000, message: 'A finished service hears the next timer.' }).toBe(2)
  await sleep(1_000)
  expect(pluginState(playhouse, 'focus-service').mountedTicks, 'The timer is for background halves only.').toBeUndefined()
  // A timer plugin keeps the scheduler's login item wanted, so it also runs with the app closed.
  const hasScheduledWork = () => playhouse.cli<{ hasScheduledWork: boolean }>('schedule', 'agent').hasScheduledWork
  const schedulerRechecks = (command: string) => playhouse.diagnostics().filter(event => event.event === 'scheduler.agent.sync' && event.command === command).length
  playhouse.cli('plugin', 'disable', '--id', 'slow-timer')
  expect(hasScheduledWork(), 'Another enabled plugin still hears the timer.').toBe(true)
  // A state change is targeted at its plugin: its own service hears it and the open popover re-renders.
  playhouse.cli('plugin', 'state', '--id', 'focus-service', '--key', 'note', '--value', '"hello"')
  const heard = el('service-heard')
  await expect.poll(() => pluginText(heard), { timeout: 15_000, message: 'The service heard its own state change.' }).toBe('heard focus-service:note')
  await attachElementScreenshot(el('plugin-surface-focus-service'), CASE, "The service's reaction to its state change reaches the open popover")
  await sleep(1_000)
  expect(pluginState(playhouse, 'focus-service').heard, "A service never hears its own writes, so it doesn't loop.").toEqual(['focus-service:note'])
  expect(pluginState(playhouse, 'other-service').heard, "Another plugin's state change doesn't wake this service.").toBeUndefined()
  // Two services that keep waking each other stop once their chain of events is long enough.
  for (const pinger of ['ping-service', 'pong-service']) {
    writeInstalledPlugin(playhouse, pinger, servicePingPongSource, { placement: 'composerActions', presentation: 'headless', extra: { events: ['plugin.stateChanged'] } })
  }
  playhouse.cli('plugin', 'state', '--id', 'ping-service', '--key', 'ball', '--value', '0')
  const hits = (id: string) => { try { return pluginState(playhouse, id).hits as number | undefined } catch { return undefined } }
  await expect.poll(() => [hits('ping-service'), hits('pong-service')], { timeout: 30_000, message: 'Each service runs four times in the chain.' }).toEqual([4, 4])
  await sleep(2_000)
  expect([hits('ping-service'), hits('pong-service')], 'The chain ends rather than looping for as long as the daemon lives.').toEqual([4, 4])
  // A move reaches the plugins that list it.
  playhouse.cli('plugin', 'event', 'task.statusChanged', '--payload', '{"taskID":"t-1","from":"Backlog","to":"Review"}')
  await expect.poll(() => pluginState(playhouse, 'other-service').moved, { timeout: 15_000 }).toBe('Review')
  await expect.poll(() => pluginState(playhouse, 'headless-service').moved, { timeout: 15_000 }).toBe('Review')
  expect(pluginState(playhouse, 'other-service').focused, 'Still never woken by focus.').toBeUndefined()
  await page.keyboard.press('Escape')
  // Disabled, its service isn't woken, while the same focus reaches an enabled plugin.
  playhouse.cli('plugin', 'disable', '--id', 'focus-service')
  await expect(entry, 'Disabling the plugin removes its button.').toHaveCount(0, { timeout: 10_000 })
  expect(hasScheduledWork(), 'Disabled plugins need no scheduler.').toBe(false)
  await expect.poll(() => schedulerRechecks('plugin.disable'), { timeout: 10_000, message: 'Disabling a plugin rechecks the scheduler.' }).toBe(2)
  const before = focusCount()
  const control = focusCount('focus-control')
  await sleep(5_500)
  await refocusApp(app)
  await expect.poll(() => focusCount('focus-control'), { timeout: 15_000, message: 'The focus reaches an enabled plugin.' }).toBeGreaterThan(control)
  await sleep(6_000)
  expect(focusCount(), "A disabled plugin's service isn't woken.").toBe(before)
  playhouse.cli('plugin', 'enable', '--id', 'focus-service')
  expect(hasScheduledWork(), 'Enabled again, the timer plugin needs the scheduler.').toBe(true)
  await expect.poll(() => schedulerRechecks('plugin.enable'), { timeout: 10_000, message: 'Enabling a plugin rechecks the scheduler.' }).toBe(1)
})

