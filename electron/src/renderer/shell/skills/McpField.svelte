<!--
  One of the MCP server editor's fields (McpServerEditorPanel): a rounded monospaced text field for
  the command or URL, or a text area for the arguments, environment and headers, one per line.
  Read-only when Playhouse leaves the server to its file.
-->
<script lang="ts">
  let { testID, label, text, placeholder = '', multiline = false, readOnly = false, change }: {
    testID: string; label: string; text: string; placeholder?: string; multiline?: boolean; readOnly?: boolean; change: (text: string) => void
  } = $props()
  const edit = (event: Event) => change((event.currentTarget as HTMLInputElement | HTMLTextAreaElement).value)
</script>

{#if multiline}
  <textarea class="field area" data-testid={testID} aria-label={label} value={text} readonly={readOnly} spellcheck="false" rows="3" oninput={edit}></textarea>
{:else}
  <input class="field" data-testid={testID} aria-label={label} value={text} {placeholder} readonly={readOnly} spellcheck="false" autocomplete="off" oninput={edit}>
{/if}

<style>
  .field {
    box-sizing: border-box; width: 100%; margin: 0; padding: 4px 7px; border: 1px solid var(--ph-color-separator); border-radius: 6px;
    background: var(--ph-control-fill); color: var(--ph-color-primary); font: 13px ui-monospace, Menlo, monospace; outline: none;
  }
  .field:focus { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .field[readonly] { color: var(--ph-color-secondary); }
  .area { min-height: 58px; resize: vertical; font-size: 12px; }
</style>
