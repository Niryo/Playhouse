<!--
  Codex's asynchronous questions (ConversationMessageRendering.asyncQuestionBubble): a reply that
  asked them shows this panel card (radius 17, 15-point padding, up to 620 wide, the card's element
  async-question-<id>) in place of its Markdown bubble: the provider label, then each question's
  title (15-point semibold) with
  - its options, one button each (async-question-option-<id>-<q>-<o>, a radio icon, selected or
    not selected) and an Other answer field (async-question-other-<id>-<q>), the choice and the
    free text sharing one answer; or a Your answer field (async-question-answer-<id>-<q>);
  and below them Send answers (submit-async-questions-<id>, Sending… while it sends), disabled
  while any answer is blank, an answer is sending or history loads.
  A card whose answer was delivered reads Answered, one whose answer waits in the queue Pending,
  and one a later message of the user's moved past Skipped; those take no answer and list their
  options as plain text.
-->
<script lang="ts">
  import type { ConversationMessage } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch } from '../atoms/common'
  import type { PluginNode } from '../atoms/types'
  import { TreeBuilder } from '../shell/board/model'
  import {
    answerKey, answeredIDs, asyncAnswerErrors, asyncAnswers, followQueueChanges, queuedAnswerIDs, refreshQueue, sendingAsyncQuestion,
    submitAsyncAnswers, supersededAsyncQuestionIDs
  } from './asyncQuestions.svelte'
  import type { TranscriptStore } from './store.svelte'

  let { store, message, label }: { store: TranscriptStore; message: ConversationMessage; label: string } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const taskID = $derived(store.taskID)
  const questions = $derived(message.asyncQuestions ?? [])
  const queued = $derived(queuedAnswerIDs(taskID))

  followQueueChanges()
  // The queue marks a card Pending: read it when no read has been published for the task yet.
  $effect(() => { if (!queuedAnswerIDs(taskID)) void refreshQueue(taskID) })
  // A queued answer that is delivered leaves the queue: a conversation change reads it again.
  $effect(() => {
    void store.conversationRevision
    if (queuedAnswerIDs(taskID)?.includes(message.id)) void refreshQueue(taskID)
  })

  const answered = $derived(answeredIDs(taskID, store.answeredAsync))
  const delivered = $derived(answered.has(message.id))
  const pending = $derived(!delivered && (queued?.includes(message.id) ?? false))
  /** A question the user has since moved past keeps its text but takes no answer. */
  const skipped = $derived(!delivered && !pending &&
    supersededAsyncQuestionIDs(store.messages, new Set([...answered, ...(queued ?? [])])).has(message.id))
  const closed = $derived(delivered || pending || skipped)
  const sending = $derived(sendingAsyncQuestion.get(taskID))
  const answer = (index: number) => asyncAnswers.get(answerKey(taskID, message.id, index)) ?? ''
  const hasEmptyAnswer = $derived(questions.some((_, index) => !answer(index).trim()))
  const error = $derived(asyncAnswerErrors.get(`${taskID}:${message.id}`))
  const provider = $derived(providers[store.task?.provider ?? message.provider ?? ''] ?? 'the agent')

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const id = message.id
    const set = (index: number, value: string) => asyncAnswers.set(answerKey(taskID, id, index), value)
    const change = (index: number) => (event: string, value?: string) => { if (event === 'onChange') set(index, value ?? '') }
    const parts: PluginNode[] = [b.keyed('label', 'Text', { text: label, size: 11, weight: 'semibold', color: 'secondary' })]
    questions.forEach((question, index) => {
      const rows: PluginNode[] = [b.keyed(`title-${index}`, 'Text', { text: question.title, size: 15, weight: 'semibold' })]
      const options = question.options ?? []
      const current = answer(index)
      if (options.length && !closed) {
        options.forEach((option, optionIndex) => {
          const chosen = current === option
          rows.push(b.keyed(`option-${index}-${optionIndex}`, 'Button', {
            testID: `async-question-option-${id}-${index}-${optionIndex}`, label: option, value: chosen ? 'selected' : 'not selected',
            help: `Choose this answer for ${question.title}`, fillWidth: true
          }, [
            b.keyed(`option-label-${index}-${optionIndex}`, 'Label', { text: option, icon: chosen ? 'largecircle.fill.circle' : 'circle' })
          ], event => { if (event === 'onPress') set(index, option) }, ['onPress']))
        })
        rows.push(b.keyed(`other-${index}`, 'TextField', {
          text: options.includes(current) ? '' : current, placeholder: 'Other answer', testID: `async-question-other-${id}-${index}`
        }, [], change(index), ['onChange']))
      } else if (options.length) {
        options.forEach((option, optionIndex) => rows.push(b.keyed(`option-text-${index}-${optionIndex}`, 'Text', { text: option, size: 13, color: 'secondary' })))
      } else if (!closed) {
        rows.push(b.keyed(`answer-${index}`, 'TextField', {
          text: current, placeholder: 'Your answer', testID: `async-question-answer-${id}-${index}`
        }, [], change(index), ['onChange']))
      }
      parts.push(b.keyed(`question-${index}`, 'Stack', { spacing: 8, align: 'leading' }, rows))
    })
    if (delivered || pending) {
      parts.push(b.keyed('state', 'Text', { text: delivered ? 'Answered' : 'Pending', size: 12, color: 'secondary' }))
    } else if (skipped) {
      parts.push(b.keyed('state', 'Text', {
        text: 'Skipped', size: 12, color: 'secondary', help: 'A later message moved the conversation on, so this question no longer takes an answer.'
      }))
    } else {
      parts.push(b.keyed('submit', 'Button', {
        style: 'prominent', disabled: sending !== undefined || !store.loaded || hasEmptyAnswer,
        testID: `submit-async-questions-${id}`, help: `Send your answers to ${provider}`
      }, [
        b.keyed('submit-label', 'Text', { text: sending === id ? 'Sending…' : 'Send answers' })
      ], event => { if (event === 'onPress') void submitAsyncAnswers(taskID, message, () => void store.refresh()) }, ['onPress']))
      if (error) parts.push(b.keyed('error', 'Text', { text: error, size: 12, color: 'red', testID: `async-question-error-${id}` }))
    }
    const tree = b.keyed('card', 'Stack', {
      spacing: 12, align: 'leading', group: true, fill: 'panel', fillOpacity: 1, cornerRadius: 17, padding: 15, maxWidth: 620,
      testID: `async-question-${id}`
    }, parts)
    return { builder: b, tree }
  })

  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
