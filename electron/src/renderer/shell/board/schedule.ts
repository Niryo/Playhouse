/**
 * Schedules as the native app words and edits them: ScheduleFormatting.relativeTime (a card's
 * clock badge, a Scheduled Tasks row), TaskRecurrence (summary, next run) and ComposerSchedule
 * (what the composer's schedule hint holds before Send or Done saves it).
 */
import type { Recurrence, ScheduleRequest, Task } from '../../../api'

const timeFormat = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const dayFormat = new Intl.DateTimeFormat(undefined, { weekday: 'short', day: 'numeric', month: 'short' })
const sameDay = (a: Date, b: Date) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate()

/** "Today 15:00", "Tomorrow 09:00", or "Mon, Nov 9, 09:00". */
export function relativeTime(date: Date, now = new Date()): string {
  const time = timeFormat.format(date)
  if (sameDay(date, now)) return `Today ${time}`
  const tomorrow = new Date(now)
  tomorrow.setDate(now.getDate() + 1)
  if (sameDay(date, tomorrow)) return `Tomorrow ${time}`
  return `${dayFormat.format(date)}, ${time}`
}

const pad = (value: number) => String(value).padStart(2, '0')
export const weekdayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
export const presetLabels: Record<Recurrence['preset'], string> = { hourly: 'Every hour', daily: 'Every day', weekdays: 'Weekdays', weekly: 'Weekly' }

/** TaskRecurrence.summary: "Every day at 09:00", "Fridays at 17:15". */
export function recurrenceSummary(recurrence: Recurrence): string {
  const time = `${pad(recurrence.hour)}:${pad(recurrence.minute)}`
  switch (recurrence.preset) {
    case 'hourly': return `Every hour at :${pad(recurrence.minute)}`
    case 'daily': return `Every day at ${time}`
    case 'weekdays': return `Weekdays at ${time}`
    case 'weekly': return `${weekdayNames[Math.max(1, Math.min(7, recurrence.weekday ?? 2)) - 1]}s at ${time}`
  }
}

/** TaskRecurrence.nextOccurrence: the first run strictly after `after`. */
export function nextOccurrence(recurrence: Recurrence, after: Date): Date {
  const candidate = new Date(after)
  candidate.setSeconds(0, 0)
  if (recurrence.preset === 'hourly') {
    candidate.setMinutes(recurrence.minute)
    while (candidate <= after) candidate.setHours(candidate.getHours() + 1)
    return candidate
  }
  candidate.setHours(recurrence.hour, recurrence.minute)
  const allowed = (day: Date) => recurrence.preset === 'daily' ? true
    : recurrence.preset === 'weekdays' ? day.getDay() >= 1 && day.getDay() <= 5
      : day.getDay() === (recurrence.weekday ?? 2) - 1
  for (let step = 0; step < 15; step++) {
    if (candidate > after && allowed(candidate)) return candidate
    candidate.setDate(candidate.getDate() + 1)
    candidate.setHours(recurrence.hour, recurrence.minute)
  }
  return new Date(after.getTime() + 3_600_000)
}

/** Titles that are placeholders, which a recurring schedule doesn't take as its title. */
const placeholderTitles = new Set(['Untitled task', 'Generating title…'])

/** ComposerSchedule: the schedule the hint holds. Times are local; `time` is a recurring run's HH:MM. */
export type ComposerSchedule = {
  kind: 'once' | 'recurring'
  fireAt: Date
  title: string
  preset: Recurrence['preset']
  hour: number
  minute: number
  weekday: number
}

/** The next full hour at least five minutes away, so the default can't pass while the hint is open. */
export function nextFullHour(now = new Date()): Date {
  const date = new Date(now.getTime() + 300_000)
  if (date.getMinutes() !== 0 || date.getSeconds() !== 0 || date.getMilliseconds() !== 0) {
    date.setMinutes(0, 0, 0)
    date.setHours(date.getHours() + 1)
  }
  return date
}

