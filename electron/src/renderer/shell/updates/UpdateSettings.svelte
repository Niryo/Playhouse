<!--
  Settings → Updates (UpdateSettingsSection): the running version with Check Now and what the last
  check found, why it failed, or that this build updates from source or must move to Applications.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from '../board/model'
  import { settingsTree } from './model'
  import { updates } from './state.svelte'

  onMount(() => updates.follow())
  const built = $derived.by(() => {
    const b = new TreeBuilder()
    return { tree: settingsTree(b, updates.state, action => updates.run(action)), builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
