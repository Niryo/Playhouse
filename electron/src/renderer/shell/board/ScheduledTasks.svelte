<!--
  The board sidebar's Scheduled Tasks entry and its popover (PluginEntryButton and the built-in
  ScheduledTasksPlugin), from the same atoms: a 400 × 460 popover beside the button listing every
  scheduled task (schedule list), recurring then one-time, soonest first. A row opens its task,
  which closes the popover; a recurring row's switch pauses or resumes it, shown at once while the
  save is under way; its menu runs it now, opens its last run or deletes it after a confirmation
  asked inside the popover. New Task opens a new task with the schedule hint open on Recurring.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import type { PluginNode } from '../../atoms/types'
  import Alert, { type AlertModel } from '../Alert.svelte'
  import type { Navigation } from '../navigation.svelte'
  import { TreeBuilder } from './model'
  import { displayTitle, rowSummary } from './schedule'

  let { nav, shown, toggle, newTask }: {
    nav: Navigation; shown: boolean; toggle: (shown: boolean) => void; newTask: () => void
  } = $props()

  let tasks: Task[] | undefined = $state()
  let error: string | undefined = $state()
  let running = $state(new Set<string>())
  let pendingPause = $state(new Map<string, boolean>())
  let confirm: AlertModel | undefined = $state()

  async function load() {
    try {
      tasks = await window.playhouse.scheduledTasks()
    } catch (failure) {
      error = `Couldn't read the scheduled tasks: ${failure instanceof Error ? failure.message : String(failure)}`
    }
  }
  // The popover reads the schedules as it opens and again on every store change while it shows.
  $effect(() => { if (shown) void load() })
  // And, as it opens, whether macOS waits for the user to allow the scheduler's login item.
  let needsLoginItemsApproval = $state(false)
  $effect(() => {
    if (shown) void window.playhouse.schedulerAgent().then(agent => { needsLoginItemsApproval = agent.needsLoginItemsApproval }, () => {})
  })
  onMount(() => window.playhouse.onChange(() => { if (shown) void load() }))

  async function perform(operation: () => Promise<{ ok: boolean; message?: string } | void>) {
    error = undefined
    const result = await operation()
    if (result && !result.ok) error = result.message
    await load()
  }

  /** The popover closes for the task, as `ui.openTask` closes it. */
  function open(taskID: string) {
    toggle(false)
    nav.openTask(taskID)
  }

  /** Saves one pause intent at a time, so a slow pause can't finish after a newer resume. */
  async function setPaused(task: Task, paused: boolean) {
    const saving = pendingPause.has(task.id)
    pendingPause = new Map(pendingPause).set(task.id, paused)
    if (saving) return
    error = undefined
    try {
      for (;;) {
        const requested = pendingPause.get(task.id)!
        const result = await window.playhouse.organize({ op: requested ? 'schedule.pause' : 'schedule.resume', taskID: task.id })
        if (!result.ok) error = result.message
        if (pendingPause.get(task.id) === requested) break
      }
      await load()
    } finally {
      const next = new Map(pendingPause)
      next.delete(task.id)
      pendingPause = next
    }
  }

  function runNow(task: Task) {
    running = new Set([...running, task.id])
    void perform(() => window.playhouse.organize({ op: 'schedule.run-now', taskID: task.id }))
      .finally(() => { running = new Set([...running].filter(id => id !== task.id)) })
  }

  function remove(task: Task) {
    confirm = {
      title: `Delete ${task.title}?`,
      message: task.schedule?.kind === 'recurring' ? 'Runs that already started stay on the board.' : 'The task is removed from the board.',
      buttons: [
        { title: 'Delete', role: 'destructive', testID: 'plugin-confirm-button', help: 'Delete', action: () => void perform(() => window.playhouse.deleteTask(task.id)) },
        { title: 'Cancel', role: 'cancel', testID: 'plugin-confirm-cancel', help: 'Cancel' }
      ]
    }
  }

  function row(b: TreeBuilder, task: Task): PluginNode {
    const id = task.id
    const recurring = task.schedule?.kind === 'recurring'
    const paused = pendingPause.get(id) ?? task.schedule?.paused === true
    const children: PluginNode[] = [
      b.node('PressArea', { spacing: 4, pointer: true, testID: `scheduled-task-open-${id}`, help: 'Edit this scheduled task', fillWidth: true }, [
        b.node('Text', { text: displayTitle(task), size: 13, weight: 'semibold', color: paused ? 'secondary' : 'primary', lineLimit: 1, testID: `scheduled-task-title-${id}`, fillWidth: true }),
        b.node('Text', { text: rowSummary(task, paused), size: 12, color: 'secondary', lineLimit: 1, testID: `scheduled-task-summary-${id}` }),
        ...(task.repositories.length ? [b.node('Text', { text: task.repositories.join(' · '), size: 10, color: 'tertiary', lineLimit: 1 })] : [])
      ], event => { if (event === 'onPress' || event === 'onLongPress') open(id) }, ['onPress', 'onLongPress'])
    ]
    if (recurring) {
      children.push(b.node('Toggle', { isOn: !paused, size: 'mini', testID: `scheduled-task-active-${id}`, label: `${task.title} active`, help: paused ? 'Resume this schedule' : 'Pause this schedule' },
        [], event => { if (event === 'onToggle') void setPaused(task, !paused) }, ['onToggle']))
    }
    const lastRun = task.schedule?.lastRunTaskID
    children.push(b.node('Menu', {
      icon: 'ellipsis', testID: `scheduled-task-actions-${id}`, label: 'More actions', help: 'More actions', width: 22, height: 22,
      items: [
        [{ id: 'run-now', title: 'Run Now', help: 'Start a run now', testID: `scheduled-task-run-now-${id}`, disabled: running.has(id) },
          ...(lastRun ? [{ id: 'last-run', title: 'Open Last Run', help: 'Open the task the last run created', testID: `scheduled-task-last-run-${id}` }] : [])],
        [{ id: 'delete', title: 'Delete…', destructive: true, help: 'Delete this scheduled task', testID: `scheduled-task-delete-${id}` }]
      ]
    }, [], (event, value) => {
      if (event !== 'onMenu') return
      if (value === 'run-now') runNow(task)
      else if (value === 'last-run' && lastRun) open(lastRun)
      else if (value === 'delete') remove(task)
    }, ['onMenu']))
    return b.node('Panel', { fill: 'panel', fillOpacity: 1, cornerRadius: 10, testID: `scheduled-task-row-${id}`, padding: 0, paddingX: 12, paddingY: 9, fillWidth: true }, [
      b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true }, children)
    ])
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const list = tasks ?? []
    const add = (props: Record<string, unknown>) => b.node('Button', { ...props, help: 'Write a task and choose when it runs' },
      [b.node('Label', { text: 'New Task', icon: 'plus' })], event => { if (event === 'onPress') newTask() }, ['onPress'])
    const content: PluginNode[] = [
      b.node('Stack', { axis: 'h', spacing: 8, paddingX: 16, paddingY: 12 }, [
        b.node('Label', { text: 'Scheduled Tasks', icon: 'clock', size: 15, weight: 'semibold', testID: 'scheduled-tasks-title' }),
        b.node('Spacer'),
        add({ style: 'automatic', controlSize: 'small', testID: 'scheduled-new-task-button' })
      ]),
      b.node('Divider')
    ]
    if (error) content.push(b.node('Text', { text: error, size: 12, color: 'red', testID: 'scheduled-tasks-error', fillWidth: true, paddingX: 16, paddingY: 8 }))
    if (needsLoginItemsApproval) {
      content.push(b.node('Stack', { axis: 'h', spacing: 6, paddingX: 16, paddingTop: 10 }, [
        b.node('Text', { text: "Allow Playhouse in Login Items so scheduled tasks run while it's closed.", size: 10, color: 'secondary' }),
        b.node('Button', { style: 'link', testID: 'scheduled-tasks-login-items-button', help: 'Open Login Items in System Settings' },
          [b.node('Text', { text: 'Open Settings', size: 10 })], event => { if (event === 'onPress') void window.playhouse.openLoginItems() }, ['onPress'])
      ]))
    }
    if (tasks && list.length === 0) {
      content.push(b.node('Stack', { spacing: 6, group: true, testID: 'scheduled-tasks-empty', paddingBottom: 40, fillWidth: true, fillHeight: true, frameAlign: 'center' }, [
        b.node('Stack', { spacing: 6, combine: true }, [
          b.node('Text', { text: 'No scheduled tasks', size: 13, weight: 'semibold' }),
          b.node('Text', { text: 'Write a task, then use the clock beside Send to schedule it.', size: 12, color: 'secondary' })
        ]),
        b.node('Stack', { paddingTop: 8 }, [add({ style: 'automatic', controlSize: 'large', testID: 'scheduled-tasks-empty-new-task-button' })])
      ]))
    } else if (list.length) {
      const section = (title: string, kind: 'recurring' | 'once', testID: string): PluginNode[] => {
        const rows = list.filter(task => task.schedule?.kind === kind)
        return rows.length ? [
          b.node('Stack', { paddingTop: 6 }, [b.node('Text', { text: title.toUpperCase(), size: 10, weight: 'semibold', color: 'secondary', testID })]),
          ...rows.map(task => row(b, task))
        ] : []
      }
      content.push(b.node('Scroll', { spacing: 8, inset: 16, testID: 'scheduled-tasks-list', fillWidth: true, fillHeight: true }, [
        ...section('Recurring', 'recurring', 'scheduled-tasks-recurring'),
        ...section('One-time', 'once', 'scheduled-tasks-one-time')
      ]))
    }
    const entry = b.node('Button', { testID: 'plugin-entry-scheduled-tasks', label: 'Scheduled Tasks', help: 'Scheduled Tasks', fillWidth: true }, [
      b.node('Stack', { align: 'leading', fill: 'accent', fillOpacity: shown ? 0.14 : 0, cornerRadius: 8, fillWidth: true, paddingX: 12, paddingY: 9 }, [
        b.node('Label', { text: 'Scheduled Tasks', icon: 'clock', size: 12, weight: 'medium' })
      ])
    ], event => { if (event === 'onPress') toggle(!shown) }, ['onPress'])
    const surface = b.node('Stack', { spacing: 0, align: 'leading', group: true, testID: 'plugin-surface-scheduled-tasks', width: 400, height: tasks && !list.length ? 420 : 460, frameAlign: 'topLeading' }, content)
    // A click outside or Escape closes it, except while its delete question is open.
    const tree = b.node('Popover', { isPresented: shown, arrowEdge: 'trailing', width: 400, inset: 0, spacing: 0, fillWidth: true }, [entry, surface],
      event => { if (event === 'onDismiss' && !confirm) toggle(false) }, ['onDismiss'])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
{#if confirm}<Alert surfaceID="plugin-surface-scheduled-tasks" alert={confirm} close={() => { confirm = undefined }} />{/if}
