/**
 * Edit ▸ Select All, scoped as in the native app: a text field selects its own text, a selectable
 * text (a Text or Markdown atom marked data-selectable-region) selects all of itself once the reader
 * has clicked in it, and anything else selects nothing, as clicking a label in an AppKit window and
 * pressing Command-A selects nothing. Electron main sends 'select-all' for the menu item and its
 * shortcut instead of selecting the whole document.
 */
import { currentPlatform } from './theme'

/** Sent to the document once Select All selected a text. */
export const selectedAllEvent = 'ph-selected-all'

let region: Element | null = null

export function installSelection(target: Document = document) {
  target.addEventListener('pointerdown', event => {
    region = (event.target as Element | null)?.closest?.('[data-selectable-region]') ?? null
  }, { capture: true })
  // The shortcut reaches the page first when the menu doesn't take it (synthesized input, Linux
  // windows without a menu bar focus), so it scopes the selection here too.
  target.addEventListener('keydown', event => {
    const command = currentPlatform() === 'darwin' ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey
    if (!command || event.altKey || event.shiftKey || event.key.toLowerCase() !== 'a') return
    event.preventDefault()
    selectAll(target)
  }, { capture: true })
}

export function selectAll(target: Document = document) {
  const active = target.activeElement
  if (active instanceof HTMLInputElement || active instanceof HTMLTextAreaElement) {
    active.select()
    return
  }
  if (active instanceof HTMLElement && active.isContentEditable) {
    target.execCommand('selectAll')
    return
  }
  const selection = target.getSelection()
  if (!selection) return
  selection.removeAllRanges()
  if (region && region.isConnected) {
    const range = target.createRange()
    // A transcript reply (data-selectable-group) selects as one text, its code cards included, as natively.
    range.selectNodeContents(region.closest('[data-selectable-group]') ?? region)
    selection.addRange(range)
    // What a drag tells with its mouse up: the reader has finished a selection (the comment layer's pill).
    target.dispatchEvent(new Event(selectedAllEvent))
  }
}
