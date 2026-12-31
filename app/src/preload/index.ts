import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../api'

// Cards and plugin surfaces share one IPC subscription per renderer.
const focusSubscribers = new Set<() => void>()
function dispatchFocus() {
  for (const notify of [...focusSubscribers]) notify()
}

contextBridge.exposeInMainWorld('playhouse', {
  platform: process.platform,
  changes: taskID => ipcRenderer.invoke('changes', taskID),
  changeDiff: (taskID, entry) => ipcRenderer.invoke('change-diff', taskID, entry),
  changeOperation: operation => ipcRenderer.invoke('change-operation', operation),
  changesCollapsed: () => ipcRenderer.invoke('changes-collapsed'),
  setChangesCollapsed: collapsed => ipcRenderer.invoke('set-changes-collapsed', collapsed),
  watchWorkspace(_taskID, roots, changed) {
    const token = crypto.randomUUID()
    const listener = (_event: unknown, from: unknown) => { if (from === token) changed() }
    ipcRenderer.on('workspace-changed', listener)
    void ipcRenderer.invoke('watch-workspace', token, roots).catch(() => {})
    return () => {
      ipcRenderer.off('workspace-changed', listener)
      void ipcRenderer.invoke('unwatch-workspace', token).catch(() => {})
    }
  },
  openTerminal: (taskID, size) => ipcRenderer.invoke('open-terminal', taskID, size),
  restartTerminal: (taskID, paneID) => ipcRenderer.invoke('restart-terminal', taskID, paneID),
  closeTerminal: taskID => ipcRenderer.invoke('close-terminal', taskID),
  copyText: text => ipcRenderer.invoke('copy-text', text),
  terminalInput: (paneID, data) => ipcRenderer.send('terminal-input', paneID, data),
  resizeTerminal: (paneID, cols, rows) => ipcRenderer.send('terminal-resize', paneID, cols, rows),
  onTerminal(callback) {
    const listener = (_event: unknown, update: any) => callback(update)
    ipcRenderer.on('terminal', listener)
    return () => { ipcRenderer.off('terminal', listener) }
  },
  layoutPreferences: () => ipcRenderer.invoke('layout-preferences'),
  setLayoutPreferences: preferences => ipcRenderer.invoke('set-layout-preferences', preferences),
  boardUpdate: cursor => ipcRenderer.invoke('board-update', cursor),
  tasks: () => ipcRenderer.invoke('tasks'),
  doneTasks: (offset, limit) => ipcRenderer.invoke('done-tasks', offset, limit),
  searchArchive: (query, scope) => ipcRenderer.invoke('search-archive', query, scope),
  newTask: () => ipcRenderer.invoke('new-task'),
  moveTask: (taskID, status, options) => ipcRenderer.invoke('move-task', taskID, status, options ?? {}),
  renameTask: (taskID, title) => ipcRenderer.invoke('rename-task', taskID, title),
  deleteTask: taskID => ipcRenderer.invoke('delete-task', taskID),
  takeLifecycleResetNotice: () => ipcRenderer.invoke('take-lifecycle-reset-notice'),
  startTask: taskID => ipcRenderer.invoke('start-task', taskID),
  epics: () => ipcRenderer.invoke('epics'),
  labels: () => ipcRenderer.invoke('labels'),
  scheduledTasks: () => ipcRenderer.invoke('scheduled-tasks'),
  task: taskID => ipcRenderer.invoke('task', taskID),
  dependencies: taskID => ipcRenderer.invoke('dependencies', taskID),
  dependencyChoices: (taskID, search) => ipcRenderer.invoke('dependency-choices', taskID, search),
  organize: operation => ipcRenderer.invoke('organize', operation),
  workspaceSettings: () => ipcRenderer.invoke('workspace-settings'),
  suggestedRepositories: parent => ipcRenderer.invoke('suggested-repositories', parent),
  recentRepositories: taskID => ipcRenderer.invoke('recent-repositories', taskID),
  workspace: operation => ipcRenderer.invoke('workspace', operation),
  pullRequestStatus: taskID => ipcRenderer.invoke('pr-status', taskID),
  pullRequestModes: () => ipcRenderer.invoke('pr-modes'),
  gitFolders: paths => ipcRenderer.invoke('git-folders', paths),
  chooseFolder: startingAt => ipcRenderer.invoke('choose-folder', startingAt),
  openExternal: url => ipcRenderer.invoke('open-external', url),
  saveDraft: (taskID, prompt) => ipcRenderer.invoke('save-draft', taskID, prompt),
  discardIfEmpty: taskID => ipcRenderer.invoke('discard-if-empty', taskID),
  windowInfo: (boardMounted) => ipcRenderer.invoke('window-info', boardMounted),
  windowControl: action => ipcRenderer.invoke('window-control', action),
  setMinimumWidth: width => ipcRenderer.invoke('minimum-width', width),
  pluginsMenu: () => ipcRenderer.invoke('plugins-menu'),
  choosePluginsMenuItem: id => ipcRenderer.invoke('choose-plugins-menu-item', id),
  openCatalog: () => ipcRenderer.invoke('open-catalog'),
  setHighlight: enabled => ipcRenderer.invoke('set-highlight', enabled),
  showSettingsTab: tab => ipcRenderer.invoke('show-settings-tab', tab),
  keyboardNavigation: () => ipcRenderer.invoke('keyboard-navigation'),
  popUpMenu: (items, x, y) => ipcRenderer.invoke('pop-up-menu', items, x, y),
  settings: () => ipcRenderer.invoke('settings'),
  generalSettings: () => ipcRenderer.invoke('general-settings'),
  systemPrompts: () => ipcRenderer.invoke('system-prompts'),
  changeSetting: operation => ipcRenderer.invoke('change-setting', operation),
  onChange(callback) {
    const listener = (_event: unknown, appearance?: 'light' | 'dark') => callback(appearance)
    ipcRenderer.on('changed', listener)
    return () => { ipcRenderer.off('changed', listener) }
  },
  onConversationRuntime(callback) {
    const listener = (_event: unknown, runtime: any) => callback(runtime)
    ipcRenderer.on('conversation-runtime', listener)
    void ipcRenderer.invoke('conversation-runtime').then(runtime => { if (runtime) callback(runtime) }).catch(() => {})
    return () => { ipcRenderer.off('conversation-runtime', listener) }
  },
  symbol: name => ipcRenderer.invoke('symbol', name),
  renderCatalog: (page, events) => ipcRenderer.invoke('render-catalog', page, events),
  loadImage: url => ipcRenderer.invoke('load-image', url),
  highlight: () => ipcRenderer.invoke('highlight'),
  onSearchTasks(callback) {
    const listener = () => callback()
    ipcRenderer.on('search-tasks', listener)
    return () => { ipcRenderer.off('search-tasks', listener) }
  },
  onSelectAll(callback) {
    const listener = () => callback()
    ipcRenderer.on('select-all', listener)
    return () => { ipcRenderer.off('select-all', listener) }
  },
  history: (taskID, request) => ipcRenderer.invoke('history', taskID, request ?? {}),
  messageImages: (taskID, messageIDs) => ipcRenderer.invoke('message-images', taskID, messageIDs),
  toolCalls: (taskID, group, offset) => ipcRenderer.invoke('tool-calls', taskID, group, offset),
  subagentHistory: (taskID, activity) => ipcRenderer.invoke('subagent-history', taskID, activity),
  standaloneChat: () => ipcRenderer.invoke('standalone-chat'),
  cachedModels: (taskID, provider) => ipcRenderer.invoke('cached-models', taskID, provider),
  openLink: url => ipcRenderer.invoke('open-link', url),
  artifacts: taskID => ipcRenderer.invoke('artifacts', taskID),
  artifactDocument: (taskID, artifactID) => ipcRenderer.invoke('artifact-document', taskID, artifactID),
  comments: taskID => ipcRenderer.invoke('comments', taskID),
  saveComments: (taskID, comments, append) => ipcRenderer.invoke('save-comments', taskID, comments, append === true),
  editComment: (taskID, commentID, text) => ipcRenderer.invoke('edit-comment', taskID, commentID, text),
  sideChats: taskID => ipcRenderer.invoke('side-chats', taskID),
  async sideChat(request, delta) {
    const token = crypto.randomUUID()
    const onDelta = (_: unknown, from: string, text: string) => { if (from === token) delta(text) }
    ipcRenderer.on('side-chat-delta', onDelta)
    try {
      return await ipcRenderer.invoke('side-chat', request, token)
    } finally {
      ipcRenderer.off('side-chat-delta', onDelta)
    }
  },
  closeSideChat: (taskID, sideChatID) => ipcRenderer.invoke('close-side-chat', taskID, sideChatID),
  chatPages: (limit, title) => ipcRenderer.invoke('chat-pages', limit, title),
  chatPageTurns: () => ipcRenderer.invoke('chat-page-turns'),
  chatPage: pageID => ipcRenderer.invoke('chat-page', pageID),
  chatBubbles: () => ipcRenderer.invoke('chat-bubbles'),
  sendChatBubble: (message, pages) => ipcRenderer.invoke('send-chat-bubble', message, pages),
  closeChatBubble: bubbleID => ipcRenderer.invoke('close-chat-bubble', bubbleID),
  tokenStats: (taskID, turnID) => ipcRenderer.invoke('token-stats', taskID, turnID),
  rawInput: query => ipcRenderer.invoke('raw-input', query),
  rawInputText: query => ipcRenderer.invoke('raw-input-text', query),
  rawInputExport: query => ipcRenderer.invoke('raw-input-export', query),
  openTextInEditor: (name, text) => ipcRenderer.invoke('open-text-in-editor', name, text),
  usageScales: () => ipcRenderer.invoke('usage-scales'),
  onCPUUsage(callback) {
    const listener = (_event: unknown, usage: any) => callback(usage)
    ipcRenderer.on('cpu-usage', listener)
    void ipcRenderer.invoke('cpu-usage').then(usage => { if (usage) callback(usage) }).catch(() => {})
    return () => { ipcRenderer.off('cpu-usage', listener) }
  },
  watchConversation(taskID, event, ended) {
    const token = crypto.randomUUID()
    const onEvent = (_event: unknown, from: unknown, update: any) => { if (from === token) event(update) }
    const onEnded = (_event: unknown, from: unknown, watched: unknown) => {
      if (from !== token) return
      stop()
      ended(watched === true)
    }
    function stop() {
      ipcRenderer.off('conversation-event', onEvent)
      ipcRenderer.off('conversation-watch-ended', onEnded)
    }
    ipcRenderer.on('conversation-event', onEvent)
    ipcRenderer.on('conversation-watch-ended', onEnded)
    void ipcRenderer.invoke('watch-conversation', taskID, token).catch(() => { stop(); ended(false) })
    return () => {
      stop()
      void ipcRenderer.invoke('unwatch-conversation', token).catch(() => {})
    }
  },
  conversation: async (operation, confirm) => {
    if (!confirm || operation.op !== 'slash.run') return ipcRenderer.invoke('conversation', operation)
    const token = crypto.randomUUID()
    const channel = 'slash-confirm-' + token
    const ask = async (_event: Electron.IpcRendererEvent, id: string, args: Record<string, unknown>) => {
      let answer = false
      try {
        answer = await confirm({
          title: typeof args.title === 'string' ? args.title : '', message: typeof args.message === 'string' ? args.message : '',
          confirm: typeof args.confirm === 'string' && args.confirm ? args.confirm : 'OK', destructive: args.destructive === true
        })
      } finally {
        ipcRenderer.send('slash-answer', id, answer)
      }
    }
    ipcRenderer.on(channel, ask)
    try { return await ipcRenderer.invoke('conversation', operation, token) }
    finally { ipcRenderer.removeListener(channel, ask) }
  },
  recordDiagnostic: (diagnostic, actionID) => ipcRenderer.invoke('record-diagnostic', diagnostic, actionID),
  runTurn(request, event, ended) {
    const token = crypto.randomUUID()
    const onEvent = (_event: unknown, from: unknown, update: any) => { if (from === token) event(update) }
    const onEnded = (_event: unknown, from: unknown, result: any) => {
      if (from !== token) return
      stop()
      ended(result)
    }
    function stop() {
      ipcRenderer.off('turn-event', onEvent)
      ipcRenderer.off('turn-ended', onEnded)
    }
    ipcRenderer.on('turn-event', onEvent)
    ipcRenderer.on('turn-ended', onEnded)
    void ipcRenderer.invoke('run-turn', request, token).catch((error: unknown) => {
      stop()
      ended({ ok: false, message: error instanceof Error ? error.message.replace(/^Error invoking remote method '[^']+': (Error: )?/, '') : String(error) })
    })
    return () => {
      stop()
      void ipcRenderer.invoke('unwatch-turn', token).catch(() => {})
    }
  },
  chooseImages: () => ipcRenderer.invoke('choose-images'),
  encodeImages: files => ipcRenderer.invoke('encode-images', files),
  monitor: operation => ipcRenderer.invoke('monitor', operation),
  skills: operation => ipcRenderer.invoke('skills', operation),
  async mcpStatus(taskID, update) {
    const token = crypto.randomUUID()
    const listener = (_event: unknown, from: string, payload: any) => { if (from === token) update(payload) }
    ipcRenderer.on('skills-mcp-status-update', listener)
    try { return await ipcRenderer.invoke('skills-mcp-status', taskID, token) } finally { ipcRenderer.off('skills-mcp-status-update', listener) }
  },
  revealSkillPath: path => ipcRenderer.invoke('skills-reveal', path),
  onMonitorsChange(callback) {
    const listener = () => callback()
    ipcRenderer.on('monitors-changed', listener)
    return () => { ipcRenderer.off('monitors-changed', listener) }
  },
  schedulerAgent: () => ipcRenderer.invoke('scheduler-agent'),
  openLoginItems: () => ipcRenderer.invoke('open-login-items'),
  homeDirectory: () => ipcRenderer.invoke('home-directory'),
  updates: () => ipcRenderer.invoke('updates'),
  onUpdates(callback) {
    const listener = (_event: unknown, state: any) => callback(state)
    ipcRenderer.on('updates', listener)
    return () => { ipcRenderer.off('updates', listener) }
  },
  updateAction: action => ipcRenderer.invoke('update-action', action),
  onHighlight(callback) {
    const listener = (_event: unknown, enabled: unknown) => callback(enabled === true)
    ipcRenderer.on('highlight', listener)
    return () => { ipcRenderer.off('highlight', listener) }
  },
  agentUsage: () => ipcRenderer.invoke('agent-usage'),
  onAgentUsage(callback) {
    const listener = (_event: unknown, report: any) => callback(report)
    ipcRenderer.on('agent-usage', listener)
    return () => { ipcRenderer.off('agent-usage', listener) }
  },
  agentAccount: (action, provider) => ipcRenderer.invoke('agent-account', action, provider),
  agentsInfoPlugin: () => ipcRenderer.invoke('agents-info-plugin'),
  setAgentsInfoCollapsed: collapsed => ipcRenderer.invoke('set-agents-info-collapsed', collapsed),
  pluginList: () => ipcRenderer.invoke('plugin-list'),
  pluginMode: () => ipcRenderer.invoke('plugin-mode'),
  onPluginsChange(callback) {
    const listener = (_event: unknown, mode: any) => callback(mode)
    ipcRenderer.on('plugins-changed', listener)
    return () => { ipcRenderer.off('plugins-changed', listener) }
  },
  onBoardFocus(callback) {
    const listener = (_event: unknown, active: boolean) => callback(active)
    ipcRenderer.on('board-focus', listener)
    return () => { ipcRenderer.off('board-focus', listener) }
  },
  onAppFocus(callback) {
    const listener = () => callback()
    if (!focusSubscribers.size) ipcRenderer.on('app-focus', dispatchFocus)
    focusSubscribers.add(listener)
    return () => {
      if (focusSubscribers.delete(listener) && !focusSubscribers.size) ipcRenderer.off('app-focus', dispatchFocus)
    }
  },
  pluginAction: action => ipcRenderer.invoke('plugin-action', action),
  openPluginSurface: (token, spec) => ipcRenderer.invoke('open-plugin-surface', token, spec),
  closePluginSurface: token => ipcRenderer.invoke('close-plugin-surface', token),
  pluginSurface: (token, operation) => ipcRenderer.invoke('plugin-surface', token, operation),
  onPluginSurface(callback) {
    const listener = (_event: unknown, token: string, frame: any) => callback(token, frame)
    ipcRenderer.on('plugin-surface-frame', listener)
    return () => { ipcRenderer.off('plugin-surface-frame', listener) }
  },
  onPluginCommand(callback) {
    const listener = (_event: unknown, command: any) => callback(command)
    ipcRenderer.on('plugin-command', listener)
    return () => { ipcRenderer.off('plugin-command', listener) }
  }
} satisfies Bridge)
