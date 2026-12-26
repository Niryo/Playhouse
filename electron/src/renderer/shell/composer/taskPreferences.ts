/**
 * Per-task window preferences (TaskPreferenceKeys): keys such as playhouse.conversationMode.<task ID>
 * kept in the window's local storage. Deleting a task forgets its own keys and any left by tasks
 * already deleted, as the native BoardTaskManager.removeTaskPreferences does, while other tasks'
 * keys stay.
 */
const perTask = /^playhouse\.[^.].*\.([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i

function taskKeys(storage: Storage): [key: string, taskID: string][] {
  const keys: [string, string][] = []
  for (let index = 0; index < storage.length; index++) {
    const key = storage.key(index)
    const match = key ? perTask.exec(key) : null
    if (key && match) keys.push([key, match[1]])
  }
  return keys
}

export async function forgetTaskPreferences(deletedID: string) {
  const storage = globalThis.localStorage
  if (!storage) return
  const keys = taskKeys(storage)
  const others = new Set<string>()
  for (const [key, taskID] of keys) {
    if (taskID.toLowerCase() === deletedID.toLowerCase()) storage.removeItem(key)
    else others.add(taskID)
  }
  // A key whose task the store no longer has was left by an earlier delete.
  for (const taskID of others) {
    let gone = false
    try { gone = (await window.playhouse.task(taskID)) === null } catch { continue }
    if (gone) for (const [key, owner] of taskKeys(storage)) if (owner === taskID) storage.removeItem(key)
  }
}
