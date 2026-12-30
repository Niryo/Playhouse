<!--
  TextField (AtomTextField): AppKit's rounded-border text field, or a borderless one with `style`
  plain. It is controlled: `text` is what it shows and each edit raises onChange with the new
  text, while the caret stays put through the owner's echo. `placeholder` shows while it is empty;
  `secure` hides what is typed; `multiline` wraps and grows down from `minimumLines` to
  `lineLimit` lines (3 by default) and then scrolls; `size` and `design` set its font and
  `controlSize` (small, regular, large) its height. Return raises onSubmit, the Up and Down
  arrows onArrow ("up", "down"; with `horizontalArrows` also "left", "right") and Escape onEscape,
  each only with a handler (otherwise the key does what it usually does). `autoFocus` takes the
  keyboard when it appears and each new `focusRequest` takes it once. Without a `width` it takes
  the width its stack offers, as SwiftUI's text field does.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
    import { ControlledText } from './controls/controlled.svelte'
  import { fontStyle } from '../design/typography'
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

  let input = $state<HTMLInputElement | HTMLTextAreaElement | undefined>()
  const plain = $derived(prop.style === 'plain')
  const multiline = $derived(prop.multiline === true && prop.secure !== true)
  const size = $derived(prop.controlSize === 'small' || prop.controlSize === 'large' ? prop.controlSize : 'regular')
  const minimumLines = $derived(Math.max(1, typeof prop.minimumLines === 'number' ? prop.minimumLines : 1))
  const lineLimit = $derived(Math.max(minimumLines, typeof prop.lineLimit === 'number' ? prop.lineLimit : 3))
  const font = $derived(fontStyle({ size: prop.size, design: prop.design }) || 'font-size:13px')
  const stretch = $derived(prop.width == null && prop.maxWidth == null && prop.fillWidth !== true
    ? (axis === 'h' ? 'flex:1 1 0;min-width:0' : axis === 'v' ? 'align-self:stretch;width:100000px;max-width:100%' : 'width:100%') : '')
  const lines = $derived(multiline ? `--min-lines:${minimumLines};--max-lines:${lineLimit}` : '')

  // The field's accessibility: the identifier and hover hint on the field, its name on the input.
  const rootAttributes = $derived.by(() => {
    const all = accessibility(prop)
    delete all['aria-label']
    delete all['aria-description']
    return all
  })

  const described = $derived(typeof prop.hint === 'string' ? { 'aria-description': prop.hint } : {})

  function edit(event: Event) {
    const value = (event.currentTarget as HTMLInputElement | HTMLTextAreaElement).value
    text.edit(value)
    if (has('onChange')) dispatch(node, 'onChange', value)
  }

  function keydown(event: KeyboardEvent) {
    if (event.isComposing) return
    const arrows: Record<string, string> = { ArrowUp: 'up', ArrowDown: 'down' }
    if (prop.horizontalArrows === true) Object.assign(arrows, { ArrowLeft: 'left', ArrowRight: 'right' })
    if (event.key in arrows && has('onArrow') && !event.metaKey && !event.altKey && !event.ctrlKey) {
      event.preventDefault()
      dispatch(node, 'onArrow', arrows[event.key])
    } else if (event.key === 'Enter' && !event.shiftKey && has('onSubmit')) {
      event.preventDefault()
      dispatch(node, 'onSubmit')
    } else if (event.key === 'Escape' && has('onEscape')) {
      event.preventDefault()
      event.stopPropagation()
      dispatch(node, 'onEscape')
    }
  }

  onMount(() => { if (prop.autoFocus === true) void tick().then(() => input?.focus()) })
  let lastRequest: unknown = untrack(() => prop.focusRequest)
  $effect(() => {
    const request = prop.focusRequest
    if (request == null || request === lastRequest) return
    lastRequest = request
    void tick().then(() => {
      input?.focus()
      const end = input?.value.length ?? 0
      input?.setSelectionRange(end, end)
    })
  })
</script>

<label class="ph-atom field {size}" class:plain class:multiline data-atom="TextField" {...rootAttributes}
  style={css(font, lines, stretch, frameStyle(prop, { axis }))}>
  {#if multiline}
    <textarea bind:this={input} value={text.value} placeholder={prop.placeholder ?? ''} rows={minimumLines}
      aria-label={prop.label} {...described} spellcheck="false" oninput={edit} onkeydown={keydown}></textarea>
  {:else}
    <input bind:this={input} type={prop.secure === true ? 'password' : 'text'} value={text.value} placeholder={prop.placeholder ?? ''}
      aria-label={prop.label} {...described} spellcheck="false" autocomplete="off" oninput={edit} onkeydown={keydown}>
  {/if}
  <AtomOutline atom="TextField" />
</label>

<style>
  .field {
    display: flex; align-items: stretch; box-sizing: border-box; min-width: 0; border-radius: 5px;
    background: var(--ph-control-field); box-shadow: 0 0 0 1px var(--ph-control-field-border); cursor: text;
    transition: box-shadow var(--ph-duration-fast) var(--ph-ease-standard);
  }
  .field:focus-within { box-shadow: 0 0 0 1px color-mix(in srgb, var(--ph-control-accent) 55%, transparent), 0 0 0 3.5px var(--ph-focus-ring-color); }
  input, textarea {
    flex: 1 1 auto; min-width: 0; width: 100%; margin: 0; border: none; outline: none; background: transparent;
    color: var(--ph-color-primary); font: inherit; letter-spacing: inherit; line-height: 16px;
    padding: 4px 6px; box-sizing: border-box; user-select: text; -webkit-user-select: text;
  }
  input::placeholder, textarea::placeholder { color: var(--ph-color-secondary); opacity: 1; }
  .small input, .small textarea { padding-top: 2px; padding-bottom: 2px; line-height: 15px; }
  .large input, .large textarea { padding-top: 6px; padding-bottom: 6px; }
  textarea {
    resize: none; field-sizing: content; overflow-y: auto; line-height: round(up, 1.193em, 1px);
    min-height: calc(var(--min-lines) * round(up, 1.193em, 1px) + 8px);
    max-height: calc(var(--max-lines) * round(up, 1.193em, 1px) + 8px);
  }
  .multiline { background: light-dark(#fff, rgb(0 0 0 / 0.22)); }
  .plain { background: none; box-shadow: none; border-radius: 0; }
  .plain:focus-within { box-shadow: none; }
  .plain input, .plain textarea { padding: 0; }
  .plain input::placeholder, .plain textarea::placeholder { color: color-mix(in srgb, var(--ph-color-primary) 88%, transparent); }
  .plain textarea { min-height: calc(var(--min-lines) * round(up, 1.193em, 1px)); max-height: calc(var(--max-lines) * round(up, 1.193em, 1px)); }
  input:focus-visible, textarea:focus-visible { outline: none; }
</style>
