<!--
  The board sidebar's bottom (BoardSidebarBottomSlot) with the Agents info section (the built-in
  AgentsInfoPlugin under its collapsible header): each installed agent's account and plan usage
  from the daemon's usage store (usage.svelte.ts), re-derived on a 30-second tick so reset times
  and the updated hint stay current. Log in and Switch account go through the daemon's usage
  operations; switching while the board shows one of that agent's tasks running asks first, naming
  how many. A failed action's reason shows in the agent's card until the next try. Minimizing is
  the plugin's saved `collapsed` state, shared with the native app. With no agent CLI installed,
  or the plugin disabled, the section isn't there. What the bottom had when it first appeared
  (data-shown-sections, data-usage-shown) is the native `board.sidebar.shown` record.
-->
<script lang="ts">
  import type { Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import type { AlertModel } from '../Alert.svelte'
  import { agentsInfoModel, agentsInfoTree, providerName, runningProviders } from './model'
  import { agentUsage } from './usage.svelte'

  let { tasks, confirm }: { tasks: Task[] | undefined; confirm: (alert: AlertModel) => void } = $props()

  let errors = $state<Record<string, string>>({})
  let now = $state(Date.now() / 1000)
  $effect(() => {
    const tick = setInterval(() => { now = Date.now() / 1000 }, 30_000)
    return () => clearInterval(tick)
  })
  // A report re-derives the model at its own moment, so a window that passed its reset shows it.
  $effect(() => { void agentUsage.report; now = Date.now() / 1000 })

  /** The toggle's value until the saved state catches up. */
  let pendingCollapsed = $state<boolean>()
  const enabled = $derived(agentUsage.plugin?.enabled !== false)
  const collapsed = $derived(pendingCollapsed ?? agentUsage.plugin?.collapsed === true)
  const running = $derived(runningProviders(tasks ?? []))
  const model = $derived(agentsInfoModel(agentUsage.report, running, errors, now))
  const shown = $derived(enabled && model.agents.length > 0)

  // svelte-ignore state_referenced_locally
  const first = { sections: enabled ? 'agents-info' : '', usage: agentUsage.report != null }

  function toggle() {
    const next = !collapsed
    pendingCollapsed = next
    void window.playhouse.setAgentsInfoCollapsed(next).then(result => {
      if (result.ok) agentUsage.setCollapsed(next)
      pendingCollapsed = undefined
    }).catch(() => { pendingCollapsed = undefined })
  }

  async function run(action: 'login' | 'switch-account', provider: string) {
    const { [provider]: _cleared, ...rest } = errors
    errors = rest
    try {
      const result = await window.playhouse.agentAccount(action, provider)
      if (!result.ok) errors = { ...errors, [provider]: result.message }
    } catch (error) {
      errors = { ...errors, [provider]: error instanceof Error ? error.message : String(error) }
    }
  }

  /** Signing out affects the provider's running tasks, so those ask first. */
  function switchAccount(provider: string) {
    const count = running[provider] ?? 0
    if (count === 0) return void run('switch-account', provider)
    const name = providerName(provider)
    confirm({
      title: `Switch ${name} account?`,
      message: `${count} ${name} task${count === 1 ? ' is' : 's are'} running. Signing out affects running tasks.`,
      buttons: [
        { title: 'Switch Account', role: 'destructive', help: `Switch ${name} account`, action: () => void run('switch-account', provider) },
        { title: 'Cancel', role: 'cancel', help: `Keep the ${name} account` }
      ]
    })
  }

  const built = $derived(agentsInfoTree(model, collapsed, {
    toggle, login: provider => void run('login', provider), switchAccount
  }))
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setParentAxis('v')
</script>

<div class="bottom" data-testid="board-sidebar-bottom" data-shown-sections={first.sections} data-usage-shown={String(first.usage)}>
  {#if shown}<AtomNode node={built.tree} />{/if}
</div>

<style>
  /* Under the sidebar's spacer: expanding grows the section upward. The 12 points below it are the
     native slot's Add Plugin placeholder, empty outside Add Plugin mode. */
  /* The native login panel uses controlAccentColor even in a tinted board window. */
  :global(html[data-platform="darwin"]) .bottom :global(button:has([data-atom="Panel"])) { --ph-color-accent: var(--ph-system-accent); }
  .bottom { margin-top: auto; display: flex; flex-direction: column; align-items: stretch; padding-bottom: 12px; }
  :global(html[data-platform="darwin"]) .bottom :global([data-testid$="-account"]) {
    -webkit-font-smoothing: antialiased;
    -webkit-text-stroke-width: 0;
  }
</style>
