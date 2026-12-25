/**
 * A catalog page rendered by the daemon's plugin runtime (plugin.render). The runtime lives only
 * for one request, so the page keeps the events its atoms raised and replays them in order on each
 * render: the same tree a live plugin reaches. An event is addressed by the raising atom's testID,
 * as `plugin render --event` addresses it; an atom without one cannot be replayed and is reported.
 */
import type { CatalogRender } from '../../api'
import { setDispatch } from '../atoms/common'
import type { PluginNode, RenderResult } from '../atoms/types'

import { setContainers } from '../atoms/state.svelte'

export class CatalogPage {
  result = $state<RenderResult | undefined>()
  failure = $state('')
  notice = $state('')
  events: string[] = []
  private generation = 0

  constructor(readonly page: string, initialEvents: string[] = []) {
    this.events = [...initialEvents]
  }

  async render() {
    const generation = ++this.generation
    try {
      const result = await window.playhouse.renderCatalog(this.page, this.events) as CatalogRender
      if (generation !== this.generation) return
      this.result = result as unknown as RenderResult
      setContainers(result.containerAtoms)
      this.failure = ''
    } catch (error) {
      if (generation !== this.generation) return
      this.failure = String((error as Error)?.message ?? error)
    }
  }

  /** The dispatch atoms on this page raise their events through. */
  dispatch = (node: PluginNode, event: string, value?: string) => {
    const testID = node.props?.testID
    if (typeof testID !== 'string' || !testID) {
      this.notice = `<${node.type}> ${event} has no testID to replay it by.`
      return
    }
    this.notice = ''
    // The bridge replays at most 2000 interactions (maxCatalogEvents); past that the page starts over.
    if (this.events.length >= 2000) {
      this.events = []
      this.notice = 'The page reached its interaction limit and started over.'
    }
    this.events.push(value == null ? `${testID}:${event}` : `${testID}:${event}:${value}`)
    void this.render()
  }

  /** Makes this page the dispatch target of the atoms rendered below the calling component. */
  provide() { setDispatch(this.dispatch) }
}

/** The node whose testID is `id`, depth first. */
export function findNode(node: PluginNode, id: string): PluginNode | undefined {
  if (node.props?.testID === id) return node
  for (const child of node.children ?? []) {
    const found = findNode(child, id)
    if (found) return found
  }
  return undefined
}
