const { homedir } = require('node:os')
const { join, delimiter, isAbsolute } = require('node:path')
const { accessSync, constants, statSync } = require('node:fs')

function candidates(provider, path = process.env.PATH ?? '') {
  const home=homedir()
  const common=['/opt/homebrew/bin','/usr/local/bin']
  const local=join(home,'.local/bin')
  const directories = {
    codex:[...common,'/opt/local/bin',local],
    claude:[local,join(home,'.claude/local'),...common],
    opencode:[join(home,'.opencode/bin'),local,...common]
  }
  if (!Object.hasOwn(directories,provider)) return []
  const dirs=[...path.split(delimiter).filter(isAbsolute),...directories[provider],join(home,'.npm-global/bin')]
  if (provider==='opencode') dirs.push(join(home,'.bun/bin'))
  return [...new Set(dirs)].map(dir=>join(dir,provider))
}
function executable(candidate) {
  try { accessSync(candidate,constants.X_OK); return statSync(candidate).isFile() }
  catch { return false }
}
const resolveProvider = (provider,path) => candidates(provider,path).find(executable)
module.exports={candidates,resolveProvider,executable}
