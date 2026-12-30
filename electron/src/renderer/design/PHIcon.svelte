<!--
  PHIcon: an SF Symbol by name (the SF Symbol itself on macOS, the bundled glyph on Linux; see
  icons.ts), drawn in the current text color at the symbol's frame, so it sizes with its font
  like an Image(systemName:). `size` sets the font size; `color` any CSS color.
-->
<script lang="ts">
  import { immediateMask, mask, type Mask } from './icons'
  import { track } from '../atoms/state.svelte'

  let { name, size, color, label, testID, style = '' }:
    { name: string; size?: number; color?: string; label?: string; testID?: string; style?: string } = $props()

  let loaded = $state<Mask | undefined>()
  $effect(() => {
    const current = name
    const ready = immediateMask(current)
    if (ready) { loaded = ready; return }
    loaded = undefined
    // A parent may have destroyed its derived name before the IPC request settles.
    let active = true
    void track(mask(current)).then(value => { if (active) loaded = value })
    return () => { active = false }
  })
  const css = $derived([
    size != null ? `font-size:${size}px` : '',
    color ? `background-color:${color}` : '',
    loaded ? `width:${loaded.width}em;height:${loaded.height}em;-webkit-mask-image:${loaded.url};mask-image:${loaded.url}` : 'width:1em;height:1em',
    style
  ].filter(Boolean).join(';'))
</script>

<span class="icon" role={label ? 'img' : undefined} aria-label={label} aria-hidden={label ? undefined : 'true'}
  data-testid={testID} data-icon={name} style={css}></span>

<style>
  :global(html[data-platform='darwin']) .icon { transform: scale(1.018); }
  .icon {
    display: inline-block; flex-shrink: 0; vertical-align: middle; background-color: currentColor;
    -webkit-mask-size: 100% 100%; mask-size: 100% 100%; -webkit-mask-repeat: no-repeat; mask-repeat: no-repeat;
  }
</style>
