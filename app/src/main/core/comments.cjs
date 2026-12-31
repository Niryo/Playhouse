const { invalid, fail, uuid } = require('./errors.cjs')
const { blob, decode } = require('./store.cjs')
const { record, requireTask } = require('./tasks.cjs')

function sourceRange(value) {
  if (!value || typeof value.messageID !== 'string' || !value.messageID.trim()) invalid('Missing message ID.')
  const { blockID, startOffset, endBlockID = blockID, endOffset } = value
  if (![blockID, startOffset, endBlockID, endOffset].every(n => Number.isSafeInteger(n) && n >= 0)
    || endBlockID < blockID || (blockID === endBlockID && endOffset <= startOffset)) invalid('Invalid text selection.')
  return { messageID: value.messageID, blockID, startOffset, endBlockID, endOffset }
}

function comments(store, command, args) {
  const id = uuid(args.taskID)
  const chat = store.get('standalone_chats', id)
  const row = chat ?? requireTask(store, id)
  let list = decode(row.pendingAnnotationsData)
  if (command === 'task.comments.list') return { comments: list }
  if (command === 'task.comments.edit') {
    const key = uuid(args.commentID, 'commentID')
    const index = list.findIndex(item => item.id.toUpperCase() === key)
    if (index < 0) fail('not_found', 'Comment not found.')
    if (typeof args.text !== 'string') invalid('Supply comment text.')
    const text = args.text.trim()
    if (text) list[index].comment = text
    else list.splice(index, 1)
  } else {
    let incoming
    try { incoming = JSON.parse(args.comments) } catch { invalid('Invalid comments JSON.') }
    if (!Array.isArray(incoming)) invalid('Expected a comment list.')
    if (!args.append) list = []
    const seen = new Set(list.map(item => item.id.toUpperCase()))
    for (const item of incoming) {
      const source = sourceRange(item)
      const key = uuid(item.id, 'commentID')
      if (typeof item.text !== 'string' || typeof item.comment !== 'string' || !item.comment.trim()) invalid('Missing comment text.')
      if (seen.has(key)) continue
      list.push({ ...source, id: item.id, text: item.text, comment: item.comment, pending: true })
      seen.add(key)
    }
  }
  const patch = { pendingAnnotationsData: blob(list) }
  store.write(tx => tx.update(chat ? 'standalone_chats' : 'board_tasks', id, patch))
  return record({ ...row, ...patch })
}

module.exports = { comments, sourceRange }

// Keep the full prompt for history, copying and provider handoff. Strip only a
// validated comment envelope from the text rendered above the comment chips.
module.exports.presentation=function(message) {
  let text=message.text
  if(message.role==='assistant') return {text:text.replace(/<\/?proposed_plan>/g,'').trim()}
  const automaticSender=message.automaticSender??(message.internal?'Automatic message from Playhouse':undefined)
  if(automaticSender) return {text:text.replace(/^(?:Playhouse internal outcome nudge: *|Claude Code automatic notice:\n)/,'').trim(),automaticSender}
  text=text.replace(/<playhouse-mentions>[\s\S]*?<\/playhouse-mentions>/,'').trim()
  const envelope=text.search(/<playhouse-(?:comment|annotation)-context>|# Response (?:comments|annotations):\nThe following JSON contains comments on selected conversation text, in array order\./)
  if(envelope>=0) {
    const match=/<response-(comments|annotations)>([\s\S]*?)<\/response-\1>/.exec(text.slice(envelope))
    if(match) {
      try {
        const items=JSON.parse(match[2])
        if(Array.isArray(items)&&items.length && items.every(item=>typeof item?.text==='string' &&
          typeof (item.comment??item.annotation)==='string' && typeof item.source?.messageId==='string' &&
          ['blockID','startOffset','endOffset'].every(key=>Number.isInteger(item.source[key]))))
          text=text.slice(0,envelope).trim()
      } catch { /* A malformed envelope is ordinary user text. */ }
    }
  }
  return {text}
}
