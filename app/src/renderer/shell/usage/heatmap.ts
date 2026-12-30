/**
 * The usage heatmaps (TokenUsageHeatmap and CPUUsageHeatmap in PlayhouseCore) and the number
 * formats Token Stats and the raw input sheet show: a token count warms from a pale green at zero
 * through orange to red at the configured ceiling, and a CPU load fills its bar up to the ceiling.
 */

/** TokenUsageHeatmap.defaultColorMax: twenty million tokens. */
export const defaultTokenColorMax = 20_000_000

/** HSB (each 0...1) as #RRGGBB, as SwiftUI's Color(hue:saturation:brightness:) resolves in sRGB. */
export function hsbHex(hue: number, saturation: number, brightness: number): string {
  const sector = (((hue % 1) + 1) % 1) * 6
  const index = Math.floor(sector)
  const fraction = sector - index
  const p = brightness * (1 - saturation)
  const q = brightness * (1 - saturation * fraction)
  const t = brightness * (1 - saturation * (1 - fraction))
  const [r, g, b] = [
    [brightness, t, p], [q, brightness, p], [p, brightness, t], [p, q, brightness], [t, p, brightness], [brightness, p, q]
  ][index % 6]
  const channel = (value: number) => Math.round(Math.min(1, Math.max(0, value)) * 255).toString(16).padStart(2, '0').toUpperCase()
  return `#${channel(r)}${channel(g)}${channel(b)}`
}

/** TokenUsageHeatmap.color: the counter's (and a share bar's) color against `max`; a non-positive max reads as the default. */
export function tokenColor(tokens: number, max: number): string {
  const ceiling = max > 0 ? max : defaultTokenColorMax
  const fraction = Math.min(1, Math.max(0, tokens / ceiling))
  return hsbHex(0.33 * (1 - fraction), 0.45 + 0.45 * fraction, 0.80)
}

const trimmed = (value: number) => {
  const text = value.toFixed(1)
  return text.endsWith('.0') ? text.slice(0, -2) : text
}

/** TokenUsageHeatmap.compact: 842, 12.4K, 273K, 1.2M. */
export function compact(tokens: number): string {
  if (tokens < 1_000) return String(Math.max(0, tokens))
  if (tokens < 100_000) return `${trimmed(tokens / 1_000)}K`
  if (tokens < 999_500) return `${Math.round(tokens / 1_000)}K`
  return `${trimmed(tokens / 1_000_000)}M`
}

/** TokenUsageHeatmap.label: a task recorded before call-level usage. */
export function legacyLabel(tokens: number): string {
  if (tokens === 0) return 'No tokens used yet'
  if (tokens < 1_000) return `${tokens} tokens used`
  if (tokens < 1_000_000) return `${Math.floor(tokens / 1_000)}K tokens used`
  return `${(tokens / 1_000_000).toFixed(1)}M tokens used`
}

/** CPUUsageHeatmap.defaultColorMax: one fully busy core per logical CPU. */
export function defaultCPUColorMax(): number {
  return Math.max(1, navigator.hardwareConcurrency || 1) * 100
}

/** CPUUsageHeatmap.fraction: how much of the bar a load fills. */
export function cpuFraction(percent: number, max: number): number {
  const ceiling = max > 0 ? max : defaultCPUColorMax()
  return Math.min(1, Math.max(0, percent / ceiling))
}

/** CPUUsageHeatmap.label: "CPU 37%". */
export const cpuLabel = (percent: number) => `CPU ${Math.round(percent)}%`

const grouped = new Intl.NumberFormat(undefined, { maximumFractionDigits: 0 })
/** An integer with the locale's grouping (IntegerFormatStyle grouping automatic): 3,680. */
export const format = (value: number) => grouped.format(value)

export const plural = (count: number, one: string, many: string) => `${count} ${count === 1 ? one : many}`
