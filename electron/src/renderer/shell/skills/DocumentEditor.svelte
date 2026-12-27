<!--
  A skill's, rule's or server's text in a panel (PHNativeTextEditor): a plain monospaced text area
  that fills the panel's content, read-only for a file Playhouse may not change.
-->
<script lang="ts">
  let { testID, text, readOnly = false, change }: { testID: string; text: string; readOnly?: boolean; change: (text: string) => void } = $props()
</script>

<textarea class="editor" data-testid={testID} value={text} readonly={readOnly} spellcheck="false" aria-label="Text"
  oninput={event => change((event.currentTarget as HTMLTextAreaElement).value)}></textarea>

<style>
  .editor {
    box-sizing: border-box; flex: 1 1 auto; width: 100%; min-height: 160px; height: 100%; resize: none; margin: 0; padding: 6px 4px;
    border: none; outline: none; background: transparent; color: var(--ph-color-primary); font: 12px ui-monospace, Menlo, monospace;
  }
</style>