/** The hint's default for a task without a saved schedule; recurring starts with the task's own title. */
export function newSchedule(kind: 'once' | 'recurring', taskTitle: string): ComposerSchedule {
  return select({ kind: 'once', fireAt: nextFullHour(), title: '', preset: 'daily', hour: 9, minute: 0, weekday: 2 }, kind, taskTitle)
}

export function select(schedule: ComposerSchedule, kind: 'once' | 'recurring', taskTitle: string): ComposerSchedule {
  const title = kind === 'recurring' && !schedule.title && !placeholderTitles.has(taskTitle) ? taskTitle : schedule.title
  return { ...schedule, kind, title }
}

/** ComposerSchedule(task:): the hint's state for a task's saved schedule. */
export function savedSchedule(task: Task): ComposerSchedule | undefined {
  const saved = task.schedule
  if (!saved) return undefined
  const base = newSchedule(saved.kind, task.title)
  if (saved.kind === 'once') return { ...base, fireAt: saved.scheduledAt ? new Date(saved.scheduledAt) : nextFullHour() }
  const recurrence = saved.recurrence
  return recurrence ? { ...base, title: task.title, preset: recurrence.preset, hour: recurrence.hour, minute: recurrence.minute, weekday: recurrence.weekday ?? 2 } : { ...base, title: task.title }
}

export const recurrence = (schedule: ComposerSchedule): Recurrence => ({
  preset: schedule.preset, hour: schedule.hour, minute: schedule.minute, weekday: schedule.preset === 'weekly' ? schedule.weekday : undefined
})

/** ComposerSchedule.validationMessage. */
export function validationMessage(schedule: ComposerSchedule, now = new Date()): string | undefined {
  if (schedule.kind === 'once') return schedule.fireAt > now ? undefined : 'Choose a time in the future.'
  return schedule.title.trim() ? undefined : 'Give the recurring task a title.'
}

/** ComposerSchedule.summary: "Runs Today 15:00", or "Every day at 09:00 · next Tomorrow 09:00". */
export function summary(schedule: ComposerSchedule, now = new Date()): string {
  if (schedule.kind === 'once') return `Runs ${relativeTime(schedule.fireAt, now)}`
  const rule = recurrence(schedule)
  return `${recurrenceSummary(rule)} · next ${relativeTime(nextOccurrence(rule, now), now)}`
}

/** What `schedule set` saves for the hint's schedule; without a prompt it moves the saved one. */
export function scheduleRequest(schedule: ComposerSchedule, prompt?: string): ScheduleRequest {
  if (schedule.kind === 'once') return { kind: 'once', at: schedule.fireAt.toISOString(), prompt }
  return {
    kind: 'recurring', title: schedule.title.trim(), repeat: schedule.preset, time: `${pad(schedule.hour)}:${pad(schedule.minute)}`,
    minute: schedule.minute, weekday: schedule.preset === 'weekly' ? schedule.weekday : undefined, prompt
  }
}

/** ScheduledTasksPlugin.displayTitle: the title, or the prompt's first line while it is a placeholder. */
export function displayTitle(task: Task): string {
  const prompt = task.schedule?.prompt?.trim()
  return placeholderTitles.has(task.title) && prompt ? prompt.split('\n')[0] : task.title
}

/** ScheduledTasksPlugin.summary: the rule, and Paused or the next run; a one-time run's time. */
export function rowSummary(task: Task, paused: boolean, now = new Date()): string {
  const saved = task.schedule
  if (!saved) return ''
  if (saved.kind === 'recurring') {
    if (paused) return `${saved.summary} · Paused`
    return saved.scheduledAt ? `${saved.summary} · Next ${relativeTime(new Date(saved.scheduledAt), now)}` : saved.summary
  }
  return saved.scheduledAt ? relativeTime(new Date(saved.scheduledAt), now) : ''
}
