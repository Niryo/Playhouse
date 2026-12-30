/**
 * The window's theme: the system's by default, or a light or dark override on the document root.
 * tokens.css resolves every color with light-dark() against the root's color-scheme, so setting
 * it here repaints everything at once. The native app saves only light or dark (settings
 * set-appearance); 'system' is the state before settings load and the Electron default.
 */
export type Theme = 'system' | 'light' | 'dark'
export type Platform = 'darwin' | 'linux' | 'other'

export function applyTheme(theme: Theme, root: HTMLElement = document.documentElement) {
  if (theme === 'system') {
    delete root.dataset.theme
    root.style.colorScheme = ''
  } else {
    root.dataset.theme = theme
    root.style.colorScheme = theme
  }
}

/** The theme the root resolves to now: its override, else the system's. */
export function resolvedTheme(root: HTMLElement = document.documentElement): 'light' | 'dark' {
  const theme = root.dataset.theme
  if (theme === 'light' || theme === 'dark') return theme
  return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'
}

/** The platform startDesign marked on the root (the preload's process.platform). */
export function currentPlatform(root: HTMLElement = document.documentElement): Platform {
  const value = root.dataset.platform
  return value === 'darwin' || value === 'linux' ? value : 'other'
}

/** Marks the platform on the root, so fonts.css picks Linux's bundled fonts. */
export function applyPlatform(platform: string, root: HTMLElement = document.documentElement): Platform {
  const value: Platform = platform === 'darwin' || platform === 'linux' ? platform : 'other'
  root.dataset.platform = value
  return value
}
