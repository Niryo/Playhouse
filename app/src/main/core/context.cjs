const reminder = 'Playhouse internal outcome nudge: Your turn ended without reporting a task outcome. This is the only recovery prompt. Use the Playhouse CLI task outcome command for this task before ending your turn: completed, waiting-response, or blocked --reason with the reason.'

function context(task, messages, prompt, outline) {
  const parts = []
  const turns = new Map()
  for (const item of messages) {
    if (!turns.has(item.turnID)) turns.set(item.turnID, [])
    turns.get(item.turnID).push(item)
  }
  const history = []
  for (const items of turns.values()) {
    if (items.some(item => item.role === 'user' && item.text.startsWith('Playhouse internal outcome nudge:'))) continue
    for (const item of items) if (item.role === 'user') history.push('User: ' + item.text)
    const answers = items.filter(item => item.role === 'assistant')
    const final = answers.findLast(item => item.phase === 'final_answer') ?? answers.at(-1)
    for(const question of answers) if(question!==final && question.asyncQuestions)
      history.push((question.provider==='claude'?'Claude':'Codex')+': '+question.text)
    if (final) history.push(({ claude: 'Claude', codex: 'Codex', opencode: 'OpenCode' }[final.provider] ?? 'Assistant') + ': ' + final.text)
  }
  if (outline) parts.push('<playhouse-handoff-context>\n' + seed(task, messages, outline) + '\n</playhouse-handoff-context>')
  else if (history.length) parts.push('<playhouse-handoff-context>\n' + history.join('\n').slice(-80000) + '\n</playhouse-handoff-context>')
  if (task.todos.length) parts.push(['<playhouse-todo-state>', 'Written by Playhouse, not part of the user’s message. Complete finished todos, cancel those that no longer apply, and add todos for new work.',
    ...(task.todos.length > 12 ? ['Completed: ' + task.todos.filter(t => t.status === 'completed').length + '. Cancelled: ' +
      task.todos.filter(t => t.status === 'cancelled').length + '.'] : []),
    ...task.todos.filter(t => task.todos.length <= 12 || !['completed', 'cancelled'].includes(t.status)).map(item => '- #' + item.id + ' [' + item.status + '] ' + JSON.stringify(item.title)), '</playhouse-todo-state>'].join('\n'))
  return [...parts, prompt].join('\n\n')
}
module.exports = { context, reminder }

function seed(task, messages, outline) {
  const count = (n, noun) => n + ' ' + noun + (n === 1 ? '' : 's')
  const lines = [
    "Playhouse optimized context, not part of the user's message. Read anything else of task " +
      task.id + ' with conversation read, run help conversation --for task for its options.',
    '', 'Conversation outline: ' + count(outline.totalMessages, 'message') + ' and ' + count(outline.totalToolCalls, 'tool call') +
      ' in ' + count(outline.totalTurns, 'turn') + '.'
  ]
  const prompts = []
  let final
  for (const turn of outline.turns) {
    const user = turn.startedBy === 'user'
    const answer = turn.finalAnswerPositions.at(-1)
    lines.push('- Turn ' + turn.turn + (turn.plan ? ' (Plan mode)' : '') + ': ' + turn.startedBy +
      ' ' + turn.userPositions.map(at => '@' + at).join(', ') + '; ' + count(turn.agentMessages, 'agent message') + ', ' +
      count(turn.toolCalls, 'tool call') + (answer ? '; ' + (turn.plan ? 'plan' : 'final answer') + ' @' + answer : '') +
      '; ends @' + turn.lastPosition)
    if (user) {
      for (const at of turn.userPositions) prompts.push('@' + at + (messages[Number(at) - 1].isSteer ? ' (steer)' : '') + ': ' + messages[Number(at) - 1].text)
      if (!turn.plan && answer) final = answer
    }
  }
  lines.push('', "The user's messages, oldest first:", '', prompts.join('\n\n'))
  if (final) lines.push('', 'The latest final answer (@' + final + '), shortened when long:', '', messages[Number(final) - 1].text.slice(0, 12000))
  return lines.join('\n')
}
