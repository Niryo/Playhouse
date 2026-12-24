import { defineConfig } from 'electron-vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { resolve } from 'node:path'

export default defineConfig({
  main:{build:{rollupOptions:{input:resolve('main.cjs')}}},
  preload:{build:{rollupOptions:{input:resolve('preload.cjs')}}},
  renderer:{root:'.', plugins:[svelte()], build:{rollupOptions:{input:resolve('index.html')}}}
})
