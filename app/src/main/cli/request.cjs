const session = new Set(['HOME', 'LANG', 'LOGNAME', 'PATH', 'SHELL', 'SSH_AUTH_SOCK', 'TMPDIR', 'USER', '__CF_USER_TEXT_ENCODING'])
if (process.platform === 'linux') {
  session.add('XDG_DATA_HOME')
  session.add('XDG_RUNTIME_DIR')
}

const fixtures = {
  PLAYHOUSE_E2E_CLAUDE_WAKE_GRACE_SECONDS:'__wakeGrace',
  PLAYHOUSE_E2E_CLAUDE_WOKEN_SILENCE_GRACE_SECONDS:'__wakeSilence',
  PLAYHOUSE_E2E_BACKGROUND_JOB_WAIT_SECONDS:'__backgroundWait',
  PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS:'__backgroundPoll',
  PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS: '__historyDelay',
  PLAYHOUSE_E2E_CODEX_EXECUTABLE: '__codexExecutable',
  PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: '__claudeExecutable',
  PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: '__opencodeExecutable',
  PLAYHOUSE_E2E_PROVIDER_INSTALLER: '__providerInstaller',
  PLAYHOUSE_E2E_UPDATE_FEED_URL: '__updateFeedURL',
  PLAYHOUSE_E2E_UPDATE_API_URL: '__updateReleaseAPIURL',
  PLAYHOUSE_E2E_UPDATE_PUBLIC_KEY: '__updatePublicKey',
  PLAYHOUSE_E2E_UPDATE_TARGET_APP: '__updateTargetApp'
}

function configure(request, id, env, test) {
  const args = { ...request.arguments }
  if (env.CODEX_HOME) args.__codexHome = env.CODEX_HOME
  if (env.CLAUDE_CONFIG_DIR) args.__claudeConfigDirectory = env.CLAUDE_CONFIG_DIR
  if (test) {
    for (const [key, name] of Object.entries(fixtures)) if (env[key]) args[name] = env[key]
    if (env.PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN === '1') args.__submitWithoutTurn = true
  }
  return {
    version: 1, id, client:'cli', argumentNames:process.argv.filter(value=>/^--[a-z][a-z0-9-]*$/.test(value)).join(','), ...request, arguments: args,
    dataDirectory: env.PLAYHOUSE_DATA_DIRECTORY,
    defaultsSuite: test ? env.PLAYHOUSE_E2E_DEFAULTS_SUITE : undefined,
    worktreeDirectory: test ? env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY : undefined,
    environment: Object.fromEntries(Object.entries(env).filter(([key]) =>
      session.has(key) || test && key.startsWith('PLAYHOUSE_E2E_')))
  }
}

module.exports = { configure }
