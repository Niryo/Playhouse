const fs = require('node:fs')
const { join } = require('node:path')

function bridge(runtime, task) {
  const base = join(runtime.profile.request.dataDirectory, 'skill-bridge')
  const name = 'playhouse-plugin'
  const bundled = join(runtime.plugins.resources, 'skills', name)
  const claude = join(base, 'claude', 'plugin-editor')
  const codex = join(base, 'codex', 'plugin-editor')
  for (const parent of [join(claude, '.claude', 'skills'), codex]) {
    fs.mkdirSync(parent, { recursive: true, mode: 0o700 })
    const link = join(parent, name)
    if (fs.lstatSync(link, { throwIfNoEntry: false })?.isSymbolicLink() && fs.readlinkSync(link) !== bundled) fs.unlinkSync(link)
    if (!fs.existsSync(link)) fs.symlinkSync(bundled, link, 'dir')
  }
  return { claudeAddDirectories: [claude], codexExtraRoots: [codex], skillInputs: [{ type: 'skill', name, path: join(bundled, 'SKILL.md') }] }
}

function configure(runtime, task, config) {
  const labels = { composerActions: 'Chat input actions', conversationToolbar: 'Conversation sidebar toolbar',
    mainSidebar: 'Main sidebar', conversationSidebar: 'Conversation sidebar' }
  const cli = "'" + config.env.PLAYHOUSE_CLI_EXECUTABLE.replaceAll("'", "'\\''") + "'"
  const skill = bridge(runtime, task)
  config.instructions = [
    'Plugin authoring. Use the playhouse-plugin skill. Work only in the persistent draft at ' + join(task.contextFolders[0], task.authoredPluginID),
    'The chosen plugin name is ' + task.title + '.',
    task.pluginAuthoringPresentation && 'The chosen presentation is ' + task.pluginAuthoringPresentation + '.',
    labels[task.pluginPlacement] + ' placement (`' + task.pluginPlacement + '`).',
    task.pluginPlacement === 'composerActions' && 'The editor provides `composer` ({draft, selection: {location, length, text}}).',
    "When the user asks to change the plugin's name, icon, placement or presentation, update plugin.json to match and keep the plugin ID and folder.",
    'Read ' + cli + ' help --for plugin-editor and check your work with plugin render --file before finishing.'
  ].filter(Boolean).join('\n')
  if (task.conversationProvider === 'claude') config.roots.push(...skill.claudeAddDirectories)
  else config.skills = skill
}
module.exports = { configure, bridge }
