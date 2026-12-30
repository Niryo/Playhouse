<!--
  The Skills, Rules & MCP page (SkillsPageView in TaskConversationComposerView's modal card): a
  403-point card over a backdrop that blocks the conversation, at most 760 points tall and inset
  from the view's edges. Its header (an atom tree, skills/gallery.ts) switches between the Skills
  gallery, the rule files and the MCP servers, and closes the page. Escape closes an open panel
  first, then ends a selection, then closes the page. Focus moves into the card and the
  conversation behind it is inert.
-->
<script lang="ts">
  import { onMount, untrack } from 'svelte'
  import type { SkillsFocus } from '../plugins/host'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { phFade } from '../design/motion'
  import { TreeBuilder } from './board/model'
  import { header } from './skills/gallery'
  import { kinds } from './skills/model'
  import SkillsSection from './skills/SkillsSection.svelte'
  import RulesSection from './skills/RulesSection.svelte'
  import McpSection from './skills/McpSection.svelte'

  let { taskID, focus = null, close, use, fixTask }: {
    taskID: string; close: () => void
    /** What the page opens on (openSkills): a skill's editor, an MCP server's editor, or a server with an agent's sign-in started. */
    focus?: SkillsFocus
    /** Puts a skill's command at the start of the composer's draft (useSkill). */
    use: (token: string) => void
    /** Shows the task Fix with Agent created, whose conversation sends `prompt`. */
    fixTask: (taskID: string, prompt: string) => void
  } = $props()
  let card: HTMLElement | undefined = $state()
  // The focus applies to the page as it opens; switching kinds afterwards shows each one as it is.
  const opening = untrack(() => focus)
  let kind = $state(opening && ('mcpServerID' in opening || 'signIn' in opening) ? 'mcp' : 'skills')
  let panelOpen = $state(false)
  let selecting = $state(false)
  let section: { escape(): boolean } | undefined = $state()

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = header(b, { title: 'Skills, Rules & MCP', kind, kinds, selecting, panelOpen }, {
      back: close, selectKind: value => { kind = value; panelOpen = false; selecting = false }
    })
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))

  // One Escape handler for the page, so a panel's or a selection's Escape never also closes it.
  // An alert or a menu takes its own Escape.
  function keydown(event: KeyboardEvent) {
    if (event.key !== 'Escape' || event.repeat || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return
    if (document.querySelector('[role="alertdialog"], .ph-alert, .ph-ctl-menu')) return
    event.preventDefault()
    if (!section?.escape()) close()
  }

  onMount(() => {
    // The conversation behind the card takes no input while it shows.
    const siblings = [...(card?.parentElement?.parentElement?.children ?? [])].filter(element => !element.contains(card!))
    for (const element of siblings) element.setAttribute('inert', '')
    card?.focus()
    window.addEventListener('keydown', keydown)
    return () => {
      window.removeEventListener('keydown', keydown)
      for (const element of siblings) element.removeAttribute('inert')
    }
  })
</script>

<div class="backdrop" in:phFade>
  <div class="card" bind:this={card} role="dialog" aria-modal="true" aria-label="Skills, Rules & MCP" tabindex="-1" data-testid="skills-page">
    <AtomNode node={built.tree} />
    <div class="divider"></div>
    <div class="body">
      {#if kind === 'skills'}
        <SkillsSection bind:this={section} bind:panelOpen bind:selecting {taskID} {use} {fixTask} focus={opening} />
      {:else if kind === 'rules'}
        <RulesSection bind:this={section} bind:panelOpen {taskID} {fixTask} />
      {:else}
        <McpSection bind:this={section} bind:panelOpen {taskID} {fixTask} focus={opening} />
      {/if}
    </div>
  </div>
</div>

<style>
  .backdrop {
    position: absolute; inset: 0; z-index: 5; display: flex; align-items: center; justify-content: center;
    background: rgb(0 0 0 / 0.28);
  }
  .card {
    position: relative; box-sizing: border-box; display: flex; flex-direction: column; overflow: hidden;
    width: min(403px, calc(100% - 48px)); height: min(760px, calc(100% - 64px));
    border-radius: 14px; background: var(--ph-color-window); box-shadow: 0 14px 28px rgb(0 0 0 / 0.3); outline: none;
  }
  .divider { flex: none; height: 1px; background: var(--ph-color-separator); }
  .body { display: flex; flex-direction: column; flex: 1 1 auto; min-height: 0; }
</style>
