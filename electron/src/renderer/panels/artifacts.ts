/**
 * The artifact sidebar's chrome as atom trees (TaskConversationArtifacts): the tab strip and the
 * Hide chevron in the pane's first row, the split handle, the status shown before a preview, and
 * the conversation's Show artifacts handle. The previews themselves are ArtifactPreview.svelte.
 */
import type { Artifact } from '../../api'
import type { PluginNode } from '../atoms/types'
import { TreeBuilder } from '../shell/board/model'

/** TaskConversationView.artifactPaneWidth's default, and the room the conversation keeps beside the pane. */
export const defaultPaneWidth = 420
export const conversationMinimum = 326
export const paneMinimum = 240

/** The pane's width for a panel `available` wide: the saved width within its bounds, or the compact overlay's. */
export function paneGeometry(available: number, saved: number) {
  const maxWidth = Math.max(0, available - conversationMinimum)
  const minWidth = Math.min(paneMinimum, maxWidth)
  const compact = maxWidth < paneMinimum
  return { maxWidth, minWidth, compact, width: compact ? Math.min(defaultPaneWidth, available) : Math.min(Math.max(saved, minWidth), maxWidth) }
}

export type ArtifactActions = { close: () => void; reopen: () => void; copy: (location: string) => void; select: (id: string) => void; hide: () => void; show: () => void; drag: (translation: number) => void; dragEnd: () => void }

/** artifactPane's first row: the scrolling tab strip, then Hide artifacts sidebar. */
export function artifactHeaderTree(artifacts: Artifact[], current: Artifact | undefined, canReopen: boolean, actions: ArtifactActions) {
  const b = new TreeBuilder()
  const tabs = artifacts.map(artifact => {
    const selected = artifact.id === current?.id
    return b.node('Button', { selected, testID: `artifact-tab-${artifact.id.toUpperCase()}`, label: artifact.title }, [
      b.node('Stack', { fill: selected ? 'accent' : undefined, fillOpacity: selected ? 0.17 : undefined, cornerRadius: 6, paddingX: 8, paddingY: 4 }, [
        b.node('Text', { text: artifact.title, weight: selected ? 'semibold' : undefined, lineLimit: 1 })
      ])
    ], () => actions.select(artifact.id), ['onPress'])
  })
  const control = (testID: string, label: string, name: string, action: () => void, detail?: string) =>
    b.node('Button', { emphasis: 3, testID, label, help: detail ? label + '\n' + detail : label, width: 24, height: 26 }, [
      b.node('Icon', { name, size: 12, weight: 'medium' })
    ], action, ['onPress'])
  const location = current?.sourceURL ?? current?.previewPath
  const tree = b.node('Stack', { axis: 'h', spacing: 4, fillWidth: true, paddingTrailing: 8 }, [
    b.node('Scroll', { axis: 'h', directContent: true, testID: 'artifact-tab-strip', height: 34, fillWidth: true }, [
      b.node('Stack', { axis: 'h', spacing: 4, fillWidth: true, frameAlign: 'leading', paddingX: 10, paddingY: 4 }, tabs)
    ]),
    ...(canReopen ? [control('reopen-artifact', 'Reopen closed artifact', 'plus', actions.reopen)] : []),
    ...(location ? [control('copy-artifact', current?.sourceURL ? 'Copy URL' : 'Copy path',
      current?.sourceURL ? 'link' : 'doc.on.doc', () => actions.copy(location), location)] : []),
    control('close-artifact', 'Close artifact', 'xmark', actions.close, current?.title),
    b.node('Button', { emphasis: 3, testID: 'hide-artifacts', label: 'Hide artifacts sidebar', help: 'Hide artifacts sidebar', width: 26, height: 26 }, [
      b.node('Icon', { name: 'chevron.right', size: 10, weight: 'semibold' })
    ], actions.hide, ['onPress'])
  ])
  return { tree, builder: b }
}

/** artifactSplitHandle: the 6-point strip that drags the pane's leading edge. */
export function artifactHandleTree(actions: ArtifactActions) {
  const b = new TreeBuilder()
  const tree = b.node('ResizeHandle', { axis: 'h', testID: 'artifact-resize', label: 'Resize artifacts', width: 6, fillHeight: true }, [],
    (event, value) => event === 'onDrag' ? actions.drag(Number(value ?? 0)) : actions.dragEnd(), ['onDrag', 'onDragEnd'])
  return { tree, builder: b }
}

/** The selected artifact before its preview: Generating… while its turn runs, else Preview unavailable. */
export function artifactStatusTree(generating: boolean): PluginNode {
  const b = new TreeBuilder()
  const text = generating ? 'Generating…' : 'Preview unavailable'
  return b.node('Stack', { spacing: 8, fillWidth: true, fillHeight: true, frameAlign: 'center' }, [
    ...(generating ? [b.node('Spinner')] : []),
    b.node('Text', { text, color: 'secondary', testID: 'artifact-status-message', value: text })
  ])
}

/** The conversation's Show artifacts handle at its top trailing edge, while the pane is hidden. */
export function showArtifactsTree(actions: ArtifactActions) {
  const b = new TreeBuilder()
  const tree = b.node('Stack', { axis: 'h', fillWidth: true, frameAlign: 'trailing', paddingX: 16, paddingY: 5 }, [
    b.node('Button', { emphasis: 3, overhang: true, testID: 'show-artifacts', label: 'Show artifacts sidebar', help: 'Show artifacts sidebar' }, [
      b.node('Stack', { axis: 'h', spacing: 6, fill: 'primary', fillOpacity: 0.06, cornerRadius: 6, stroke: 'primary', strokeOpacity: 0.13, height: 26, paddingX: 9 }, [
        b.node('Icon', { name: 'chevron.left', size: 10, weight: 'semibold' }),
        b.node('Text', { text: 'Artifacts', size: 12, weight: 'medium' })
      ])
    ], actions.show, ['onPress'])
  ])
  return { tree, builder: b }
}
