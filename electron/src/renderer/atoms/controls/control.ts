/**
 * Shared pieces of the AppKit-looking control atoms (Button, Toggle, TextField, Segmented,
 * PillPicker, ChoiceBar, Menu, StepSlider, DatePicker, Editor), whose colors are the
 * --ph-control-* design tokens: the common-frame split a control applies inside its bezel, and
 * button keyboard shortcuts (AtomShortcut).
 */
import { onDestroy } from 'svelte'
import { currentPlatform } from '../../design/theme'

/** The common props that frame a control's label inside its bezel rather than the bezel itself. */
const innerKeys = ['width', 'height', 'minWidth', 'minHeight', 'padding', 'paddingX', 'paddingY', 'paddingTop',
  'paddingBottom', 'paddingLeading', 'paddingTrailing', 'frameAlign'] as const

/** Splits the common props into the outer (stretch, opacity…) and inner (size, padding) frames. */
export function splitFrame(props: Record<string, any>): { outer: Record<string, any>; inner: Record<string, any> } {
  const outer: Record<string, any> = { ...props }
  const inner: Record<string, any> = {}
  for (const key of innerKeys) {
    if (props[key] != null) inner[key] = props[key]
    delete outer[key]
  }
  if (props.frameAlign != null) outer.frameAlign = props.frameAlign
  return { outer, inner }
}

/** Whether the window runs on Linux, where Ctrl takes Command's place (theme's currentPlatform). */
export const isLinux = () => currentPlatform() === 'linux'

type Shortcut = { role?: 'default' | 'cancel'; key: string; cmd: boolean; ctrl: boolean; option: boolean; shift: boolean }

const named: Record<string, string> = { return: 'Enter', escape: 'Escape', tab: 'Tab', space: ' ', delete: 'Backspace' }

/** An AtomShortcut spec, or undefined for an invalid one (no key, or no cmd, ctrl or option). */
export function parseShortcut(spec: unknown): Shortcut | undefined {
  if (spec === 'default') return { role: 'default', key: 'Enter', cmd: false, ctrl: false, option: false, shift: false }
  if (spec === 'cancel') return { role: 'cancel', key: 'Escape', cmd: false, ctrl: false, option: false, shift: false }
  if (typeof spec !== 'string' || !spec) return undefined
  let parts = spec.split('+')
  if (spec.endsWith('++')) parts = [...parts.slice(0, -2), '+']
  const last = parts.pop()
  if (!last) return undefined
  const mods = parts.map(part => part.toLowerCase())
  if (mods.some(mod => !['cmd', 'ctrl', 'option', 'shift'].includes(mod)) || new Set(mods).size !== mods.length) return undefined
  if (!mods.some(mod => mod !== 'shift')) return undefined
  const key = named[last.toLowerCase()] ?? (last.length === 1 ? last.toLowerCase() : undefined)
  if (!key) return undefined
  return { key, cmd: mods.includes('cmd'), ctrl: mods.includes('ctrl'), option: mods.includes('option'), shift: mods.includes('shift') }
}

/** The hover hint naming the shortcut, as AtomShortcut.help does: "Save (⌘S)", "Save (Ctrl+S)" on Linux. */
export function helpNamingShortcut(help: unknown, spec: unknown): string | undefined {
  if (typeof help !== 'string') return undefined
  const shortcut = parseShortcut(spec)
  if (!shortcut) return help
  const keyName = Object.entries(named).find(([, value]) => value === shortcut.key)?.[0]
  const titles: Record<string, string> = { return: 'Return', escape: 'Esc', tab: 'Tab', space: 'Space', delete: isLinux() ? 'Backspace' : 'Delete' }
  const key = keyName ? titles[keyName] : shortcut.key.toUpperCase()
  if (shortcut.role) return `${help} (${key})`
  if (isLinux()) {
    const mods = [shortcut.shift && 'Shift', (shortcut.cmd || (shortcut.ctrl && !shortcut.cmd)) && 'Ctrl', shortcut.option && 'Alt',
      shortcut.ctrl && shortcut.cmd && 'Super'].filter(Boolean)
    return `${help} (${[...mods, key].join('+')})`
  }
  const symbols = `${shortcut.ctrl ? '⌃' : ''}${shortcut.option ? '⌥' : ''}${shortcut.shift ? '⇧' : ''}${shortcut.cmd ? '⌘' : ''}`
  return `${help} (${symbols}${key})`
}

function isTextTarget(target: EventTarget | null): boolean {
  const element = target as HTMLElement | null
  if (!element) return false
  return element.isContentEditable || element.tagName === 'TEXTAREA' ||
    (element.tagName === 'INPUT' && !['button', 'checkbox', 'radio', 'submit', 'range'].includes((element as HTMLInputElement).type))
}

/** Whether a key event presses `shortcut` (Cmd is Ctrl on Linux, and macOS's Ctrl is Super beside it). */
export function matchesShortcut(event: KeyboardEvent, shortcut: Shortcut): boolean {
  if (shortcut.role === 'default') return event.key === 'Enter' && !event.metaKey && !event.ctrlKey && !event.altKey && !isTextTarget(event.target)
  if (shortcut.role === 'cancel') return event.key === 'Escape' && !event.defaultPrevented
  const key = event.key.length === 1 ? event.key.toLowerCase() : event.key
  const code = event.code.startsWith('Key') ? event.code.slice(3).toLowerCase() : event.code.startsWith('Digit') ? event.code.slice(5) : undefined
  if (key !== shortcut.key && code !== shortcut.key) return false
  const cmd = isLinux() ? event.ctrlKey : event.metaKey
  const ctrl = isLinux() ? (shortcut.cmd ? event.metaKey : event.ctrlKey) : event.ctrlKey
  return cmd === shortcut.cmd && ctrl === shortcut.ctrl && event.altKey === shortcut.option && event.shiftKey === shortcut.shift
}

/**
 * Presses a control from the keyboard while its window is focused, as SwiftUI's
 * keyboardShortcut: `spec()` is read on every key, so the shortcut follows the props.
 */
export function useShortcut(spec: () => unknown, enabled: () => boolean, press: () => void) {
  if (typeof window === 'undefined') return
  const listener = (event: KeyboardEvent) => {
    const shortcut = parseShortcut(spec())
    if (!shortcut || !enabled() || event.repeat) return
    if (!matchesShortcut(event, shortcut)) return
    event.preventDefault()
    press()
  }
  window.addEventListener('keydown', listener)
  onDestroy(() => window.removeEventListener('keydown', listener))
}
