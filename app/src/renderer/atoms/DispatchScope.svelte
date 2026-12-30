<!--
  Routes the atom events of the trees inside it to `dispatch`, for a tree one view builds and
  another hosts (the composer's question form, drawn as the transcript's last row).
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import { setDispatch } from './common'
  import type { Dispatch } from './types'

  let { dispatch, children }: { dispatch: Dispatch; children: Snippet } = $props()
  // svelte-ignore state_referenced_locally
  setDispatch((node, event, value) => dispatch(node, event, value))
</script>

{@render children()}
