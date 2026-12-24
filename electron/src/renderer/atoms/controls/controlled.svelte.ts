/**
 * The local copy of a controlled text the reader types into (TextField, Editor): typing edits it
 * at once and sends each edit to the owner, whose re-rendered prop is the truth. A prop that
 * echoes an edit already sent (possibly an older one, arriving while the reader keeps typing)
 * leaves the local text and the caret alone; any other prop value is the owner's own change and
 * replaces the local text.
 */
export class ControlledText {
  value = $state('')
  private sent: string[] = []

  constructor(initial: string) { this.value = initial }

  /** The reader's edit: kept locally and remembered until the owner echoes it. */
  edit(next: string) {
    this.value = next
    this.sent.push(next)
    if (this.sent.length > 64) this.sent.shift()
  }

  /** The owner's prop. Returns whether it replaced the local text. */
  sync(owned: string): boolean {
    const index = this.sent.lastIndexOf(owned)
    if (index >= 0) {
      this.sent.splice(0, index + 1)
      return false
    }
    this.sent = []
    if (owned === this.value) return false
    this.value = owned
    return true
  }
}
