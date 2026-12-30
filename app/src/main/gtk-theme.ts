/**
 * The Linux app's GTK theme. GTK draws the app's hover hints, dialogs and text menus from the
 * theme the desktop names (adw-gtk3, Yaru, ...), so the app pins GTK's built-in one, as the GTK app
 * does (playhouse_gtk_pin_theme), in the appearance saved when it starts. GTK 3 takes a pinned
 * theme only from GTK_THEME, and Electron has no way to have it load another variant later, so a
 * new appearance reaches GTK's own dialogs at the next launch. The variable stays set, since GTK
 * reads it again when the desktop's theme changes. It is the app's alone: `desktopEnvironment` and
 * `openOnDesktop` keep it from what the app starts (a file manager is asked over D-Bus, which
 * passes no environment). One the user set themselves, GTK's debugging
 * override, still wins.
 */
let pinned: string | undefined
let opening = 0

/** Call before the app is ready: GTK loads its theme as Electron opens the display. */
export function pinGTKTheme(appearance: 'dark' | 'light') {
  if (process.platform !== 'linux' || process.env.GTK_THEME) return
  pinned = appearance === 'dark' ? 'Adwaita:dark' : 'Adwaita'
  process.env.GTK_THEME = pinned
}

/** The app's environment without its pinned theme, for a program the user runs in it. */
export function desktopEnvironment(): NodeJS.ProcessEnv {
  const environment = { ...process.env }
  if (pinned) delete environment.GTK_THEME
  return environment
}

/** Opens a link or file in another app (`open` calls Electron's shell), which keeps the desktop's theme. */
export async function openOnDesktop<T>(open: () => Promise<T>): Promise<T> {
  if (!pinned) return open()
  opening++
  delete process.env.GTK_THEME
  try { return await open() } finally { if (--opening === 0) process.env.GTK_THEME = pinned }
}
