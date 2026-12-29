/**
 * The props every atom takes (AtomCommon): accessibility (testID, label, value, hint, help,
 * decorative) and frame (width, height, min and max sizes, fills, padding, opacity, scale…),
 * applied in the native modifier order (atomFrame): edge paddings inside the fixed and minimum
 * size, the size, the stretch, then the outer padding, opacity and scale.
 *
 * A fill or max size stretches along the parent stack's axis, which each Stack hands its
 * children through context (setParentAxis), as SwiftUI's flexible frames grow in their stack.
 */
import { getContext, setContext } from 'svelte'
import type { Dispatch } from './types'

export type Axis = 'v' | 'h' | 'z'
const AXIS = Symbol('ph-parent-axis')
const DISPATCH = Symbol('ph-dispatch')
const GROUPED = Symbol('ph-grouped-section')

export function setParentAxis(axis: Axis) { setContext(AXIS, axis) }
export function parentAxis(): Axis { return getContext<Axis>(AXIS) ?? 'v' }
/** Whether an atom sits in a grouped form's section, whose switches are mini as the grouped form style draws them. */
export function setGroupedSection() { setContext(GROUPED, true) }
export function inGroupedSection(): boolean { return getContext<boolean>(GROUPED) ?? false }
export function setDispatch(dispatch: Dispatch) { setContext(DISPATCH, dispatch) }
export function getDispatch(): Dispatch { return getContext<Dispatch>(DISPATCH) ?? (() => {}) }
const LINKS = Symbol('ph-link-opener')
/** What a Link atom does when activated: the app's trees open it in the browser; without one (the catalog) links are inert. */
export function setLinkOpener(open: (url: string) => void) { setContext(LINKS, open) }
export function linkOpener(): ((url: string) => void) | undefined { return getContext<(url: string) => void>(LINKS) }

const num = (value: unknown): number | undefined => typeof value === 'number' && Number.isFinite(value) ? value : undefined
const px = (value: number) => `${+value.toFixed(3)}px`

const alignments: Record<string, [string, string]> = {
  center: ['center', 'center'], leading: ['flex-start', 'center'], trailing: ['flex-end', 'center'],
  top: ['center', 'flex-start'], bottom: ['center', 'flex-end'], topLeading: ['flex-start', 'flex-start'],
  topTrailing: ['flex-end', 'flex-start'], bottomLeading: ['flex-start', 'flex-end'], bottomTrailing: ['flex-end', 'flex-end']
}

/** [justify-content, align-items] of a row placing content at a frame alignment name. */
export function frameAlignment(name: unknown, fallback = 'center'): [string, string] {
  return alignments[typeof name === 'string' ? name : fallback] ?? alignments.center
}

export type FrameOptions = {
  /** The parent stack's axis, for fills and max sizes. */
  axis?: Axis
  /** False when the atom sizes itself (a Button applies its frame inside its bezel). */
  frame?: boolean
  /** The alignment a stretched or fixed frame places the content at when frameAlign is unset. */
  stretchAlignment?: string
  /** A surfaced Stack's minimum size frames its outer padding too (AtomStack.surfaced). */
  minIncludesPadding?: boolean
}

/**
 * The CSS declarations for the common frame props. The root it styles lays its content out as a
 * flex row, so a fixed or stretched frame places the content at frameAlign as SwiftUI's frame does.
 */
export function frameStyle(props: Record<string, any> = {}, options: FrameOptions = {}): string {
  const axis = options.axis ?? 'v'
  const out: string[] = []
  if (options.frame !== false) {
    const width = num(props.width), height = num(props.height)
    const outer = num(props.padding) ?? 0
    const paddingTop = (num(props.paddingY) ?? 0) + (num(props.paddingTop) ?? 0) + outer
    const paddingBottom = (num(props.paddingY) ?? 0) + (num(props.paddingBottom) ?? 0) + outer
    const paddingLeft = (num(props.paddingX) ?? 0) + (num(props.paddingLeading) ?? 0) + outer
    const paddingRight = (num(props.paddingX) ?? 0) + (num(props.paddingTrailing) ?? 0) + outer
    if (paddingTop || paddingBottom || paddingLeft || paddingRight)
      out.push(`padding:${px(paddingTop)} ${px(paddingRight)} ${px(paddingBottom)} ${px(paddingLeft)}`)
    // The fixed size frames the inner paddings; the outer padding adds to it.
    if (width != null) out.push(`width:${px(width + 2 * outer)}`, 'flex-shrink:0')
    if (height != null) out.push(`height:${px(height + 2 * outer)}`)
    const minPadding = options.minIncludesPadding ? 0 : 2 * outer
    if (num(props.minWidth) != null) out.push(`min-width:${px(num(props.minWidth)! + minPadding)}`)
    if (num(props.minHeight) != null) out.push(`min-height:${px(num(props.minHeight)! + minPadding)}`)
    const stretchWidth = props.fillWidth === true || num(props.maxWidth) != null
    const stretchHeight = props.fillHeight === true || num(props.maxHeight) != null
    if (num(props.maxWidth) != null) out.push(`max-width:${px(num(props.maxWidth)! + 2 * outer)}`)
    if (num(props.maxHeight) != null) out.push(`max-height:${px(num(props.maxHeight)! + 2 * outer)}`)
    if (stretchWidth) out.push(axis === 'h' ? 'flex:1 1 0;min-width:0' : axis === 'z' ? 'justify-self:stretch;width:100%' : 'align-self:stretch')
    if (stretchHeight) out.push(axis === 'v' ? 'flex:1 1 0;min-height:0' : 'align-self:stretch')
    if (width != null || height != null || stretchWidth || stretchHeight) {
      const fallback = options.stretchAlignment ?? (props.fillWidth === true ? 'leading' : 'center')
      const [justify, align] = frameAlignment(props.frameAlign, fallback)
      out.push(`--ph-frame-justify:${justify}`, `--ph-frame-align:${align}`)
    }
  }
  if (num(props.opacity) != null) out.push(`opacity:${num(props.opacity)}`)
  if (num(props.scale) != null) out.push(`transform:scale(${num(props.scale)})`)
  if (props.fixedSize === true) out.push('flex-shrink:0;white-space:nowrap')
  if (num(props.layoutPriority) != null && num(props.layoutPriority)! > 0) out.push('flex-shrink:0')
  if (props.passThrough === true) out.push('pointer-events:none')
  return out.join(';')
}

