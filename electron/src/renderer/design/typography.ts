/**
 * Atom fonts, as AtomFont builds them natively: a text style, or a size, weight and design
 * (13 points and regular weight when only one is given). On Linux the bundled Inter gets SF Pro's
 * size-dependent tracking from the same metrics.json the GTK app reads (PHBundledFonts).
 */
import metrics from '../../../../Playhouse/Resources/LinuxFonts/metrics.json'

export type FontProps = { size?: number; weight?: string; design?: string; textStyle?: string; monospacedDigits?: boolean }

export const textStyles: Record<string, { size: number; weight?: string }> = {
  largeTitle: { size: 26 }, title: { size: 22 }, title2: { size: 17 }, title3: { size: 15 },
  headline: { size: 13, weight: 'bold' }, subheadline: { size: 11 }, body: { size: 13 }, callout: { size: 12 },
  footnote: { size: 10 }, caption: { size: 10 }, caption2: { size: 10 }
}

export const weights: Record<string, number> = { regular: 400, medium: 500, semibold: 600, bold: 700 }

let platform = 'darwin'
/** Set once at startup from the preload's platform. */
export function setTypographyPlatform(value: string) { platform = value }

/** SF Pro's tracking in pixels per character at `size` and `weight`, which Inter needs on Linux. */
export function tracking(size: number, weight = 'regular'): number {
  if (platform !== 'linux') return 0
  const table = metrics.regularTracking
  let ems = table[table.length - 1][1]
  if (size <= table[0][0]) ems = table[0][1]
  else {
    for (let index = 1; index < table.length; index++) {
      const [lower, upper] = [table[index - 1], table[index]]
      if (size <= upper[0]) { ems = lower[1] + (upper[1] - lower[1]) * (size - lower[0]) / (upper[0] - lower[0]); break }
    }
  }
  const extra = (metrics.weightTracking as Record<string, number>)[weight] ?? 0
  return (ems + extra) * size
}

/**
 * SF Pro's line heights where they are not 1.193 em rounded up (--ph-line-height), measured from
 * SwiftUI's Text: AppKit rounds the ascent and descent separately. The same for every weight and SF Mono.
 */
const lineHeights: Record<number, number> = {
  10: 13, 15: 19, 16: 19, 17: 20, 18: 21, 21: 25, 22: 26, 23: 27, 24: 28, 25: 29, 26: 30, 27: 32, 28: 33, 29: 34, 30: 35, 32: 38
}

/**
 * The --ph-line-height for text of `size`. Descendants inherit it, so whatever sets a font size
 * (fontStyle, or a control's own CSS) sets this beside it.
 */
export function lineHeight(size: number): string { return lineHeights[size] ? `${lineHeights[size]}px` : 'round(up, 1.193em, 1px)' }

/**
 * The CSS declarations for an atom's font, or '' when it sets none and inherits the surrounding
 * font. `fallbackSize` is the size the native view uses when a weight or design is given alone.
 */
export function fontStyle(props: FontProps, fallbackSize = 13): string {
  const style = props.textStyle ? textStyles[props.textStyle] : undefined
  if (!style && props.size == null && props.weight == null && props.design == null && !props.monospacedDigits) return ''
  const size = style?.size ?? props.size ?? fallbackSize
  const weight = props.weight ?? style?.weight ?? 'regular'
  const parts = [`font-size:${size}px`, `font-weight:${weights[weight] ?? 400}`]
  parts.push(`--ph-line-height:${lineHeight(size)}`)
  if (props.design === 'monospaced') parts.push('font-family:var(--ph-font-monospaced)')
  else if (props.design === 'rounded') parts.push('font-family:var(--ph-font-rounded)')
  if (props.monospacedDigits) parts.push('font-variant-numeric:tabular-nums')
  const letter = props.design === 'monospaced' ? 0 : tracking(size, weight)
  if (letter) parts.push(`letter-spacing:${letter.toFixed(3)}px`)
  return parts.join(';')
}
