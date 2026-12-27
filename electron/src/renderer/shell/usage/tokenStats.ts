/**
 * The Token Stats modal as an atom tree, ported from the native composite: TokenStatsModel (the
 * formatted values, from a task's usage summary and token map) and TokenStatsView (the title with
 * View raw input…, the section bar, the selected section, then Done). Every identifier starts with
 * "token-stats", as natively.
 */
import type { TokenStatsData, TokenUsageSummary, TokenWasteReport } from '../../../usage-types'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'
import { format, plural, tokenColor } from './heatmap'

const id = 'token-stats'

export const sections = [
  { value: 'overview', label: 'Overview' }, { value: 'wasters', label: 'Wasters' },
  { value: 'tools', label: 'Tools & MCP' }, { value: 'overhead', label: 'Overhead' }
]

/** What the raw input sheet opens on: one agent's item, or (both absent) the final transcript. */
export type RawInputTarget = { agent?: string; item?: number; inFinalTranscript: boolean }
type Bar = { fraction: number; color: string }

/** TokenStatsModel.bar: a row's share against the largest row in its list. */
export function shareBar(tokens: number, largest: number): Bar {
  return { fraction: largest > 0 ? Math.min(1, tokens / largest) : 0, color: tokenColor(tokens, Math.max(1, largest)) }
}

/** contextKindName: how each kind of context item is named on screen. */
export function kindName(kind: string): string {
  return ({
    systemPrompt: 'System prompt', toolDefinition: 'Tool definition', hiddenOverhead: 'Hidden overhead', systemReminder: 'Injected text',
    userText: 'User', assistantText: 'Assistant', thinking: 'Thinking', toolCall: 'Tool call', toolResult: 'Tool result', image: 'Image'
  } as Record<string, string>)[kind] ?? 'Other'
}

/** ContextCompactionTrigger.label, and ContextCompactionDetails.summary. */
const triggerLabels: Record<string, string> = {
  threshold: 'Provider auto-compaction', 'warm-idle': 'Idle, before the cache expired', 'cold-resume': 'Resume after the cache expired',
  'model-switch': 'Model switch', manual: 'Manual'
}
function compactionSummary(event: TokenUsageSummary['contextCompactions'][number]): string {
  const automatic = event.trigger !== 'manual'
  const parts = [automatic ? 'Automatic' : 'Requested with /compact']
  if (automatic) parts.push(triggerLabels[event.trigger] ?? event.trigger)
  if (event.preTokens != null && event.postTokens != null) parts.push(`${format(event.preTokens)} → ${format(event.postTokens)} tokens`)
  else if (event.preTokens != null) parts.push(`from ${format(event.preTokens)} tokens`)
  const details = parts.join(' · ')
  return event.succeeded === false ? 'Compaction failed · ' + details : details
}

const turnTime = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' })
const providerNames: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }

export type TokenStatsActions = {
  selectSection: (section: string) => void
  showRawInput: (target: RawInputTarget) => void
  done: () => void
}

