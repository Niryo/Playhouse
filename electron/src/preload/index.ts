import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../api'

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
  tasks: () => ipcRenderer.invoke('tasks'),
  doneTasks: (offset, limit) => ipcRenderer.invoke('done-tasks', offset, limit),
  searchArchive: (query, scope) => ipcRenderer.invoke('search-archive', query, scope),
  newTask: () => ipcRenderer.invoke('new-task'),
  moveTask: (taskID, status, options) => ipcRenderer.invoke('move-task', taskID, status, options ?? {}),
  renameTask: (taskID, title) => ipcRenderer.invoke('rename-task', taskID, title),
  deleteTask: taskID => ipcRenderer.invoke('delete-task', taskID),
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
  openCatalog: () => ipcRenderer.invoke('open-catalog'),
  setHighlight: enabled => ipcRenderer.invoke('set-highlight', enabled),
  onCommand(callback) {
    const listener = (_event: unknown, name: unknown) => { if (name === 'settings') callback(name) }
    ipcRenderer.on('command', listener)
    return () => { ipcRenderer.off('command', listener) }
  },
  settings: () => ipcRenderer.invoke('settings'),
  generalSettings: () => ipcRenderer.invoke('general-settings'),
  systemPrompts: () => ipcRenderer.invoke('system-prompts'),
  changeSetting: operation => ipcRenderer.invoke('change-setting', operation),
  onChange(callback) {
    const listener = () => callback()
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
  highlight: () => ipcRenderer.invoke('highlight'),
  onSelectAll(callback) {
    const listener = () => callback()
    ipcRenderer.on('select-all', listener)
    return () => { ipcRenderer.off('select-all', listener) }
  },
  history: (taskID, request) => ipcRenderer.invoke('history', taskID, request ?? {}),
  messageImages: (taskID, messageIDs) => ipcRenderer.invoke('message-images', taskID, messageIDs),
  toolCalls: (taskID, group, offset) => ipcRenderer.invoke('tool-calls', taskID, group, offset),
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
  sendChatBubble: message => ipcRenderer.invoke('send-chat-bubble', message),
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
  conversation: operation => ipcRenderer.invoke('conversation', operation),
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
  setAgentsInfoCollapsed: collapsed => ipcRenderer.invoke('set-agents-info-collapsed', collapsed)
} satisfies Bridge)
