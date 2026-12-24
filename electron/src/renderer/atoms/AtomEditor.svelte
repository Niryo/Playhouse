<!--
  Editor (AtomEditor): the composer's multiline message editor, a chromeless 14-point text area
  that grows with its text from 28 points up to twelve lines and then scrolls. It is controlled:
  `text` is what it shows, taken whenever the owner changes it (the reader's own edits echoing
  back leave the caret alone), and each edit raises onChange. Return raises onSubmit (Shift-Return
  adds a line), Command-Return (Ctrl-Return on Linux) onSteerSubmit, and focus changes
  onFocusChange with "true" or "false". `placeholder` shows in 15-point tertiary text while it is
  empty (`placeholderTestID`); `enabled` false disables it; `focused` and `autofocus` give it the
  keyboard and each new `focusRequest` does once with the caret at the end. `inputTestID` and
  `inputLabel` name the text area itself and the common `hint` is its accessibility help.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
  import { isLinux } from './controls/control'
  import { ControlledText } from './controls/controlled.svelte'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()
  const has = (event: string) => node.events?.includes(event) === true

  // svelte-ignore state_referenced_locally
  const text = new ControlledText(typeof node.props?.text === 'string' ? node.props.text : '')
  $effect(() => {
    const owned = typeof prop.text === 'string' ? prop.text : ''
    untrack(() => text.sync(owned))
  })

  let area = $state<HTMLTextAreaElement | undefined>()
  const enabled = $derived(prop.enabled !== false)
  const stretch = $derived(prop.width == null && prop.maxWidth == null && prop.fillWidth !== true
    ? (axis === 'h' ? 'flex:1 1 0;min-width:0' : axis === 'v' ? 'align-self:stretch;width:100000px;max-width:100%' : 'width:100%') : '')
  const rootAttributes = $derived.by(() => {
    const all = accessibility(prop)
    delete all['aria-description']
    return all
  })
  const inputAttributes = $derived({
    ...(typeof prop.inputTestID === 'string' ? { 'data-testid': prop.inputTestID } : {}),
    ...(typeof prop.inputLabel === 'string' ? { 'aria-label': prop.inputLabel } : {}),
    ...(typeof prop.hint === 'string' ? { 'aria-description': prop.hint } : {})
  })

  function edit(event: Event) {
    const value = (event.currentTarget as HTMLTextAreaElement).value
    text.edit(value)
    if (has('onChange')) dispatch(node, 'onChange', value)
  }

  function keydown(event: KeyboardEvent) {
    if (event.isComposing || event.key !== 'Enter') return
    const command = isLinux() ? event.ctrlKey : event.metaKey
    if (command && has('onSteerSubmit')) {
      event.preventDefault()
      dispatch(node, 'onSteerSubmit')
    } else if (!command && !event.shiftKey && !event.altKey && has('onSubmit')) {
      event.preventDefault()
      dispatch(node, 'onSubmit')
    }
  }

  function focusChange(focused: boolean) {
    if (has('onFocusChange') && focused !== (prop.focused === true)) dispatch(node, 'onFocusChange', String(focused))
  }

  function focusAtEnd() {
    if (!area) return
    area.focus()
    const end = area.value.length
    area.setSelectionRange(end, end)
  }

  onMount(() => { if (prop.autofocus === true) void tick().then(focusAtEnd) })
  $effect(() => { if (prop.focused === true && enabled) untrack(() => { if (document.activeElement !== area) void tick().then(focusAtEnd) }) })
  let lastRequest: unknown = untrack(() => prop.focusRequest)
  $effect(() => {
    const request = prop.focusRequest
    if (request == null || request === lastRequest) return
    lastRequest = request
    void tick().then(focusAtEnd)
  })
</script>

<div class="ph-atom editor" class:disabled={!enabled} data-atom="Editor" {...rootAttributes}
  style={css(stretch, frameStyle(prop, { axis }))}>
  <textarea bind:this={area} value={text.value} disabled={!enabled} rows="1" spellcheck="false" {...inputAttributes}
    oninput={edit} onkeydown={keydown} onfocus={() => focusChange(true)} onblur={() => focusChange(false)}></textarea>
  {#if text.value === '' && typeof prop.placeholder === 'string'}
    <span class="placeholder" aria-hidden="true" data-testid={prop.placeholderTestID}>{prop.placeholder}</span>
  {/if}
  <AtomOutline atom="Editor" />
</div>

<style>
  .editor { position: relative; display: flex; min-width: 0; box-sizing: border-box; }
  textarea {
    flex: 1 1 auto; width: 100%; min-width: 0; box-sizing: border-box; margin: 0; padding: 4px 5px; border: none; outline: none;
    background: transparent; color: var(--ph-color-primary); font: 14px var(--ph-font-system); line-height: round(up, 1.193em, 1px);
    resize: none; field-sizing: content; min-height: 28px; max-height: calc(12 * round(up, 1.193em, 1px) + 8px); overflow-y: auto;
    user-select: text; -webkit-user-select: text; caret-color: var(--ph-control-accent);
  }
  textarea:focus-visible { outline: none; }
  .placeholder {
    position: absolute; top: 4px; left: 5px; right: 5px; pointer-events: none; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    color: var(--ph-color-tertiary); font: 15px var(--ph-font-system); line-height: round(up, 1.193em, 1px);
    user-select: none; -webkit-user-select: none;
  }
  .disabled { opacity: 0.5; }
</style>
