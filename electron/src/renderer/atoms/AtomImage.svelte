<!--
  Image (AtomImage): a picture from `url`, sized `size` square (or the common width and height,
  the picture's own aspect ratio filling in a missing side), filling and cropping its frame
  (contentMode fill, the default) or shown whole (fit), clipped to a circle or rounded by
  `cornerRadius`. While it loads, and when it fails, a faint square shows the `placeholder` SF
  Symbol at half its size. The renderer's content security policy admits only data: pictures
  (img-src 'self' data:), so an http(s) or file URL shows its placeholder as a failed load.
  Decorative unless it has a label.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { track } from './state.svelte'
  import { loadImage, loadedImage, type LoadedImage } from './content/images'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const url = $derived(typeof prop.url === 'string' ? prop.url : '')

  let image = $state<LoadedImage | null | undefined>()
  $effect(() => {
    const current = url
    const ready = loadedImage(current)
    if (ready !== undefined) { image = ready; return }
    image = undefined
    void track(loadImage(current)).then(value => { if (url === current) image = value })
  })

  const width = $derived(typeof prop.size === 'number' ? prop.size : typeof prop.width === 'number' ? prop.width : undefined)
  const height = $derived(typeof prop.size === 'number' ? prop.size : typeof prop.height === 'number' ? prop.height : undefined)
  const aspect = $derived(image && image.height > 0 ? image.width / image.height : 1)
  const sizing = $derived.by(() => {
    if (width != null && height != null) return ''
    if (width != null) return `height:${(width / aspect).toFixed(3)}px`
    if (height != null) return `width:${(height * aspect).toFixed(3)}px`
    return `aspect-ratio:${aspect};align-self:stretch`
  })
  const radius = $derived(prop.circle === true ? '50%' : typeof prop.cornerRadius === 'number' ? `${prop.cornerRadius}px` : '0')
  const labelled = $derived(typeof prop.label === 'string')
  const iconSize = $derived(Math.max(1, Math.min(width ?? height ?? 16, height ?? width ?? 16) * 0.5))
</script>

<span class="ph-atom image" data-atom="Image" {...accessibility(prop)} role={labelled ? 'img' : undefined}
  aria-hidden={labelled ? undefined : 'true'} data-state={image ? 'loaded' : image === null ? 'failed' : 'loading'}
  style={css(`border-radius:${radius}`, frameStyle({ ...prop, width, height }, { axis }), sizing)}>
  {#if image}
    <img src={image.url} alt="" draggable="false" style={`object-fit:${prop.contentMode === 'fit' ? 'contain' : 'cover'}`}>
  {:else}
    <span class="placeholder">
      {#if typeof prop.placeholder === 'string'}<PHIcon name={prop.placeholder} size={iconSize} />{/if}
    </span>
  {/if}
  <AtomOutline atom="Image" />
</span>

<style>
  .image { display: inline-flex; position: relative; overflow: hidden; flex-shrink: 0; user-select: none; -webkit-user-select: none; }
  img { width: 100%; height: 100%; display: block; -webkit-user-drag: none; }
  .placeholder {
    width: 100%; height: 100%; display: flex; align-items: center; justify-content: center;
    background: color-mix(in srgb, var(--ph-color-primary) 6%, transparent); color: var(--ph-color-secondary);
  }
</style>
