<!--
  DatePicker (AtomDatePicker): AppKit's compact date field (datePickerStyle .field) in the en_US
  format "1/ 1/2026, 10:00 AM": `components` "dateTime" (the default), "date" or "time", in local
  time. Each part (month, day, year, hour, minute, AM/PM) is a spin button: click or Tab to it,
  then the Up and Down arrows step it and typed digits set it; Left and Right move between parts.
  It is controlled: `date` (seconds since 1970) is what it shows and each edit raises onChange
  with the new date in seconds, never earlier than `min`.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
  import type { PluginNode } from './types'

  type Part = 'month' | 'day' | 'year' | 'hour' | 'minute' | 'period'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const seconds = $derived(typeof prop.date === 'number' ? prop.date : 0)
  const date = $derived(new Date(seconds * 1000))
  const components = $derived(prop.components === 'date' || prop.components === 'time' ? prop.components : 'dateTime')
  const FIGURE = '\u2007'
  let calendar: HTMLDivElement
  let month = $state(new Date())
  $effect(() => { month = new Date(date.getFullYear(), date.getMonth(), 1) })
  const days = $derived(new Date(month.getFullYear(), month.getMonth() + 1, 0).getDate())
  function showCalendar(field: HTMLElement) {
    if (components === 'time') return
    month = new Date(date.getFullYear(), date.getMonth(), 1)
    const box = field.getBoundingClientRect()
    calendar.style.left = Math.max(4, Math.min(box.left, innerWidth - 200)) + 'px'
    calendar.style.top = (box.bottom + 220 < innerHeight ? box.bottom + 5 : Math.max(0, box.top - 220)) + 'px'
    if (!calendar.matches(':popover-open')) calendar.showPopover()
  }
  function candidate(day: number) {
    const next = new Date(date)
    next.setFullYear(month.getFullYear(), month.getMonth(), day)
    return next
  }
  let typed = ''
  let typedPart: Part | undefined
  let typedAt = 0

  const value = (part: Part, at: Date): string => {
    switch (part) {
      case 'month': return String(at.getMonth() + 1).padStart(2, FIGURE)
      case 'day': return String(at.getDate()).padStart(2, FIGURE)
      case 'year': return String(at.getFullYear())
      case 'hour': return String(at.getHours() % 12 || 12)
      case 'minute': return String(at.getMinutes()).padStart(2, '0')
      case 'period': return at.getHours() < 12 ? 'AM' : 'PM'
    }
  }

  /** The field's parts and the literal text after each, as en_US formats a short date and time. */
  const layout = $derived.by((): [Part, string][] => {
    const day: [Part, string][] = [['month', '/'], ['day', '/'], ['year', '']]
    const time: [Part, string][] = [['hour', ':'], ['minute', '\u202f'], ['period', '']]
    if (components === 'date') return day
    if (components === 'time') return time
    return [['month', '/'], ['day', '/'], ['year', ', '], ...time]
  })

  const labels: Record<Part, string> = { month: 'Month', day: 'Day', year: 'Year', hour: 'Hour', minute: 'Minute', period: 'AM/PM' }
  const ranges: Record<Part, [number, number]> = { month: [1, 12], day: [1, 31], year: [1, 9999], hour: [1, 12], minute: [0, 59], period: [0, 1] }

  function numeric(part: Part, at: Date): number {
    switch (part) {
      case 'month': return at.getMonth() + 1
      case 'day': return at.getDate()
      case 'year': return at.getFullYear()
      case 'hour': return at.getHours() % 12 || 12
      case 'minute': return at.getMinutes()
      case 'period': return at.getHours() < 12 ? 0 : 1
    }
  }

  /** The date with `part` set to `next` (wrapping within its range), as the field's arrows step it. */
  function withPart(part: Part, next: number): Date {
    const [low, high] = ranges[part]
    const span = high - low + 1
    const wrapped = part === 'year' ? Math.min(high, Math.max(low, next)) : ((next - low) % span + span) % span + low
    const out = new Date(date)
    switch (part) {
      case 'month': {
        const day = out.getDate()
        out.setDate(1); out.setMonth(wrapped - 1)
        out.setDate(Math.min(day, new Date(out.getFullYear(), wrapped, 0).getDate()))
        break
      }
      case 'day': out.setDate(Math.min(wrapped, new Date(out.getFullYear(), out.getMonth() + 1, 0).getDate())); break
      case 'year': out.setFullYear(wrapped); break
      case 'hour': out.setHours((wrapped % 12) + (out.getHours() >= 12 ? 12 : 0)); break
      case 'minute': out.setMinutes(wrapped); break
      case 'period': out.setHours((out.getHours() + 12) % 24); break
    }
    return out
  }

  function commit(next: Date) {
    let value = Math.floor(next.getTime() / 1000)
    if (typeof prop.min === 'number' && value < prop.min) value = prop.min
    if (value === seconds || !node.events?.includes('onChange')) return
    dispatch(node, 'onChange', String(value))
  }

  function keydown(event: KeyboardEvent, part: Part) {
    const target = event.currentTarget as HTMLElement
    if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
      event.preventDefault()
      commit(withPart(part, numeric(part, date) + (event.key === 'ArrowUp' ? 1 : -1)))
    } else if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
      event.preventDefault()
      const parts = [...target.parentElement!.querySelectorAll<HTMLElement>('[role=spinbutton]')]
      parts[parts.indexOf(target) + (event.key === 'ArrowLeft' ? -1 : 1)]?.focus()
    } else if (part === 'period' && /^[ap]$/i.test(event.key)) {
      event.preventDefault()
      if ((event.key.toLowerCase() === 'a') !== (date.getHours() < 12)) commit(withPart('period', 0))
    } else if (/^\d$/.test(event.key)) {
      event.preventDefault()
      const now = Date.now()
      typed = typedPart === part && now - typedAt < 1000 ? typed + event.key : event.key
      typedPart = part
      typedAt = now
      const [low, high] = ranges[part]
      const number = Number(typed)
      if (number >= low && number <= high) commit(withPart(part, part === 'hour' && date.getHours() >= 12 ? number : number))
      if (typed.length >= String(high).length) typed = ''
    }
  }
