<!--
  The Suggestions from modal (SuggestionsFolderPromptModifier), built from the same atoms: the
  undismissable sheet asking where the repositories live, its message, an error when the chosen
  folder can't be used, and Choose Folder…, which opens the folder panel and saves the folder as
  the default parent through the settings command the CLI runs. It opens at launch, and when
  a send or a schedule needs the folder (suggestionsFolder.svelte.ts) and stays until a folder is set; a cancelled panel brings it
  back. A folder saved elsewhere (Settings, the CLI) closes it too.
-->
<script lang="ts">
  import { onDestroy } from 'svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { TreeBuilder } from './board/model'
  import { suggestionsFolderPrompt } from './suggestionsFolder.svelte'

  let error = $state<string | undefined>()
  /** Hidden while its folder panel is open, as the native sheet closes before the panel opens. */
  let choosing = $state(false)

  async function hasFolder(): Promise<boolean> {
    try { return (await window.playhouse.generalSettings()).defaultParentAvailable } catch { return false }
  }

  // The prompt shows only while no folder is set: one saved meanwhile closes it.
  let poll: ReturnType<typeof setInterval> | undefined
  $effect(() => {
    if (!suggestionsFolderPrompt.open) return
    error = undefined
    const check = async () => { if (await hasFolder()) suggestionsFolderPrompt.open = false }
    void check()
    poll = setInterval(() => void check(), 500)
    return () => { clearInterval(poll); poll = undefined }
  })
  onDestroy(() => clearInterval(poll))

  async function chooseFolder() {
    choosing = true
    try {
      const chosen = await window.playhouse.chooseFolder(undefined).catch(() => null)
      if (!chosen) return
      const result = await window.playhouse.changeSetting({ op: 'set-parent', path: chosen })
      if (result.ok) {
        error = undefined
        suggestionsFolderPrompt.open = false
      } else {
        error = `Couldn't use that folder: ${result.message}`
      }
    } finally {
      choosing = false
    }
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const content = [
      b.node('Text', {
        text: 'Choose the folder that holds all of your Git repositories, so Playhouse can suggest repositories from there. You can change it later in Settings.',
        testID: 'suggestions-folder-prompt-message', fillWidth: true
      }),
      ...(error ? [b.node('Label', { text: error, icon: 'exclamationmark.triangle.fill', size: 11, weight: 'medium', color: 'red' })] : []),
      b.node('Stack', { axis: 'h' }, [
        b.node('Spacer'),
        b.node('Button', { style: 'prominent', shortcut: 'default', testID: 'suggestions-folder-prompt-choose-button', help: 'Choose the folder that holds your repositories' },
          [b.node('Text', { text: 'Choose Folder…' })], event => { if (event === 'onPress') void chooseFolder() }, ['onPress'])
      ])
    ]
    const tree = b.node('Modal', {
      isPresented: suggestionsFolderPrompt.open && !choosing, width: 440, title: 'Where do your repositories live?',
      icon: 'folder.badge.gearshape', dismissible: false, testID: 'suggestions-folder-prompt'
    }, [b.node('Stack', { width: 0, height: 0 }), ...content])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="presenter"><AtomNode node={built.tree} /></div>

<style>
  .presenter { position: absolute; width: 0; height: 0; overflow: hidden; }
</style>
