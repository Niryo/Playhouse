<!--
  Plugins ▸ Plugin Catalog (PluginCatalogView): every atom (plugin-catalog-atom-<Type>) and the
  composite examples (plugin-catalog-task-item, …) in a sidebar, and the selected page in the
  detail (plugin-catalog-scroll). An atom page runs its JavaScript page live in the app's
  plugin runtime and lists the atom's props (AtomPage); an example page shows the composite
  composed in JavaScript beside the Electron composite the app draws (ExamplePage). Up and Down
  move through each list.
-->
<script lang="ts">
  import { onMount, type Component } from 'svelte'
  import type { CatalogRender } from '../../api'
  import { setContainers } from '../atoms/state.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { applyTheme, currentPlatform } from '../design/theme'
  import AtomPage from './AtomPage.svelte'
  import { examples } from './examples'

  const mac = currentPlatform() === 'darwin'
  let collapsed = $state(false)
  // Open with the native light reference, then follow explicit appearance changes.
  applyTheme('light')

  let catalog = $state<CatalogRender | undefined>()
  let failure = $state('')
  onMount(() => {
    void window.playhouse.renderCatalog('Stack', []).then(result => {
      catalog = result
      setContainers(result.containerAtoms)
    }, error => { failure = String(error?.message ?? error) })
    return window.playhouse.onChange(appearance => { if (appearance) applyTheme(appearance) })
  })
  const atoms = $derived(catalog?.atoms ?? [])

  type Selection = { kind: 'atom'; atom: string } | { kind: 'example'; id: string }
  let selection = $state<Selection>({ kind: 'atom', atom: 'Stack' })
  const key = $derived(selection.kind === 'atom' ? `atom:${selection.atom}` : `example:${selection.id}`)
  const example = $derived.by(() => { const current = selection; return current.kind === 'example' ? examples.find(each => each.id === current.id) : undefined })
  let detail: HTMLElement
  function select(next: Selection) {
    selection = next
    detail?.scrollTo({ top: 0, left: 0 })
  }

  /** Up, Down, Home and End move through one list, as the native sidebar's rows do. */
  function keydown(event: KeyboardEvent, ids: string[], current: string | undefined, pick: (id: string) => void, list: HTMLElement) {
    const index = current === undefined ? -1 : ids.indexOf(current)
    const next = event.key === 'ArrowDown' ? index + 1 : event.key === 'ArrowUp' ? index - 1 :
      event.key === 'Home' ? 0 : event.key === 'End' ? ids.length - 1 : -2
    if (next === -2 || !ids.length) return
    event.preventDefault()
    const id = ids[Math.max(0, Math.min(ids.length - 1, next))]
    pick(id)
    queueMicrotask(() => list.querySelector<HTMLElement>(`[data-id="${id}"]`)?.focus())
  }
  let atomList: HTMLElement
  let exampleList: HTMLElement
  const pickAtom = (atom: string) => select({ kind: 'atom', atom })
  const pickExample = (id: string) => select({ kind: 'example', id })
  const selectedAtom = $derived(selection.kind === 'atom' ? selection.atom : undefined)
  const selectedExample = $derived(selection.kind === 'example' ? selection.id : undefined)
</script>

<svelte:head><title>Plugin Catalog</title></svelte:head>

{#snippet row(id: string, title: string, testID: string, selected: boolean, pick: (id: string) => void)}
  <div role="option" aria-selected={selected} tabindex={selected ? 0 : -1} data-id={id} data-testid={testID}
    onclick={() => pick(id)}
    onkeydown={event => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); pick(id) } }}>{title}</div>
{/snippet}

<div class="catalog" class:mac class:collapsed>
  {#if mac}
    <header data-testid="catalog-title-bar">
      <button aria-label="Toggle sidebar" aria-expanded={!collapsed} onclick={() => collapsed = !collapsed}>
        <PHIcon name="sidebar.left" size={17} />
      </button>
      Plugin Catalog
    </header>
  {/if}
  <nav aria-label="Plugin Catalog">
    <h1 id="catalog-atoms">Atoms</h1>
    <div role="listbox" tabindex="-1" aria-labelledby="catalog-atoms" bind:this={atomList}
      onkeydown={event => keydown(event, atoms, selectedAtom, pickAtom, atomList)}>
      {#each atoms as atom (atom)}{@render row(atom, atom, 'plugin-catalog-atom-' + atom, atom === selectedAtom, pickAtom)}{/each}
    </div>
    <h1 id="catalog-examples" class="section">Examples</h1>
    <div role="listbox" tabindex="-1" aria-labelledby="catalog-examples" bind:this={exampleList}
      onkeydown={event => keydown(event, examples.map(each => each.id), selectedExample, pickExample, exampleList)}>
      {#each examples as each (each.id)}{@render row(each.id, each.title, 'plugin-catalog-' + each.id, each.id === selectedExample, pickExample)}{/each}
    </div>
  </nav>
  <main bind:this={detail} data-testid="plugin-catalog-scroll">
    {#if failure}<p role="alert" class="error" data-testid="plugin-error">{failure}</p>{/if}
    {#key key}
      {#if selection.kind === 'atom' && catalog}
        <AtomPage atom={selection.atom} schema={catalog.atomSchema?.[selection.atom]} common={catalog.commonProps ?? []} />
      {:else if example}
        {@const Example = example.component as Component}
        <Example />
      {/if}
    {/key}
  </main>
</div>

<style>
  /* The catalog paints its own window rather than styling body, which the board's stylesheet shares. */
  .catalog {
    position: fixed; inset: 0; display: grid; grid-template-columns: 200px minmax(0, 1fr); background: var(--ph-color-window);
    color: var(--ph-color-primary); font: 13px / var(--ph-line-height) var(--ph-font-system);
  }
  .catalog.mac { grid-template-rows: 52px minmax(0, 1fr); }
  .catalog.collapsed { grid-template-columns: 1fr; }
  .collapsed nav { display: none; }
  header { grid-column: 1 / -1; display: flex; align-items: center; gap: 26px; padding-left: 157px;
    color: #474747; font-size: 15px; font-weight: 600; user-select: none; -webkit-app-region: drag; }
  header button { display: grid; place-items: center; width: 34px; height: 30px; border: none; border-radius: 8px;
    background: transparent; color: inherit; -webkit-app-region: no-drag; }
  header button:hover { background: #0001; }
  .mac:not(.collapsed) header { background: linear-gradient(to right, #e3f8ff 0, #eff5fa 200px, transparent 200px); }
  .catalog :global(*) { scrollbar-width: none; }
  nav { overflow: auto; padding: 10px; background: light-dark(#eff5fa, #292a2c); border-radius: 0 0 18px 18px; box-shadow: 1px 3px 14px #0002; }
  h1 { font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); margin: 4px 0 4px 8px; }
  h1.section { margin-top: 12px; }
  [role='option'] {
    padding: 6px 8px; border-radius: 5px; cursor: default; user-select: none; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  [role='option'][aria-selected='true'] { background: var(--ph-color-accent); color: var(--ph-color-on-accent); }
  main { overflow: auto; display: flex; flex-direction: column; align-items: stretch; min-width: 0; }
  .error { margin: 24px; color: var(--ph-color-red); }
</style>
