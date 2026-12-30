<!--
  Modal (AtomModal): a modal sheet over the window, presented from its first child, which stays
  laid out as usual, showing the rest in a leading column. It is controlled: it is open while
  `isPresented`, and Escape or the header's close button raises onDismiss, after which the owner
  closes it; a click outside does nothing, as a sheet's. `width` and `height` fix the sheet's
  size with its content at the top leading corner; without them it fits its content. With a
  `title` it starts with the standard header (ModalHeader: `icon`, title, `subtitle` and the
  close button `<testID>-close`, `modal-close` without one). The header and content are padded
  by `inset` (24) and `spacing` (16) apart. With `dismissible` false there is no close button
  and Escape does nothing. Its testID names the sheet's content column.
-->
<script lang="ts">
  import { Dialog } from 'bits-ui'
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import ModalHeader from './containers/ModalHeader.svelte'
  import { css, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import { atomChildren, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')
  const dispatch = getDispatch()

  const children = $derived(atomChildren(node))
  const base = $derived(children[0])
  const content = $derived(children.slice(1))
  const dismissible = $derived(prop.dismissible !== false)
  const inset = $derived(typeof prop.inset === 'number' ? prop.inset : 24)
  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 16)
  const title = $derived(typeof prop.title === 'string' ? prop.title : undefined)
  /** The presenter's layout props: the sheet owns width and height, and the accessibility props name it. */
  const frame = $derived(frameStyle({ ...prop, width: undefined, height: undefined }, { axis }))
  const sheetSize = $derived(css(typeof prop.width === 'number' && `width:${prop.width}px`, typeof prop.height === 'number' && `height:${prop.height}px`))

  /** Initial focus prefers the editable field, then a button, then the sheet itself. */
  let sheet = $state<HTMLElement | null>(null)

  function dismiss() {
    if (prop.isPresented === true && node.events?.includes('onDismiss')) dispatch(node, 'onDismiss')
  }
</script>

<div class="ph-atom modal-presenter" data-atom="Modal" style={frame}>
  {#if base}<AtomNode node={base} />{/if}
  <AtomOutline atom="Modal" />
</div>

<Dialog.Root open={prop.isPresented === true} onOpenChange={next => { if (!next && dismissible) dismiss() }}>
  <Dialog.Portal>
    <Dialog.Overlay class="ph-modal-backdrop" />
    <Dialog.Content class="ph-modal" interactOutsideBehavior="ignore" escapeKeydownBehavior={dismissible ? 'close' : 'ignore'}
      aria-label={title ?? prop.label} data-testid={prop.testID || undefined} {...{ 'aria-description': prop.hint }}
      tabindex={-1} bind:ref={sheet} onOpenAutoFocus={event => { event.preventDefault(); const field = sheet?.querySelector<HTMLInputElement>('input:not(:disabled):not([type=hidden])')
        const target = field ?? sheet?.querySelector<HTMLElement>('button:not(:disabled)') ?? sheet
        target?.focus({ preventScroll: true })
        if (field?.type === 'text') field.select() }}
      onCloseAutoFocus={event => event.preventDefault()}>
      <div class="ph-modal-column" style={css(`gap:${spacing}px`, `padding:${inset}px`, sheetSize)}>
        {#if title != null}
          <ModalHeader {title} subtitle={typeof prop.subtitle === 'string' ? prop.subtitle : undefined}
            icon={typeof prop.icon === 'string' ? prop.icon : undefined} idPrefix={prop.testID || 'modal'}
            onClose={dismissible ? dismiss : undefined} />
        {/if}
        <div class="ph-modal-content" style={`gap:${spacing}px`}>
          {#each content as child (child.id)}<AtomNode node={child} />{/each}
        </div>
      </div>
    </Dialog.Content>
  </Dialog.Portal>
</Dialog.Root>

<style>
  .modal-presenter { display: flex; flex-direction: column; align-items: flex-start; }
  :global(.ph-modal-backdrop) {
    position: fixed; inset: 0; z-index: 900; background: var(--ph-sheet-backdrop);
    animation: ph-modal-fade var(--ph-duration-base) var(--ph-ease-standard);
  }
  :global(.ph-modal) {
    position: fixed; left: 50%; top: 50%; z-index: 901; translate: -50% -50%; max-width: calc(100vw - 40px);
    max-height: calc(100vh - 40px); overflow: auto; border-radius: 24px; background: light-dark(#f6f6f7, #24282a);
    color: var(--ph-color-primary); outline: none;
    box-shadow: inset 0 0 0 1px light-dark(#0002, #fff3), 0 0 0 1px #0008, 0 16px 48px rgb(0 0 0 / 0.3);
    animation: ph-modal-in var(--ph-duration-base) var(--ph-ease-out);
  }
  :global(.ph-modal button:focus) { outline: 3px solid var(--ph-focus-ring-color); }
  :global(.ph-modal-column) { box-sizing: border-box; display: flex; flex-direction: column; align-items: flex-start; }
  :global(.ph-modal-content) { display: flex; flex-direction: column; align-items: flex-start; align-self: stretch; }
  @keyframes -global-ph-modal-fade { from { opacity: 0; } }
  @keyframes -global-ph-modal-in { from { opacity: 0; transform: scale(0.97); } }
</style>
