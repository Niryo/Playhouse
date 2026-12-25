<!--
  The Done drawer (DoneDropDrawer): a 44 × 168 tab at the board's trailing edge, beside the
  board's scroller lane. At rest only a 5-point sliver of it shows; while a Review, Waiting
  Response or Blocked card is dragged it slides fully open, lights up with the card over it, and
  a drop moves the card to Done. The resting sliver accepts no drop.
-->
<script lang="ts">
  import PHIcon from '../../design/PHIcon.svelte'
  import { accents } from './model'

  let { open, drop }: { open: boolean; drop: (taskID: string) => void } = $props()

  /** The tab's size, its gap to the columns, its margin at the edge and the resting sliver. */
  const tabWidth = 44, tabHeight = 168, trailingMargin = 10, peekWidth = 5
  let active = $state(false)
  $effect(() => { if (!open) active = false })

  function over(event: DragEvent) {
    if (!open) return
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy'
    active = true
  }
  function dropped(event: DragEvent) {
    active = false
    if (!open) return
    event.preventDefault()
    const id = event.dataTransfer?.getData('text/plain') ?? ''
    if (/^[0-9A-Fa-f-]{36}$/.test(id)) drop(id)
  }
</script>

<div class="gutter" style:padding-right="{trailingMargin}px">
  <div class="tab" class:open class:active role="group" data-testid="task-done-drop-target" aria-label="Move task to Done"
    data-accessibility-value={open ? 'Open' : 'Resting'} {...{ 'aria-description': 'Drop a reviewed task here to move it to Done.' }}
    style:--accent={accents.Done} style:width="{tabWidth}px" style:height="{tabHeight}px"
    style:translate={open ? '0' : `${tabWidth + trailingMargin - peekWidth}px 0`}
    ondragenter={over} ondragover={over} ondragleave={() => { active = false }} ondrop={dropped}>
    <span class="check"><PHIcon name="checkmark" size={14} /></span>
    <span class="label">Done</span>
  </div>
</div>

<style>
  /* The gutter clips the resting tab's hidden part. Clip, not hidden: a hidden overflow can still
     scroll, and a drag's autoscroll would slide the resting tab into view. */
  .gutter { position: absolute; top: 0; right: 15px; bottom: 0; display: flex; align-items: center; overflow: clip; padding-left: 10px; pointer-events: none; }
  .tab {
    box-sizing: border-box; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 7px;
    border-radius: 14px; pointer-events: auto; color: var(--accent);
    background: color-mix(in srgb, var(--accent) 45%, transparent);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--accent) 45%, transparent);
    transition: translate 340ms cubic-bezier(0.2, 0.9, 0.3, 1.05), scale 140ms ease-out, background-color 140ms ease-out;
  }
  .tab.open { background: color-mix(in srgb, var(--accent) 12%, transparent); }
  .tab.active { background: var(--accent); color: #ffffff; box-shadow: none; scale: 1.06; }
  .check { display: inline-flex; font-weight: 700; }
  .check, .label { opacity: 0; transition: opacity 140ms ease-out; }
  .open .check, .open .label { opacity: 1; }
  .label { font: 600 10px var(--ph-font-rounded); }
  @media (prefers-reduced-motion: reduce) { .tab { transition: none; } }
</style>