/**
 * The accessibility attributes for the common props, only those the plugin set, as the native
 * AtomAccessibility applies them: testID → data-testid (the native accessibility identifier),
 * label → aria-label, hint → aria-description, value → aria-valuetext where it means something,
 * help → the hover tooltip, decorative → hidden from assistive technology.
 */
export function accessibility(props: Record<string, any> = {}): Record<string, string | boolean | undefined> {
  const attributes: Record<string, string | boolean | undefined> = {}
  if (typeof props.testID === 'string' && props.testID) attributes['data-testid'] = props.testID
  if (typeof props.label === 'string') attributes['aria-label'] = props.label
  if (typeof props.hint === 'string') attributes['aria-description'] = props.hint
  if (typeof props.value === 'string') attributes['data-accessibility-value'] = props.value
  if (typeof props.help === 'string') attributes.title = props.help
  if (props.decorative === true) attributes['aria-hidden'] = 'true'
  // Marks a passThrough atom, whose whole subtree a Card lets clicks through (AtomCard.svelte).
  if (props.passThrough === true) attributes['data-pass-through'] = ''
  return attributes
}

/**
 * The CSS blur that draws as SwiftUI's shadow of `radius`: a CSS blur is twice the Gaussian's
 * standard deviation, and SwiftUI's is a little under its radius (0.945 of it, fitted to the
 * native shadows of radius 8 and 18).
 */
export function shadowBlur(radius: number): number { return +(1.89 * radius).toFixed(1) }

/** Joins CSS declaration strings, skipping empty ones. */
export function css(...parts: (string | false | undefined | null)[]): string {
  return parts.filter(Boolean).join(';')
}

/**
 * Whether a node holds, with no width of its own in between, a child that takes all the width it is
 * offered (a fillWidth atom, or a Meter, StepSlider, TextField, Editor or Scroll, which size
 * themselves against their container's width). Such a stack or section must take the width its parent offers, as SwiftUI
 * proposes it, or the leaf has no width to measure against and sizes to its intrinsic maximum.
 */
export function greedyWidth(node: { type: string; props?: Record<string, any>; children?: any[] }): boolean {
  const prop = node.props ?? {}
  if (num(prop.width) != null || num(prop.maxWidth) != null) return false
  if (prop.fillWidth === true) return true
  if (node.type === 'Stack' && prop.axis === 'h' &&
      node.children?.some(child => child?.type === 'Spacer')) return true
  switch (node.type) {
    case 'Meter': case 'StepSlider': case 'TextField': case 'Editor': case 'Scroll': return true
    case 'Stack': case 'Panel': case 'PressArea': case 'Card': case 'Disclosure':
      return (node.children ?? []).some(child => typeof child === 'object' && child != null && child.type !== '#text' && greedyWidth(child))
    default: return false
  }
}

/**
 * Whether a node grows along each axis when its parent proposes more room, as SwiftUI's flexible
 * views do: a fill or max size, a Spacer along its stack, a Divider or ResizeHandle across it, a
 * Scroll, TextField, Editor, Meter or StepSlider, or a stack holding any of those along that axis.
 */
export function flexibility(node: { type: string; props?: Record<string, any>; children?: any[] }, axis: Axis = 'v'): { width: boolean; height: boolean } {
  const prop = node.props ?? {}
  const fixedWidth = num(prop.width) != null, fixedHeight = num(prop.height) != null
  let width = prop.fillWidth === true || num(prop.maxWidth) != null
  let height = prop.fillHeight === true || num(prop.maxHeight) != null
  switch (node.type) {
    case 'Spacer': width ||= axis === 'h'; height ||= axis === 'v'; break
    case 'Divider': case 'ResizeHandle': width ||= axis !== 'h'; height ||= axis === 'h'; break
    case 'Scroll': width = true; height ||= prop.axis !== 'h'; break
    case 'TextField': case 'Editor': width = true; height ||= node.type === 'Editor'; break
    case 'Meter': case 'StepSlider': case 'Disclosure': width = true; break
    case 'Stack': case 'Panel': case 'PressArea': case 'Card': {
      const inner: Axis = prop.axis === 'h' ? 'h' : prop.axis === 'z' ? 'z' : 'v'
      for (const child of node.children ?? []) {
        if (typeof child !== 'object' || !child || child.type === '#text') continue
        const flex = flexibility(child, inner)
        width ||= flex.width
        height ||= flex.height
      }
    }
  }
  return { width: width && !fixedWidth, height: height && !fixedHeight }
}

/**
 * The accessible name of a control that shows text: its label followed by the text it shows, so
 * the name contains the visible words (WCAG 2.5.3) while still naming the control as the native
 * accessibility label does.
 */
export function visibleName(label: unknown, shown: unknown): string | undefined {
  const text = typeof shown === 'string' ? shown.trim() : ''
  if (typeof label !== 'string' || !label) return text || undefined
  return !text || label.toLowerCase().includes(text.toLowerCase()) ? label : `${label}: ${text}`
}
