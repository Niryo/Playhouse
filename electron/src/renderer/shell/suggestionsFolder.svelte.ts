/**
 * SuggestionsFolderPrompt.request: the Suggestions from modal is asked for at launch, and when a
 * send or a schedule needs the folder Playhouse suggests repositories from (a task with no repository runs in it, and the
 * daemon refuses that send as settings_required while none is set). The prompt
 * (SuggestionsFolderPrompt.svelte) shows while `open`, and only while no folder is set.
 */
export const suggestionsFolderPrompt = $state({ open: false })

export function requestSuggestionsFolder() {
  suggestionsFolderPrompt.open = true
}

/**
 * isRepositoryRootConfigured for a task's send: a task with a workspace root runs there; a rootless
 * one runs in the saved Suggestions from folder, which must exist.
 */
export async function needsSuggestionsFolder(workspaceRoots: string[]): Promise<boolean> {
  if (workspaceRoots.length) return false
  try {
    return !(await window.playhouse.generalSettings()).defaultParentAvailable
  } catch {
    // The settings couldn't be read: the send goes ahead and the daemon decides.
    return false
  }
}
