// Allow provider session files and trailing protocol records to flush after the
// final result. Bound shutdown even if a provider ignores EOF.
async function finish(child) {
  if (child.finish) return child.finish()
  if (child.exitCode !== null || child.signalCode !== null || !child.pid) return
  await new Promise(resolve => {
    const terminate = setTimeout(() => child.kill(), 1500)
    const force = setTimeout(() => child.kill('SIGKILL'), 3000)
    child.once('exit', () => {
      child.stdout.destroy()
      child.stderr.destroy()
      clearTimeout(terminate)
      clearTimeout(force)
      resolve()
    })
    child.stdout.resume()
    child.stdin.end()
  })
}
module.exports = { finish }
