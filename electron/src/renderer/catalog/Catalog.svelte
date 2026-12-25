<!--
  Plugins ▸ Plugin Catalog: every atom (plugin-catalog-atom-<Type>) in a sidebar, and the selected
  atom's catalog page rendered by the daemon's plugin runtime and drawn with the Electron atoms,
  as the native catalog's atom pages (AtomCatalogPage): its title (plugin-catalog-title), the page
  on a faint surface (plugin-catalog-surface), the last render commit (plugin-last-commit) and the
  errors the plugin reported (plugin-error). Up and Down move through the atoms.
-->
<script lang="ts">
  import { QueryClient, createQuery } from '@tanstack/svelte-query'
  import { onMount } from 'svelte'
  import AtomChildren from '../atoms/AtomChildren.svelte'
  import { setDispatch } from '../atoms/common'
  import { applyTheme } from '../design/theme'
  import { CatalogPage } from './page.svelte'

  const client = new QueryClient()
  const settings = createQuery(() => ({
    queryKey: ['settings'], queryFn: () => window.playhouse.settings(), refetchInterval: 15000, retry: 1
  }), () => client)
  $effect(() => { if (settings.data?.appearance) applyTheme(settings.data.appearance) })
  onMount(() => {
    client.mount()
    const unsubscribe = window.playhouse.onChange(() => void client.invalidateQueries({ queryKey: ['settings'] }))
    return () => { unsubscribe(); client.unmount() }
  })

  let atoms = $state<string[]>([])
  let selected = $state('Stack')
  let page = $state<CatalogPage>(new CatalogPage('Stack'))
  // Every atom on the page raises its events into the selected page.
  setDispatch((node, event, value) => page.dispatch(node, event, value))

  async function select(atom: string) {
    selected = atom
    page = new CatalogPage(atom)
    await page.render()
    if (!atoms.length && page.result) atoms = page.result.atoms
  }
  onMount(() => { void select('Stack') })

  let list: HTMLElement
  function keydown(event: KeyboardEvent) {
    const index = atoms.indexOf(selected)
    const next = event.key === 'ArrowDown' ? index + 1 : event.key === 'ArrowUp' ? index - 1 :
      event.key === 'Home' ? 0 : event.key === 'End' ? atoms.length - 1 : -2
    if (next === -2) return
    event.preventDefault()
    const atom = atoms[Math.max(0, Math.min(atoms.length - 1, next))]
    void select(atom)
    queueMicrotask(() => list.querySelector<HTMLElement>(`[data-testid="plugin-catalog-atom-${atom}"]`)?.focus())
  }
  const commit = $derived(page.result?.commits.at(-1))
</script>

<svelte:head><title>Plugin Catalog</title></svelte:head>

<div class="catalog">
  <nav aria-label="Atoms">
    <h1>Atoms</h1>
    <div role="listbox" tabindex="-1" aria-label="Atoms" bind:this={list} onkeydown={keydown}>
      {#each atoms as atom (atom)}
        <div role="option" aria-selected={atom === selected} tabindex={atom === selected ? 0 : -1}
          data-testid={'plugin-catalog-atom-' + atom} onclick={() => select(atom)}
          onkeydown={event => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); void select(atom) } }}>{atom}</div>
      {/each}
    </div>
  </nav>
  <main>
    <h2 data-testid="plugin-catalog-title">{selected}</h2>
    {#if page.failure}<p role="alert" class="error" data-testid="plugin-error">{page.failure}</p>{/if}
    {#each page.result?.errors ?? [] as error}<p role="alert" class="error" data-testid="plugin-error">{error}</p>{/each}
    {#if page.notice}<p role="status" class="notice">{page.notice}</p>{/if}
    {#if page.result}
      <section data-testid="plugin-catalog-surface" aria-label={selected + ' examples'}>
        {#key page}<AtomChildren nodes={page.result.tree.children} />{/key}
      </section>
      {#if commit}
        <p class="commit" data-testid="plugin-last-commit">Last commit #{commit.number} · {commit.ops.length} operations · {commit.touchedNodes.length} nodes</p>
      {/if}
    {/if}
  </main>
</div>

<style>
  /* The catalog paints its own window rather than styling body, which the board's stylesheet shares. */
  .catalog {
    position: fixed; inset: 0; display: grid; grid-template-columns: 200px 1fr; background: var(--ph-color-window);
    color: var(--ph-color-primary); font: 13px / var(--ph-line-height) var(--ph-font-system);
  }
  nav { border-right: 1px solid var(--ph-color-separator); overflow: auto; padding: var(--ph-space-3) var(--ph-space-2); background: var(--ph-color-panel); }
  h1 { font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); margin: 0 var(--ph-space-2) var(--ph-space-1); }
  [role='option'] { padding: 4px var(--ph-space-2); border-radius: var(--ph-radius-control); cursor: default; user-select: none; }
  [role='option'][aria-selected='true'] { background: var(--ph-color-accent); color: var(--ph-color-on-accent); }
  main { overflow: auto; padding: var(--ph-space-6); display: flex; flex-direction: column; align-items: flex-start; gap: 18px; }
  h2 { margin: 0; font-size: 17px; font-weight: 600; }
  section {
    align-self: stretch; padding: var(--ph-space-4); border-radius: var(--ph-radius-card); display: flex; flex-direction: column;
    align-items: flex-start; background: color-mix(in srgb, var(--ph-color-primary) 4%, transparent);
  }
  .commit, .notice { margin: 0; font-size: 11px; color: var(--ph-color-secondary); }
  .error { margin: 0; color: var(--ph-color-red); }
</style>
