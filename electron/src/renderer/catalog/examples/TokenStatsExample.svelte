<!--
  The Token Stats example (TokenStatsComparison): TokenStats.js above the board's Token Stats
  modal content (usage/tokenStats.ts tokenStatsTree), each 720 points wide in a faint Panel and
  opened by the task item's token counter. The board's composite reads the daemon's usage
  summary and token map, so this page hands it those reads as they would be for the catalog's
  sample (sample-token-stats.json), which it formats to the same values. It keeps its own section
  and open state; its identifiers take the "native-" prefix (Done is close-native-token-stats-button).
-->
<script lang="ts">
  import type { PluginNode } from '../../atoms/types'
  import { TreeBuilder } from '../../shell/board/model'
  import { tokenStatsTree } from '../../shell/usage/tokenStats'
  import type { TokenStatsData } from '../../../usage-types'
  import ExamplePage from '../ExamplePage.svelte'
  import { graft, prefixed, samples } from '../samples'
  import Demo from './Demo.svelte'

  const counter = samples.tokenCounter as { compact: string; color: string; description: string }
  const sample = samples.tokenStats as { taskTitle: string; overview: { turns: { id: string; recordedAt: string }[] } }

  /** The sample's usage summary and token map, as `task token-usage` and `task token-waste` report them. */
  const data: TokenStatsData = {
    summary: {
      usage: { inputTokens: 240, outputTokens: 170, cacheReadTokens: 2400, cacheCreationTokens: 390 },
      turns: [
        // The sample's own recorded times, which the modal shows as written.
        { id: 'turn-1', provider: 'claude', recordedAt: sample.overview.turns[0].recordedAt, tools: ['Bash', 'Read'], totalTokens: 1600 },
        { id: 'turn-2', provider: 'claude', recordedAt: sample.overview.turns[1].recordedAt, tools: ['Bash'], totalTokens: 1600 }
      ],
      tools: [{ id: 'Bash', turnCount: 2, totalTokens: 3200 }, { id: 'Read', turnCount: 1, totalTokens: 1600 }],
      callUsage: {
        available: true, finalTranscriptTokens: 650, totalSentTokens: 3680, totalCalls: 8, totalOutputTokens: 170, totalTokensExcludingCacheReads: 1710,
        mainAgent: { calls: 4, tokensExcludingCacheReads: 720 }, subagents: { count: 2, calls: 4, tokensExcludingCacheReads: 990 }
      },
      contextCompactions: [{ trigger: 'manual', preTokens: 2900, postTokens: 900, succeeded: true }],
      promptCacheMisses: [{ cacheReadTokens: 0, cacheWriteTokens: 390 }],
      totalTokens: 3200
    },
    waste: {
      available: true,
      agents: [
        { id: 'claude', provider: 'claude', label: 'Main agent', isMain: true, requests: 63, sentTokens: 1_204_000, finalTranscriptTokens: 21_300, items: 0, compactions: 1 },
        { id: 'claude/fxw', provider: 'claude', label: 'Subagent fxw', isMain: false, requests: 9, sentTokens: 31_200, finalTranscriptTokens: 4_100, items: 0, compactions: 0 }
      ],
      wasters: [
        { id: 'w0', agent: 'claude', item: 14, kind: 'toolResult', label: 'fixturelogs/query_logs', tokens: 18_000, requests: 63, inFinalTranscript: false,
          preview: '2026-11-03T10:00:01Z INFO fixture log line 0001 request ok path=/api/orc/builds/0001' },
        { id: 'w1', agent: 'claude', item: 6, kind: 'toolResult', label: 'Read README.md', tokens: 2_400, requests: 41, inFinalTranscript: true,
          preview: '# Playhouse — a kanban board for coding agents' },
        { id: 'w2', agent: 'claude/fxw', item: 3, kind: 'toolResult', label: 'Bash: swift build', tokens: 1_350, requests: 28, inFinalTranscript: true,
          preview: 'Building for debugging... Compiling Playhouse TaskItemView.swift' }
      ],
      tools: [
        { id: 'fixturelogs/query_logs', calls: 1, totalTokens: 18_000, largestResultTokens: 18_000, averageResultTokens: 18_000 },
        { id: 'Read', calls: 2, totalTokens: 4_900, largestResultTokens: 2_400, averageResultTokens: 2_400 },
        { id: 'Bash', calls: 3, totalTokens: 2_100, largestResultTokens: 1_350, averageResultTokens: 700 }
      ],
      servers: [{ id: 'fixturelogs', tools: 2, calls: 1, totalTokens: 18_000, definitionTokens: 1_200 }],
      overhead: [
        { id: 'o0', label: 'System prompt (part 1)', kind: 'systemPrompt', tokens: 3_100, requests: 63, everyRequest: true },
        { id: 'o1', label: 'MCP server fixturelogs · 2 tool definitions', kind: 'toolDefinition', tokens: 1_200, requests: 63, everyRequest: true },
        { id: 'o2', label: 'Tool definition: Bash', kind: 'toolDefinition', tokens: 640, requests: 63, everyRequest: false }
      ],
      duplicates: [{ id: 'd0', label: 'Read README.md', copies: 2, tokensPerCopy: 2_400, wastedTokens: 2_400 }],
      cacheMisses: [{ id: 'c0', agent: 'claude', request: 34, contextTokens: 21_300, rewrittenTokens: 19_800 }]
    }
  }

  let section = $state('overview')
  let open = $state(true)
  let last = $state('none')

  /** The "native-" prefix, the section bar's options included; Done keeps its own name. */
  function nativeIDs(node: PluginNode): PluginNode {
    const renamed = prefixed(node, 'native-', id => id === 'close-token-stats-button' ? 'close-native-token-stats-button' : undefined)
    const walk = (each: PluginNode): PluginNode => each.type === 'ChoiceBar' && Array.isArray(each.props?.options)
      ? { ...each, props: { ...each.props, options: each.props.options.map((option: Record<string, unknown>) => ({ ...option, testID: `native-${option.testID}` })) } }
      : { ...each, ...(each.children ? { children: each.children.map(walk) } : {}) }
    return walk(renamed)
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const modal = tokenStatsTree(sample.taskTitle, data, section, {
      selectSection: value => { section = value; last = `section ${value}` },
      showRawInput: target => { last = 'raw input ' + (target.agent ? `${target.agent} #${target.item ?? 0}` : 'final transcript') },
      done: () => { open = false; last = 'done' }
    }, true)
    // The modal's content, without the board's sheet: the catalog frames it in a Panel.
    const content = modal.tree.children?.[1]
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        b.node('Text', { text: 'Task item counter', size: 11, color: 'secondary' }),
        // The task card's token counter (TokenCounterButton), as cardTree draws it.
        b.node('Button', {
          emphasis: 6, overhang: true, testID: 'native-token-stats-counter', label: counter.description,
          hint: 'Open Token Stats', help: `${counter.description}. Click for Token Stats`, paddingX: 4
        }, [b.node('Text', { text: counter.compact, size: 10, weight: 'medium', design: 'monospaced', color: counter.color, numeric: true })],
        event => { if (event === 'onPress') { open = true; last = 'open' } }, ['onPress']),
        b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' })
      ]),
      ...(open && content ? [b.node('Panel', { fillOpacity: 0.03, cornerRadius: 10, padding: 0, testID: 'native-token-stats-modal' }, [
        nativeIDs(graft(b, { tree: content, builder: modal.builder }, 'stats'))
      ])] : [])
    ])
    return { tree, builder: b }
  })
</script>

<ExamplePage title="Token Stats" page="TokenStats" id="token-stats" width={740} stacked>
  {#snippet native()}<Demo {built} />{/snippet}
</ExamplePage>