/** TokenStatsView inside the board's sheet. `data` is undefined until the first read finishes. */
export function tokenStatsTree(taskTitle: string, data: TokenStatsData | undefined, section: string, actions: TokenStatsActions,
  presented: boolean): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const loaded = data !== undefined
  const summary = data?.summary
  const waste = data?.waste
  const hasOverview = summary !== undefined && (summary.totalTokens > 0 || summary.callUsage.available)
  const map = waste?.available ? waste : undefined

  const text = (value: string, props: Record<string, unknown> = {}) => b.node('Text', { text: value, ...props })
  const tokens = (value: string, testID?: string) => text(value, { size: 11, weight: 'medium', monospacedDigits: true, testID })
  const detail = (value: string, testID?: string) => text(value, { size: 10, color: 'secondary', lineLimit: 1, testID })
  const name = (value: string, testID?: string) => text(value, { size: 11, lineLimit: 1, testID })
  const bar = (share: Bar) => b.node('Stack', { width: 72 }, [b.node('Meter', { fraction: share.fraction, color: share.color, thickness: 6, trackOpacity: 0.07, minFill: 2 })])
  const row = (testID: string, children: PluginNode[], align?: string) => b.node('Stack', { axis: 'h', spacing: 8, align, group: true, testID }, children)
  const list = (children: PluginNode[]) => b.node('Stack', { axis: 'v', spacing: 6, align: 'leading' }, children)
  const header = (title: string, caption: string) => b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
    text(title, { size: 12, weight: 'semibold' }), text(caption, { size: 10, color: 'tertiary' })
  ])
  const spacer = () => b.node('Spacer', { minLength: 8 })

  function overview(): PluginNode[] {
    if (!hasOverview) {
      return loaded ? [text('No tokens recorded for this task yet.', { size: 12, color: 'secondary', testID: `${id}-empty` })] : []
    }
    const usage = summary.callUsage
    const totals: PluginNode[] = []
    if (usage.available) {
      const headlines = [
        { key: 'final-transcript', label: 'Final transcript size', value: format(usage.finalTranscriptTokens) },
        { key: 'total-sent', label: 'Total sent (incl. subagents)', value: format(usage.totalSentTokens) }
      ]
      if (usage.totalTokensExcludingCacheReads != null) {
        headlines.push({ key: 'excluding-cache', label: 'Excluding cache reads (incl. subagents)', value: format(usage.totalTokensExcludingCacheReads) })
      }
      const main = usage.mainAgent.tokensExcludingCacheReads, subs = usage.subagents.tokensExcludingCacheReads
      const subagents = usage.subagents
      totals.push(b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, [
        b.node('Stack', { axis: 'h', spacing: 28, align: 'top' }, headlines.map(headline => b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
          text(headline.label, { size: 10, color: 'tertiary' }),
          text(headline.value, { size: 22, weight: 'semibold', design: 'rounded', testID: `${id}-${headline.key}` })
        ]))),
        ...(main != null && subs != null
          ? [text(`Excluding cache reads: ${format(main)} main agent · ${format(subs)} subagents`, { size: 11, color: 'secondary', testID: `${id}-excluding-cache-split` })]
          : []),
        text(`${usage.totalCalls} model ${usage.totalCalls === 1 ? 'call' : 'calls'} · ${usage.mainAgent.calls} main, ${subagents.calls} across ${plural(subagents.count, 'subagent', 'subagents')}`,
          { size: 11, color: 'secondary', testID: `${id}-total-calls` }),
        text(`Output ${format(usage.totalOutputTokens)}`, { size: 11, color: 'secondary', testID: `${id}-output` }),
        b.node('Divider'),
        text('Main agent turns', { size: 10, weight: 'semibold', color: 'tertiary' })
      ]))
    } else {
      totals.push(text('Call-level stats are not recorded for this task yet.', { size: 10, color: 'tertiary', testID: `${id}-calls-unavailable` }))
    }
    // A private recovery turn counts toward the total with no visible row; the modal says so.
    const turnsTotal = summary.turns.reduce((sum, turn) => sum + turn.totalTokens, 0)
    totals.push(text(format(summary.totalTokens), { size: 30, weight: 'semibold', design: 'rounded', testID: `${id}-total` }))
    totals.push(text(`tokens across ${plural(summary.turns.length, 'turn', 'turns')}`, { size: 11, color: 'secondary' }))
    if (turnsTotal !== summary.totalTokens) {
      totals.push(text('Includes tokens from private turns not shown below.', { size: 10, color: 'tertiary', testID: `${id}-hidden-turns-note` }))
    }
    const buckets = [
      ['Input', summary.usage.inputTokens], ['Output', summary.usage.outputTokens],
      ['Cache read', summary.usage.cacheReadTokens], ['Cache write', summary.usage.cacheCreationTokens]
    ] as const
    totals.push(b.node('Stack', { axis: 'h', spacing: 18 }, buckets.map(([label, value]) => b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
      text(label, { size: 10, color: 'tertiary' }), text(format(value), { size: 13, weight: 'medium' })
    ]))))
    summary.contextCompactions.forEach((event, index) => {
      totals.push(text(compactionSummary(event), { size: 10, color: 'secondary', wrap: true, testID: `${id}-compaction-${index}` }))
    })
    summary.promptCacheMisses.forEach((miss, index) => {
      totals.push(text(`Resume cache miss · Cache read ${format(miss.cacheReadTokens)} tokens · cache rewritten with ${format(miss.cacheWriteTokens)} tokens`,
        { size: 10, color: 'secondary', wrap: true, testID: `${id}-resume-cache-miss-${index}` }))
    })

    const scrolled: PluginNode[] = []
    // Providers report usage once per turn, so a turn counts toward every tool that ran in it.
    if (summary.tools.length) {
      scrolled.push(b.node('Stack', { axis: 'v', spacing: 6, align: 'leading' }, [
        text('By tool, skill and MCP', { size: 12, weight: 'semibold' }),
        text('Cost of the turns each ran in; turns with several tools count toward each.', { size: 10, color: 'tertiary' }),
        ...summary.tools.map(tool => row(`${id}-tool-${tool.id}`, [
          name(tool.id), spacer(), text(plural(tool.turnCount, 'turn', 'turns'), { size: 10, color: 'tertiary' }), tokens(format(tool.totalTokens))
        ], 'baseline'))
      ]))
    }
    scrolled.push(b.node('Stack', { axis: 'v', spacing: 6, align: 'leading' }, [
      text('By turn', { size: 12, weight: 'semibold' }),
      ...summary.turns.map(turn => {
        const recorded = Date.parse(turn.recordedAt)
        return b.node('Stack', { axis: 'v', spacing: 2, align: 'leading', group: true, testID: `${id}-turn-${turn.id}` }, [
          b.node('Stack', { axis: 'h', spacing: 8, align: 'baseline' }, [
            text(Number.isFinite(recorded) ? turnTime.format(recorded) : turn.recordedAt, { size: 11 }),
            text(providerNames[turn.provider] ?? turn.provider, { size: 10, color: 'tertiary' }),
            spacer(), tokens(format(turn.totalTokens))
          ]),
          ...(turn.tools.length ? [text(turn.tools.join(' · '), { size: 10, color: 'secondary', lineLimit: 2 })] : [])
        ])
      })
    ]))
    return [
      b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, totals),
      b.node('Divider'),
      b.keyed(`${id}-overview`, 'Scroll', { spacing: 18, maxHeight: 320, testID: `${id}-overview` }, scrolled)
    ]
  }

  /** A map section, or why there is no map: the providers log requests only as a conversation runs. */
  function mapSection(content: (map: TokenWasteReport) => PluginNode[]): PluginNode[] {
    if (map) return [b.keyed(`${id}-map-${section}`, 'Scroll', { spacing: 18, height: 420, testID: `${id}-map` }, content(map))]
    return loaded ? [text("No request log for this task yet. Claude Code and Codex write one to their session files, and OpenCode's turns save their session's messages, as the conversation runs.",
      { size: 12, color: 'secondary', testID: `${id}-map-unavailable` })] : []
  }

  const agentLabel = (map: TokenWasteReport, agent: string) => map.agents.find(candidate => candidate.id === agent)?.label ?? agent

  function wasters(map: TokenWasteReport): PluginNode[] {
    const largest = map.wasters[0]?.tokens ?? 0
    const out = [list([
      header('Largest items', 'Ranked by the tokens each item added. ×N is how many requests carried it; show one to read its full text.'),
      ...map.wasters.map((item, index) => {
        const prefix = `${id}-waster-${index}`
        return row(prefix, [
          bar(shareBar(item.tokens, largest)),
          b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
            b.node('Stack', { axis: 'h', spacing: 6 }, [
              text(item.label, { size: 11, weight: 'medium', lineLimit: 1, testID: `${prefix}-label` }),
              text(kindName(item.kind), { size: 9, color: 'tertiary' }),
              ...(!item.inFinalTranscript ? [text('removed by compaction', { size: 9, color: 'orange', testID: `${prefix}-removed` })] : [])
            ]),
            detail(item.preview)
          ]),
          spacer(), detail(`×${item.requests}`, `${prefix}-requests`), tokens(format(item.tokens), `${prefix}-tokens`),
          b.node('Button', { style: 'bordered', controlSize: 'small', testID: `${prefix}-show`, help: 'Show the full text the model received' },
            [text('Show')], event => { if (event === 'onPress') actions.showRawInput({ agent: item.agent, item: item.item, inFinalTranscript: item.inFinalTranscript }) }, ['onPress'])
        ])
      })
    ])]
    if (map.duplicates.length) {
      out.push(list([
        header('Repeated results', 'Tool results whose text was sent more than once in the same agent.'),
        ...map.duplicates.map((duplicate, index) => row(`${id}-duplicate-${index}`, [
          name(duplicate.label), detail(`${duplicate.copies} copies of ${format(duplicate.tokensPerCopy)}`, `${id}-duplicate-${index}-copies`),
          spacer(), tokens(format(duplicate.wastedTokens), `${id}-duplicate-${index}-wasted`)
        ]))
      ]))
    }
    if (map.cacheMisses.length) {
      out.push(list([
        header('Cache misses', "Requests that re-sent most of the previous request's context without the prompt cache, paying for it again."),
        ...map.cacheMisses.map((miss, index) => row(`${id}-cache-miss-${index}`, [
          text(`Request ${miss.request}`, { size: 11, testID: `${id}-cache-miss-${index}-request` }),
          detail(`${agentLabel(map, miss.agent)} · ${format(miss.contextTokens)} in context`),
          spacer(), tokens(format(miss.rewrittenTokens), `${id}-cache-miss-${index}-rewritten`)
        ]))
      ]))
    }
    return out
  }

  function measuredTools(map: TokenWasteReport): PluginNode[] {
    const largest = map.tools[0]?.totalTokens ?? 0
    const out = [list([
      header('Tools', "Tokens each tool's calls and results added to the context, across every agent."),
      ...map.tools.map(tool => {
        const prefix = `${id}-measured-tool-${tool.id}`
        return row(prefix, [
          bar(shareBar(tool.totalTokens, largest)), name(tool.id), spacer(),
          detail(`${plural(tool.calls, 'call', 'calls')} · largest ${format(tool.largestResultTokens)} · average ${format(tool.averageResultTokens)}`, `${prefix}-calls`),
          tokens(format(tool.totalTokens), `${prefix}-total`)
        ])
      })
    ])]
    if (map.servers.length) {
      out.push(list([
        header('MCP servers', "What each server's calls added, and what its tool definitions cost on every request."),
        ...map.servers.map(server => {
          const prefix = `${id}-server-${server.id}`
          return row(prefix, [
            name(server.id), spacer(),
            detail(`${server.tools} tools · ${server.calls} calls · definitions ${format(server.definitionTokens)}`, `${prefix}-detail`),
            tokens(format(server.totalTokens), `${prefix}-total`)
          ])
        })
      ]))
    }
    return out
  }

  function overhead(map: TokenWasteReport): PluginNode[] {
    const largest = map.overhead[0]?.tokens ?? 0
    return [
      list([
        header('Sent with every request', 'The system prompt and tool definitions each main agent carries, whatever the conversation does.'),
        ...map.overhead.map((entry, index) => {
          const prefix = `${id}-overhead-${index}`
          return row(prefix, [
            bar(shareBar(entry.tokens, largest)), name(entry.label, `${prefix}-label`), spacer(),
            detail(entry.everyRequest ? '× every request' : `×${entry.requests}`, `${prefix}-requests`), tokens(format(entry.tokens), `${prefix}-tokens`)
          ])
        })
      ]),
      list([
        header('Agents', "Each agent's own requests, everything they sent, and the size of its final transcript."),
        ...map.agents.map(agent => {
          const prefix = `${id}-agent-${agent.id}`
          return row(prefix, [
            name(agent.label), spacer(),
            detail(`${agent.requests} requests · final ${format(agent.finalTranscriptTokens)}${agent.compactions > 0 ? ` · ${agent.compactions} compacted` : ''}`, `${prefix}-detail`),
            tokens(format(agent.sentTokens), `${prefix}-sent`)
          ])
        })
      ])
    ]
  }

  const body = section === 'wasters' ? mapSection(wasters) : section === 'tools' ? mapSection(measuredTools)
    : section === 'overhead' ? mapSection(overhead) : overview()

  const content = b.node('Stack', { axis: 'v', spacing: 14, align: 'leading', group: true, testID: id, width: 672, padding: 24 }, [
    b.node('Stack', { axis: 'h', align: 'top', fillWidth: true }, [
      b.node('Stack', { axis: 'v', spacing: 4, align: 'leading' }, [
        text('Token stats', { size: 19, weight: 'semibold', design: 'rounded', testID: `${id}-title` }),
        text(taskTitle, { size: 12, color: 'secondary', lineLimit: 2, testID: `${id}-task-title` })
      ]),
      b.node('Spacer'),
      b.node('Button', { style: 'bordered', disabled: !waste?.available, testID: `${id}-raw-input-button`, help: 'Open the full input the model was sent, item by item' },
        [b.node('Label', { text: 'View raw input…', icon: 'doc.text.magnifyingglass' })],
        event => { if (event === 'onPress') actions.showRawInput({ inFinalTranscript: true }) }, ['onPress'])
    ]),
    b.node('ChoiceBar', {
      options: sections.map(option => ({ ...option, testID: `${id}-section-${option.value}` })), selected: section, testID: `${id}-sections`
    }, [], (event, value) => { if (event === 'onChange' && value) actions.selectSection(value) }, ['onChange']),
    ...body,
    b.node('Stack', { axis: 'h', fillWidth: true }, [
      b.node('Spacer'),
      b.node('Button', { style: 'prominent', shortcut: 'default', testID: `close-${id}-button`, help: 'Done' }, [text('Done')],
        event => { if (event === 'onPress') actions.done() }, ['onPress'])
    ])
  ])
  // The board's sheet: a Modal over an empty presenter, the content padding itself.
  const tree = b.node('Modal', { isPresented: presented, inset: 0, spacing: 0, label: 'Token stats' }, [b.node('Stack', { width: 0, height: 0 }), content],
    event => { if (event === 'onDismiss') actions.done() }, ['onDismiss'])
  return { tree, builder: b }
}
