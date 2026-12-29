/**
 * The window's navigation state, as the native KanbanBoardView's @State: no router and no URL,
 * just what is showing. The board is always mounted; a task conversation, or on Linux the
 * Settings page (macOS opens a window of its own), covers it, and while covered the board stays
 * live (its queries keep updating) but is inert, hidden from assistive technology and its
 * shortcuts are off. Going back shows the same board again, so its scroll positions, the open standalone chat and the Done
 * archive come back as they were, and focus returns to the control that opened the cover.
 */
import { tick } from 'svelte'

/** A task's route; `scheduleHint` opens its composer's schedule hint on that kind (Scheduled Tasks' New Task). */
export type Route = { kind: 'board' } | { kind: 'task'; id: string; isNew: boolean; scheduleHint?: 'recurring' }
export type Page = 'settings'

/** The data-testid of the element that had focus, so a later return can focus it again. */
function focusedTestID(): string | undefined {
  const element = document.activeElement as HTMLElement | null
  return element?.closest<HTMLElement>('[data-testid]')?.dataset.testid
}

async function refocus(testID: string | undefined) {
  await tick()
  if (!testID) return
  const element = document.querySelector<HTMLElement>(`[data-testid="${CSS.escape(testID)}"]`)
  if (element && !element.closest('[inert]')) element.focus({ preventScroll: true })
}

export class Navigation {
  route: Route = $state({ kind: 'board' })
  page: Page | null = $state(null)
  /** The standalone chat overlay beside the sidebar (Shift-Command-C). */
  chatShown = $state(false)
  /** The chat's width as shown, its page labels' room included, which the board's columns move aside for. */
  chatWidth = $state(460)
  /** The Done archive side panel (Shift-Command-D), shown only over the board. */
  archiveShown = $state(false)
  /** The task sidebar's collapsed rail (Control-Command-S), kept from task to task. */
  taskSidebarHidden = $state(false)
  /** A plugin's setup or editor shows in the board's place (plugins/authoring/editor.svelte.ts). */
  pluginEditorShown = $state(false)
  /** The board is covered: by a task conversation, a plugin editor or a page. */
  readonly boardCovered = $derived(this.route.kind !== 'board' || this.page !== null || this.pluginEditorShown)
  private taskOpener: string | undefined
  private pageOpener: string | undefined

  /** Opens a task's conversation over the board; a new task is the one New Task just created. */
  openTask(id: string, isNew = false, scheduleHint?: 'recurring') {
    if (this.route.kind === 'board') this.taskOpener = focusedTestID()
    // Opening a task from the archive closes it, as natively.
    this.archiveShown = false
    this.page = null
    this.route = { kind: 'task', id, isNew, scheduleHint }
  }

  /** Back to Kanban: the board shows again as it was, with focus on what opened the task. */
  async back() {
    if (this.route.kind === 'board') return
    this.route = { kind: 'board' }
    const opener = this.taskOpener
    this.taskOpener = undefined
    await refocus(opener)
  }

  openPage(page: Page) {
    if (this.page === page) return
    this.pageOpener = focusedTestID()
    this.page = page
  }

  async closePage() {
    if (!this.page) return
    this.page = null
    const opener = this.pageOpener
    this.pageOpener = undefined
    await refocus(opener)
  }
}
