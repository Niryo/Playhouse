<!--
  Disclosure (AtomDisclosure): a section whose title collapses and expands its children. The
  title is a full-width button (toggleTestID) with a chevron, 10-point semibold in the secondary
  color; a click raises onToggle and the owner flips `collapsed`, which is the truth: the chevron
  turns and the children slide in and out with the shared motion. The section is one group, and
  the title reports Expanded or Collapsed as its value.
-->
<script lang="ts">
  import { Collapsible } from 'bits-ui'
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, greedyWidth, getDispatch, parentAxis, setParentAxis } from './common'
  import PHIcon from '../design/PHIcon.svelte'
  import { phSlide } from '../design/motion'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')
  const dispatch = getDispatch()

  const collapsed = $derived(prop.collapsed === true)
  const title = $derived(typeof prop.title === 'string' ? prop.title : '')
  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 6)
  /** A section holding a full-width child (a Meter, a fillWidth row) takes the width it is offered, as SwiftUI proposes it. */
  const stretch = $derived(greedyWidth(node) ? (axis === 'h' ? 'flex:1 1 0;min-width:0' : 'align-self:stretch') : '')

  function toggle() {
    if (node.events?.includes('onToggle')) dispatch(node, 'onToggle')
  }
</script>

<Collapsible.Root open={!collapsed} onOpenChange={toggle}>
  {#snippet child({ props: rootProps })}
    <div {...rootProps} class="ph-atom disclosure" data-atom="Disclosure" role="group" {...accessibility(prop)}
      style={css(`gap:${spacing}px`, stretch, frameStyle(prop, { axis }))}>
      <Collapsible.Trigger>
        {#snippet child({ props: triggerProps })}
          <button {...triggerProps} type="button" class="header" data-testid={prop.toggleTestID}
            aria-label={title} data-accessibility-value={collapsed ? 'Collapsed' : 'Expanded'}
            title={collapsed ? `Expand ${title}` : `Collapse ${title}`}>
            <span class="chevron" class:collapsed aria-hidden="true"><PHIcon name="chevron.down" size={8} /></span>
            <span class="title" role="heading" aria-level="3">{title}</span>
          </button>
        {/snippet}
      </Collapsible.Trigger>
      <Collapsible.Content forceMount>
        {#snippet child({ props: contentProps })}
          <!-- The prop, not the primitive's own state, says whether the children show; with none
               there is no content, as SwiftUI's empty group takes no room. -->
          {#if !collapsed && node.children?.length}
            <div {...contentProps} class="content" style={`gap:${spacing}px`} transition:phSlide>
              <AtomChildren nodes={node.children} />
            </div>
          {/if}
        {/snippet}
      </Collapsible.Content>
      <AtomOutline atom="Disclosure" />
    </div>
  {/snippet}
</Collapsible.Root>

<style>
  .disclosure { display: flex; flex-direction: column; align-items: flex-start; }
  .header {
    all: unset; box-sizing: border-box; display: flex; align-items: center; gap: 4px; align-self: stretch;
    color: var(--ph-color-secondary); cursor: pointer; border-radius: var(--ph-radius-small);
  }
  .header:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .chevron {
    display: inline-flex; font-weight: 700; transition: transform var(--ph-duration-base) var(--ph-ease-standard);
  }
  .chevron :global(.icon) { filter: drop-shadow(0.45px 0 0 currentColor) drop-shadow(-0.2px 0.3px 0 currentColor); }
  .chevron.collapsed { transform: rotate(180deg); }
  .title { font-size: 10px; font-weight: 600; line-height: var(--ph-line-height); white-space: nowrap; }
  /* As SwiftUI proposes the section's width to its content, so a full-width child spans it. */
  .content { display: flex; flex-direction: column; align-items: flex-start; align-self: stretch; }
</style>
