import { resolve } from 'node:path'
import { defineConfig } from 'electron-vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'

export default defineConfig({
  // node-pty loads its native addon from its own package folder, so it stays a runtime require.
  main: { define: { 'process.env.PLAYHOUSE_TEST_BUILD': JSON.stringify(process.env.PLAYHOUSE_TEST_BUILD || '') }, build: { minify: true, rollupOptions: { external: ['node-pty', 'electron-updater'] } } },
  preload: { build: { minify: true } },
  renderer: {
    plugins: [
      svelte(),
      {
        // Monaco repeats editor registrations in its language modules. Keep the
        // tokenizers and viewer tools, but skip editing-only side effects.
        name: 'read-only-monaco',
        transform(code, id) {
          if (!id.includes('/monaco-editor/esm/vs/')) return
          return code.replace(/^import ['"](?:\.\.\/)*(?:\.\/|editor\/)contrib\/(?:codeAction|codelens|colorPicker|comment|dnd|dropOrPasteInto|format|inlineCompletions|inlayHints|inPlaceReplace|insertFinalNewLine|linkedEditing|parameterHints|rename|snippet|suggest)\/[^'"]+['"];?$/gm, '')
        }
      }
    ],
    // The syntax highlighting worker loads each grammar on demand, so it is an ES module.
    worker: { format: 'es' },
    // snapshot.html is the atom snapshot canvas (capture-atoms.mjs); the package leaves it out.
    build: { minify: true, rollupOptions: { input: { index: resolve(import.meta.dirname, 'src/renderer/index.html'), snapshot: resolve(import.meta.dirname, 'src/renderer/snapshot.html') } } }
  }
})
