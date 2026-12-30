/**
 * The prompts of tasks Fix with Agent just created (TaskConversationView's skillFixPrompt): the
 * Skills page leaves one here before it opens the new task, and that task's composer takes it
 * once its conversation is shown and sends it when the conversation is still empty.
 */
const pending = new Map<string, string>()

export function queueFixPrompt(taskID: string, prompt: string) { pending.set(taskID.toLowerCase(), prompt) }

export function takeFixPrompt(taskID: string): string | undefined {
  const key = taskID.toLowerCase()
  const prompt = pending.get(key)
  pending.delete(key)
  return prompt
}
