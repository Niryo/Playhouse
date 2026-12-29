import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { pluginFetchSource, startPluginFetchServer, waitForStableFrame } from './support/pluginServices'

/**
 * A plugin's fetch (PlayhouseUITests+Cases31): the page plugin's requests go through the daemon's
 * plugin runtime (net.fetch, answered by the same core `plugin render` uses) to a local fixture
 * server in the test process, never the internet. No provider takes part.
 */

const CASE = 'test_plugin_fetch_reaches_the_network'
// case-contract: test_plugin_fetch_reaches_the_network | Plugins have a fetch(url, options) global that makes HTTP and HTTPS requests from every placement, answered by the same core in the window and in `plugin render`; the cases reach a local fixture server instead of the internet. A fetch on mount shows the server's greeting; a GET resolves with its status, a response header read case-insensitively and a JSON body; a POST sends its method, headers and text body, which the server receives; a 404 resolves with ok false and its text body; a redirect is followed and reported as redirected with the final URL, while a URL with no path is not; a refused connection rejects with network_error; and a non-http URL such as file:// rejects with invalid_argument without any request. `plugin render` records each fetch in hostCalls as net.fetch with its arguments and result, and `plugin refresh` keeps a plugin that fetches on mount valid. In the window a page plugin from the board's sidebar shows the fetched greeting and each button's result.
test('test_plugin_fetch_reaches_the_network', async ({ playhouse }) => {
  const server = await startPluginFetchServer()
  try {
    writeInstalledPlugin(playhouse, 'fetcher', `var BASE = "${server.base}";\nvar CLOSED = "${server.closed}";\n` + pluginFetchSource,
      { placement: 'mainSidebar', presentation: 'page', name: 'Fetcher', icon: 'network' })
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    const plugins = refreshPlugins(playhouse).filter(plugin => plugin.builtIn !== true)
    expect(plugins.map(plugin => plugin.valid), `A plugin that fetches on mount stays valid: ${JSON.stringify(plugins)}`).toEqual([true])

    const entry = page.getByTestId('plugin-entry-fetcher')
    await expect(entry).toBeVisible({ timeout: 15_000 })
    await entry.click()
    const surface = page.getByTestId('plugin-surface-fetcher')
    await expect(surface, 'The fetch plugin opens.').toBeVisible({ timeout: 10_000 })
    await waitForStableFrame(surface, 'The page finishes sliding in before it is clicked.')
    const greeting = surface.getByTestId('fetch-greeting')
    await expect.poll(() => pluginText(greeting), { timeout: 15_000, message: "The plugin's fetch on mount reaches the server from the window." })
      .toBe('hello from the fixture')
    const status = surface.getByTestId('fetch-status')
    const press = async (testID: string, expected: string, message: string) => {
      await surface.getByTestId(testID).click()
      await expect.poll(() => pluginText(status), { timeout: 15_000, message }).toBe(expected)
    }
    await press('fetch-get', '200 playhouse hello from the fixture', 'A GET resolves with its status, a header and a JSON body.')
    await expect(page.getByTestId('kanban-header')).toBeHidden()
    await expect.poll(() => page.evaluate(() => {
      const title = document.querySelector('[data-testid="window-title-bar"]')!
      const sheet = document.querySelector('.board [data-atom="Page"] .clip.presented')!
      return sheet.getBoundingClientRect().top - title.getBoundingClientRect().bottom
    })).toBe(0)
    await attachScreenshot(page, CASE, 'A plugin page showing what it fetched from the network')
    await press('fetch-post', 'POST secret {"n":1}', 'A POST sends its method, header and body to the server.')
    await attachScreenshot(page, CASE, "The plugin's POST, echoed back by the server")
    await press('fetch-missing', '404 false nothing here', 'A 404 resolves with ok false and its text.')
    await press('fetch-redirect', 'true greeting 200', 'A redirect is followed.')
    await press('fetch-bare', 'false 404', 'A URL with no path is not reported as redirected.')
    await press('fetch-refused', 'error: network_error', 'A refused connection rejects with network_error.')
    await attachScreenshot(page, CASE, "A plugin's fetch to a closed port rejected with network_error")
    await press('fetch-file', 'error: invalid_argument', 'A file URL is refused.')
    await attachScreenshot(page, CASE, "A plugin's fetch refused for a file URL")
  } finally {
    await server.close()
  }
})
