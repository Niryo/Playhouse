<!--
  The Agents Info example (AgentsInfoComparison): AgentsInfo.js beside the board sidebar's Agents
  info blocks (agents/model.ts agentsInfoTree) built from the same sample, under the section's
  Disclosure title as the native demo hosts them, 160 points wide, with the same demo controls
  (Sign out Claude and the last action). Its identifiers take the "native-" prefix.
-->
<script lang="ts">
  import { agentsInfoTree, type AgentsInfoModel } from '../../shell/agents/model'
  import { TreeBuilder } from '../../shell/board/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { findWhere, graft, prefixed, samples } from '../samples'
  import Demo from './Demo.svelte'

  const sample = samples.agentsInfo
  let collapsed = $state(false)
  let signedOut = $state(false)
  let last = $state('none')

  const model = $derived<AgentsInfoModel>({
    agents: sample.agents.map((agent: any) => ({
      ...agent, credits: agent.credits ?? undefined, status: agent.status ?? undefined,
      signedOut: agent.provider === 'claude' && signedOut ? true : agent.signedOut
    })),
    errors: {}
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const section = agentsInfoTree(model, collapsed, {
      toggle: () => {}, login: provider => { signedOut = false; last = `login ${provider}` }, switchAccount: provider => { last = `switch ${provider}` }
    })
    const blocks = findWhere(section.tree, node => node.type === 'Disclosure')?.children?.[0]?.children ?? []
    const id = 'native-agents-info'
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      b.node('Stack', { axis: 'v', width: 160 }, [
        b.keyed('disclosure', 'Disclosure', { title: sample.title, collapsed, spacing: 6, toggleTestID: `${id}-toggle`, testID: id },
          blocks.map(block => prefixed(graft(b, { tree: block, builder: section.builder }, 'agents'), 'native-')),
          event => { if (event === 'onToggle') { last = collapsed ? 'expand' : 'collapse'; collapsed = !collapsed } }, ['onToggle'])
      ]),
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        b.node('Button', { style: 'borderless', testID: 'native-toggle-signed-out' }, [
          b.node('Text', { text: signedOut ? 'Sign in Claude' : 'Sign out Claude', size: 11, weight: 'medium', color: 'accent' })
        ], event => { if (event === 'onPress') signedOut = !signedOut }, ['onPress']),
        b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' })
      ])
    ])
    return { tree, builder: b }
  })
</script>

<ExamplePage title="Agents Info" page="AgentsInfo" id="agents-info" width={240}>
  {#snippet native()}<Demo {built} />{/snippet}
</ExamplePage>
