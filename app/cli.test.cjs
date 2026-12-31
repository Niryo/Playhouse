const { test } = require('node:test')
const assert = require('node:assert/strict')
const { parse } = require('./src/main/cli/parse.cjs')
const { configure } = require('./src/main/cli/request.cjs')
const { hook, allowsRestrictedRequest } = require('./src/main/cli/side-chat.cjs')
const { commands, helpText } = require('./src/main/cli/catalog.cjs')

test('command catalog and help filters', () => {
  assert.equal(new Set(commands.map(c => c.usage)).size, commands.length)
  for (const entry of commands) {
    assert.ok(entry.summary)
    for (const words of entry.words.reduce((paths, choices) => paths.flatMap(p => choices.map(c => [...p, c])), [[]])) {
      assert.ok(entry.matches(words))
      assert.ok(helpText(['help', ...words], 'cli').includes('  playhouse ' + entry.usage + '\n'))
    }
  }
  assert.equal(helpText(['task', 'pr', '--help'], 'cli'), helpText(['help', 'task', 'pr'], 'cli'))
  assert.doesNotMatch(helpText(['help', '--for', 'side-chat'], 'cli'), /--submitted|task outcome/)
  assert.equal(helpText(['conversation', 'send', 'id', '--message', '--help'], 'cli'), undefined)
  assert.throws(() => parse(['task', 'bogus']), /playhouse help task/)
})

test('task mutation arrays, worktree ownership and missing arguments', () => {
  assert.deepEqual(parse(['task', 'todo', 'add', 'id', '--title', 'a', '--title', 'b']).arguments, { taskID: 'id', titles: ['a', 'b'] })
  assert.deepEqual(parse(['task', 'create', '--title', 'T', '--prompt', 'P', '--repo', '/a', '--branch', '/a=work']).arguments.repositories,
    [{ repositoryPath: '/a', branch: 'work', branchFrom: null, mergeTarget: null }])
  assert.throws(() => parse(['task', 'repository', 'remove', 'id']))
  assert.throws(() => parse(['task', 'prompt', 'id', '--text', ' ', '--submitted', 'true']))
  assert.throws(() => parse(['schedule', 'set', 'id', '--once', 'time', '--repeat', 'daily']))
})

test('provider selection, answers and fixture isolation', () => {
  for (const provider of ['claude', 'codex', 'opencode']) {
    assert.deepEqual(parse(['conversation', 'provider', 'id', 'set', provider, '--keep-default']),
      { command: 'conversation.provider.set', arguments: { taskID: 'id', provider, remembersDefault: false } })
  }
  const request = parse(['conversation', 'send', 'id', '--answer', 'choice=one', '--answer', 'choice=two'])
  assert.deepEqual(request.arguments.answers.choice, ['one', 'two'])
  const env = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: '/fixture', PATH: '/bin', OTHER: 'unused' }
  assert.deepEqual(configure(request, 'id', env, false).environment, { PATH: '/bin' })
  assert.equal(configure(request, 'id', env, false).arguments.__codexExecutable, undefined)
  assert.equal(configure(request, 'id', env, true).arguments.__codexExecutable, '/fixture')
})

test('side chat permits a single board read and denies extra commands', () => {
  const bash = command => hook(JSON.stringify({ tool_name: 'Bash', tool_input: { command: "'" + __filename + "' " + command } }), __filename)
  assert.equal(bash('task list'), undefined)
  for (const cmd of ['task list; echo test', 'task list | cat', 'task prompt id --text x --submitted true', 'task delete id']) {
    assert.equal(bash(cmd).hookSpecificOutput.permissionDecision, 'deny')
  }
})

test('sandbox and CLI agree on conversation reads and restricted prompts', () => {
  for (const action of ['read', 'outline']) {
    assert.equal(allowsRestrictedRequest(parse(['conversation', action, 'id'])), true)
  }
  for (const extra of [{ status: 'In Progress' }, { submitted: true }]) {
    const request = parse(['task', 'prompt', 'id', '--text', 'description'])
    assert.equal(allowsRestrictedRequest(request), true)
    Object.assign(request.arguments, extra)
    assert.equal(allowsRestrictedRequest(request), false)
  }
  assert.equal(allowsRestrictedRequest(parse(['task', 'start', 'id'])), false)
})

test('reject ambiguous worktree removals, invalid side-chat sources and unreadable images', () => {
  for (const selector of ['--worktree', '--worktree-branch']) {
    assert.throws(() => parse(['task', 'repository', 'remove', 'id', '--repo', '/a', selector, 'b', '--all-worktrees']), /--all-worktrees/)
  }
  for (const extra of [[], ['--selection', 'text', '--side-chat', 'id'], ['--side-chat', 'id', '--source', '{}']]) {
    assert.throws(() => parse(['conversation', 'side-chat', 'id', '--message', 'test', ...extra]))
  }
  assert.throws(() => parse(['conversation', 'present-image', 'id', '--image', __filename + '/missing']))
})

test('edit a pending worktree selected by branch', () => {
  const args = parse(['task', 'repository', 'edit', 'id', '--worktree', '/a', '--worktree-branch', 'topic',
    '--branch', 'replacement', '--branch-from', 'main']).arguments
  assert.equal(args.worktreeBranch, 'topic')
})
