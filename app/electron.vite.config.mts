import { resolve } from 'node:path'
import { defineConfig } from 'electron-vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'

export default defineConfig({
  // node-pty loads its native addon from its own package folder, so it stays a runtime require.
  main: { define: { 'process.env.PLAYHOUSE_TEST_BUILD': JSON.stringify(process.env.PLAYHOUSE_TEST_BUILD || '') }, build: { rollupOptions: { external: ['node-pty', 'electron-updater'] } } },
  preload: {},
  renderer: {
    plugins: [svelte()],
    // The syntax highlighting worker loads each grammar on demand, so it is an ES module.
    worker: { format: 'es' },
    // snapshot.html is the atom snapshot canvas (capture-atoms.mjs); the package leaves it out.
    build: { rollupOptions: { input: { index: resolve(import.meta.dirname, 'src/renderer/index.html'), snapshot: resolve(import.meta.dirname, 'src/renderer/snapshot.html') } } }
  }
})
