/**
 * The colors an atom prop may name (AtomColor): primary, secondary, tertiary, accent, themeAccent,
 * text, panel, window, input, control, clear, white, black, gray, red, green, orange, yellow,
 * blue, purple, or #RRGGBB. Each resolves to a tokens.css custom property, so it follows the theme.
 */
const named: Record<string, string> = {
  primary: 'var(--ph-color-primary)', secondary: 'var(--ph-color-secondary)', tertiary: 'var(--ph-color-tertiary)',
  accent: 'var(--ph-color-accent)', themeAccent: 'var(--ph-color-theme-accent)', text: 'var(--ph-color-text)',
  panel: 'var(--ph-color-panel)', window: 'var(--ph-color-window)', input: 'var(--ph-color-input)',
  control: 'var(--ph-color-control)', clear: 'transparent', white: 'var(--ph-color-white)', black: 'var(--ph-color-black)',
  gray: 'var(--ph-color-gray)', red: 'var(--ph-color-red)', green: 'var(--ph-color-green)', orange: 'var(--ph-color-orange)',
  yellow: 'var(--ph-color-yellow)', blue: 'var(--ph-color-blue)', purple: 'var(--ph-color-purple)'
}

/** The CSS color for a prop's color name, at `opacity` when given; undefined for no or an unknown name. */
export function color(name: unknown, opacity?: number): string | undefined {
  if (typeof name !== 'string') return opacity == null ? undefined : `color-mix(in srgb, var(--ph-color-primary) ${opacity * 100}%, transparent)`
  const value = named[name] ?? (/^#[0-9a-fA-F]{6}$/.test(name) ? name : undefined)
  if (!value) return undefined
  if (opacity == null || opacity >= 1) return value
  return `color-mix(in srgb, ${value} ${Math.max(0, opacity) * 100}%, transparent)`
}

/** A fill or stroke: the named color (primary when only an opacity is given) at its opacity. */
export function paint(name: unknown, opacity: unknown): string | undefined {
  if (name == null && opacity == null) return undefined
  return color(name ?? 'primary', typeof opacity === 'number' ? opacity : undefined)
}
