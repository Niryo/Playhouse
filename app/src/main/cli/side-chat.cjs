const { realpathSync } = require('node:fs')
const { commands } = require('./catalog.cjs')

const allowed = [...new Set(commands.filter(entry => entry.audiences.includes('side-chat'))
  .flatMap(entry => entry.words.reduce((prefixes, words) =>
    prefixes.flatMap(prefix => words.map(word => (prefix + ' ' + word).trim())), [''])))]

function singleCommand(line) {
  let quote = ''
  for (let i = 0; i < line.length; i++) {
    const c = line[i]
    if (quote === "'") {
      if (c === quote) quote = ''
    } else if (c === '\\') {
      if (++i === line.length) return false
    } else if (c === '`' || c === '$' && line[i + 1] === '(') return false
    else if (quote) {
      if (c === quote) quote = ''
    } else if (c === '"' || c === "'") quote = c
    else if (';&|<>\n'.includes(c)) return false
  }
  return !quote
}

function allowsBash(line, cli) {
  if (!singleCommand(line)) return false
  for (const path of [cli, realpathSync(cli)]) {
    for (const prefix of [path, "'" + path + "'", '"' + path + '"']) {
      if (!line.startsWith(prefix + ' ')) continue
      const rest = line.slice(prefix.length).trim()
      if (rest.startsWith('task prompt ') && /--status|--submitted/.test(rest)) return false
      return allowed.some(command => rest === command || rest.startsWith(command + ' '))
    }
  }
  return false
}

function hook(input, cli) {
  try {
    const { tool_name: name, tool_input: args } = JSON.parse(input)
    if (typeof name === 'string' && name && !['Edit', 'MultiEdit', 'Write', 'NotebookEdit'].includes(name) &&
      (name !== 'Bash' || allowsBash(args.command.trim(), cli))) return
  } catch {}
  return { hookSpecificOutput: {
    hookEventName: 'PreToolUse', permissionDecision: 'deny',
    permissionDecisionReason: "This side chat is read-only: it can read files and run the Playhouse CLI's board commands (" +
      allowed.join(', ') + "), one per shell call, but it can't change files or run other commands."
  } }
}

const boardRequests = new Set(allowed.map(path => {
  switch (path) {
    case 'help': case 'version': return null // resolved locally
    case 'task show': return 'task.get'
    case 'task prompt': return 'task.prompt.save'
    case 'workspace repos list': return 'workspace.repositories.list'
    default: return path.replaceAll(' ', '.')
  }
}).filter(Boolean))

function allowsRestrictedRequest({ command, arguments: args }) {
  if (!boardRequests.has(command)) return false
  return command !== 'task.prompt.save' || (args.status == null && args.submitted == null)
}

module.exports = { hook, allowsRestrictedRequest }
