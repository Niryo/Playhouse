/**
 * The app's own keyboard shortcuts (AppShortcut in Core/Plugins/Runtime/AtomShortcut.swift), in
 * the AtomShortcut spelling the Button atom takes. Each one presses the button it belongs to
 * while that button's view is showing, and the button's hover hint names it at the end, as
 * AtomShortcut.help does: "Create a new task (⌘N)", or "(Ctrl+N)" on Linux, where Ctrl takes
 * Command's place and macOS's Control beside Command is Super.
 */
import { helpNamingShortcut, useShortcut } from '../atoms/controls/control'

export const AppShortcut = {
  newTask: 'cmd+n',
  chat: 'cmd+shift+c',
  doneArchive: 'cmd+shift+d',
  /** Edit ▸ Find on the board: shows and focuses the board search. */
  search: 'cmd+f',
  back: 'cmd+[',
  repositoryPicker: 'cmd+shift+r',
  sidebar: 'ctrl+cmd+s',
  terminal: 'ctrl+`',
  skills: 'cmd+shift+k',
  planMode: 'cmd+shift+p',
  stopResponse: 'cmd+.',
  save: 'cmd+s',
  settings: 'cmd+,'
} as const

export type ShortcutSpec = (typeof AppShortcut)[keyof typeof AppShortcut] | 'default' | 'cancel'

/** The hover hint for a button with `shortcut`: its help text, then the keys in parentheses. */
export function hint(help: string, shortcut: ShortcutSpec): string {
  return helpNamingShortcut(help, shortcut) ?? help
}

/**
 * Presses a shell button from the keyboard, as SwiftUI's keyboardShortcut: only while `enabled()`
 * (its view is showing and not covered, as a board kept alive behind a conversation turns its
 * shortcuts off). Call it while the component initializes; it stops when the component goes.
 */
export function useAppShortcut(shortcut: ShortcutSpec, enabled: () => boolean, press: () => void) {
  useShortcut(() => shortcut, enabled, press)
}
