<!--
  The composer's schedule button and primary control (ComposerView.scheduleButton and primary,
  with TaskConversationView.scheduleHint as the popover's content), from the same atoms. The hint
  picks Once (a date and time) or Recurring (a title, a repeat rule and its time); Done arms Send's
  schedule mode, or on a task that is already scheduled saves the edit at once; Remove turns
  scheduling off and clears a saved schedule. Armed, Send reads "Schedule" and saves the schedule
  with the draft as its message (schedule set), then a task that hadn't started returns to the board
  while an existing conversation keeps its scheduled message in the composer. A task that hasn't
  started reopens armed with its saved schedule; `scheduleHint` opens the hint on Recurring as the
  Scheduled Tasks popover's New Task asks. Sending a message now belongs to the conversation port,
  so Send without a schedule stays disabled here.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { Task } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { TreeBuilder } from './board/model'
  import {
    newSchedule, presetLabels, savedSchedule, scheduleRequest, select, summary, validationMessage, weekdayNames, type ComposerSchedule
  } from './board/schedule'

  let { task, draft, scheduleHint, scheduled, removed, fail }: {
    task: Task; draft: string; scheduleHint?: 'recurring'
    /** Send saved the schedule: `leaves` when the task hadn't started and the view returns to the board. */
    scheduled: (leaves: boolean) => void
    /** Remove cleared a saved schedule; `prompt` is the message it gives back to an empty composer. */
    removed: (prompt: string | undefined) => void
    fail: (message: string) => void
  } = $props()

  const existing = $derived(task.existingConversation)
  // A task that hasn't started reopens armed: read once as the view opens, as the native
  // onChange(of: task.id, initial: true).
  // svelte-ignore state_referenced_locally
  const initial = savedSchedule(task)
  // svelte-ignore state_referenced_locally
  let armed: ComposerSchedule | undefined = $state(task.existingConversation ? undefined : initial)
  let hint: ComposerSchedule = $state(initial ?? newSchedule('once', ''))
  let open = $state(false)
  let saving = $state(false)
  let now = $state(new Date())
  const saved = $derived(savedSchedule(task))

  onMount(() => {
    if (!scheduleHint) return
    hint = armed ?? newSchedule(scheduleHint === 'recurring' && !existing ? 'recurring' : 'once', task.title)
    // Let the composer lay out first, so the hint opens anchored to its button.
    const timer = setTimeout(() => { open = true }, 300)
    return () => clearTimeout(timer)
  })

  function toggle() {
    if (open) { open = false; return }
    hint = armed ?? saved ?? newSchedule('once', task.title)
    now = new Date()
    open = true
  }

  async function done() {
    now = new Date()
    if (validationMessage(hint, now)) return
    open = false
    const schedule = hint
    if (!task.schedule) { armed = schedule; return }
    // Done on a task that is already scheduled saves the edit at once, with the draft as its
    // message; an empty composer only moves the scheduled message.
    if (!existing) armed = schedule
    const prompt = draft.trim() ? draft : undefined
    saving = true
    const result = await window.playhouse.organize({ op: 'schedule.set', taskID: task.id, schedule: scheduleRequest(schedule, prompt) })
    saving = false
    if (!result.ok) fail(result.message)
  }

  async function remove() {
    armed = undefined
    open = false
    if (!task.schedule) return
    saving = true
    const typed = draft.trim() ? draft : undefined
    if (typed) {
      try { await window.playhouse.saveDraft(task.id, draft) } catch { /* Clearing still goes ahead. */ }
    }
    const result = await window.playhouse.organize({ op: 'schedule.clear', taskID: task.id })
    saving = false
    if (!result.ok) { fail(result.message); return }
    const record = typed ? undefined : await window.playhouse.task(task.id)
    removed(record?.savedPrompt || undefined)
  }

  async function send() {
    const schedule = armed
    if (!schedule || saving || !draft.trim()) return
    now = new Date()
    const invalid = validationMessage(schedule, now)
    if (invalid) {
      // The chosen time passed while the composer was open.
      fail(invalid)
      hint = schedule
      open = true
      return
    }
    saving = true
    const result = await window.playhouse.organize({ op: 'schedule.set', taskID: task.id, schedule: scheduleRequest(schedule, draft) })
    saving = false
    if (!result.ok) { fail(result.message); return }
    if (existing) armed = undefined
    scheduled(!existing)
  }

  const local = (seconds: number) => new Date(seconds * 1000)
  const pad = (value: number) => String(value).padStart(2, '0')

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }
    const change = (action: (value: string) => void) => (event: string, value?: string) => { if (event === 'onChange' && value != null) action(value) }
    const on = armed != null || saved != null
    const invalid = validationMessage(hint, now)

    const content = [
      existing
        ? b.node('Text', { text: 'One-time message', weight: 'medium', textStyle: 'caption', testID: 'schedule-one-time-only' })
        : b.node('Segmented', {
          selected: hint.kind, options: [{ value: 'once', label: 'Once' }, { value: 'recurring', label: 'Recurring' }],
          testID: 'schedule-kind-picker', label: 'Schedule', fillWidth: true
        }, [], change(value => { hint = select(hint, value === 'recurring' ? 'recurring' : 'once', task.title) }), ['onChange'])
    ]
    if (hint.kind === 'recurring' && !existing) {
      const time = new Date(now)
      time.setHours(hint.hour, hint.minute, 0, 0)
      content.push(
        b.node('TextField', { text: hint.title, placeholder: 'Title', testID: 'schedule-title-field', fillWidth: true, autoFocus: true }, [],
          (event, value) => {
            if (event === 'onChange') hint = { ...hint, title: value ?? '' }
            else if (event === 'onSubmit') void done()
          }, ['onChange', 'onSubmit']),
        b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true }, [
          b.node('Segmented', {
            style: 'menu', selected: hint.preset, testID: 'schedule-repeat-picker', label: 'Repeat',
            options: (['hourly', 'daily', 'weekdays', 'weekly'] as const).map(value => ({ value, label: presetLabels[value] }))
          }, [], change(value => { hint = { ...hint, preset: value as ComposerSchedule['preset'] } }), ['onChange']),
          ...(hint.preset === 'weekly' ? [b.node('Segmented', {
            style: 'menu', selected: String(hint.weekday), testID: 'schedule-weekday-picker', label: 'Day',
            options: weekdayNames.map((name, index) => ({ value: String(index + 1), label: name }))
          }, [], change(value => { hint = { ...hint, weekday: Number(value) } }), ['onChange'])] : []),
          b.node('Spacer', { minLength: 0 }),
          hint.preset === 'hourly'
            ? b.node('Segmented', {
              style: 'menu', selected: String(hint.minute), testID: 'schedule-minute-picker', label: 'Minute',
              options: [0, 15, 30, 45].map(minute => ({ value: String(minute), label: `:${pad(minute)}` }))
            }, [], change(value => { hint = { ...hint, minute: Number(value) } }), ['onChange'])
            : b.node('DatePicker', { date: time.getTime() / 1000, components: 'time', testID: 'schedule-time-picker', label: 'Time' }, [],
              change(value => { const picked = local(Number(value)); hint = { ...hint, hour: picked.getHours(), minute: picked.getMinutes() } }), ['onChange'])
        ])
      )
    } else {
      content.push(b.node('DatePicker', { date: hint.fireAt.getTime() / 1000, min: now.getTime() / 1000, testID: 'schedule-date-picker', label: 'Run at' }, [],
        change(value => { hint = { ...hint, fireAt: local(Number(value)) }; now = new Date() }), ['onChange']))
    }
    content.push(
      b.node('Text', { text: invalid ?? summary(hint, now), color: invalid ? 'red' : 'secondary', textStyle: 'caption', testID: 'schedule-summary' }),
      b.node('Stack', { axis: 'h', fillWidth: true }, [
        ...(on ? [b.node('Button', {
          style: 'automatic', testID: 'schedule-remove-button',
          help: existing ? 'Cancel the scheduled message; it stays in the composer' : 'Stop scheduling; Send runs the task now'
        }, [b.node('Text', { text: 'Remove' })], press(() => void remove()), ['onPress'])] : []),
        b.node('Spacer'),
        b.node('Button', {
          style: 'prominent', disabled: invalid != null || saving, shortcut: 'default', testID: 'schedule-done-button',
          help: saved ? 'Save this schedule' : 'Use this schedule; Send then schedules the task'
        }, [b.node('Text', { text: 'Done' })], press(() => void done()), ['onPress'])
      ])
    )

    const popover = b.node('Popover', { isPresented: open, arrowEdge: 'top', inset: 0, testID: 'schedule-popover' }, [
      b.node('Button', { testID: 'schedule-task-button', label: 'Schedule', value: on ? 'On' : 'Off', help: on ? 'Change the schedule' : 'Schedule this task' }, [
        b.node('Panel', { fill: 'accent', fillOpacity: on ? 0.14 : 0, cornerRadius: 13, width: 26, height: 26, padding: 0 }, [
          b.node('Icon', { name: on ? 'clock.fill' : 'clock', size: 12, weight: 'medium', color: on ? 'accent' : 'secondary' })
        ])
      ], press(toggle), ['onPress']),
      b.node('Stack', { spacing: 12, align: 'leading', width: 300, paddingX: 18, paddingY: 13, group: true, testID: 'schedule-hint' }, content)
    ], event => { if (event === 'onDismiss') open = false }, ['onDismiss'])

    const blank = !draft.trim()
    const label = existing ? 'Schedule message' : 'Schedule task'
    const primary = armed
      ? b.node('Button', {
        disabled: saving || blank, testID: 'send-message-button', label, value: summary(armed, now), help: `Schedule: ${summary(armed, now)}`
      }, [
        b.node('Panel', { fill: 'accent', fillOpacity: 1, cornerRadius: 15.5, height: 31, padding: 0, paddingX: 12, opacity: saving || blank ? 0.45 : 1 }, [
          b.node('Label', { text: 'Schedule', icon: 'clock', size: 12, weight: 'semibold', color: 'white' })
        ])
      ], press(() => void send()), ['onPress'])
      : b.node('Button', { disabled: true, testID: 'send-message-button', label: 'Send message', help: 'Send message' }, [
        b.node('Panel', { fill: 'accent', fillOpacity: 1, cornerRadius: 15.5, width: 31, height: 31, padding: 0, opacity: 0.45 }, [
          b.node('Icon', { name: 'arrow.up', size: 13, weight: 'semibold', color: 'white' })
        ])
      ])
    return { tree: b.node('Stack', { axis: 'h', spacing: 8 }, [popover, primary]), builder: b }
  })
  setParentAxis('h')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