</script>

<div class="ph-atom date-picker" data-atom="DatePicker" role="group" {...accessibility(prop)}
  style={css(frameStyle(prop, { axis }))}>
  {#each layout as [part, literal] (part)}
    <span class="part" role="spinbutton" tabindex="0" aria-label={labels[part]} aria-valuenow={numeric(part, date)}
      aria-valuemin={ranges[part][0]} aria-valuemax={ranges[part][1]} aria-valuetext={value(part, date)}
      onclick={event => showCalendar(event.currentTarget.parentElement!)}
      onkeydown={event => keydown(event, part)}>{value(part, date)}</span>{#if literal}<span class="literal">{literal}</span>{/if}
  {/each}
  <div popover="auto" class="calendar" bind:this={calendar} role="group" aria-label="Calendar">
    <button aria-label="Previous month" onclick={() => month = candidate(0)}>‹</button>
    <strong>{month.toLocaleDateString('en-US', { month: 'long', year: 'numeric' })}</strong>
    <button aria-label="Next month" onclick={() => month = candidate(days + 1)}>›</button>
    {#each 'SMTWTFS'.split('') as label}<span>{label}</span>{/each}
    {#each Array(new Date(month.getFullYear(), month.getMonth(), 1).getDay()) as _}<span></span>{/each}
    {#each Array(days) as _, index}
      {@const next = candidate(index + 1)}
      <button aria-pressed={next.toDateString() === date.toDateString()}
        disabled={typeof prop.min === 'number' && candidate(index + 2).setHours(0,0,0,0) <= prop.min * 1000}
        onclick={() => { commit(next); calendar.hidePopover() }}>{index + 1}</button>
    {/each}
  </div>
  <AtomOutline atom="DatePicker" />
</div>

<style>
  .date-picker {
    display: inline-flex; align-items: center; flex-shrink: 0; box-sizing: border-box; height: 21px; padding: 0 4px 2px 2px; border-radius: 6px;
    background: light-dark(#ffffff, rgb(255 255 255 / 0.09)); box-shadow: 0 0 0 1px light-dark(rgb(0 0 0 / 0.045), rgb(255 255 255 / 0.045));
    color: var(--ph-color-primary); font-size: 13px; line-height: 16px; font-variant-numeric: tabular-nums; white-space: pre; cursor: default;
    user-select: none; -webkit-user-select: none;
  }
  .calendar { position: fixed; inset: auto; margin: 0; padding: 9px; border: 1px solid var(--ph-color-separator);
    border-radius: 12px; box-shadow: 0 6px 22px #0003; background: var(--ph-color-window); color: var(--ph-color-primary);
    grid-template-columns: repeat(7, 25px); grid-auto-rows: 24px; text-align: center; align-items: center; font-size: 12px; }
  .calendar:popover-open { display: grid; }
  .calendar strong { grid-column: span 5; }
  .calendar button { border: none; border-radius: 50%; background: transparent; color: inherit; height: 24px; padding: 0; }
  .calendar button:disabled { opacity: .35; }
  .calendar button:hover { background: var(--ph-control-fill); }
  .calendar button[aria-pressed=true] { background: var(--ph-control-accent); color: white; }
  .part { border-radius: 3px; outline: none; }
  .part:focus { background: var(--ph-control-accent); color: #ffffff; }
</style>
