import { mount } from 'svelte'
import App from './App.svelte'

declare global {
  interface Window {
    reader: { history(id:number): Promise<string>, painted(): void, done(stats:object):void }
  }
}
mount(App,{target:document.getElementById('app')!})
