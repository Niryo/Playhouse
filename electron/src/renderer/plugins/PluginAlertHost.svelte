<!-- The window's plugin alert (alerts.svelte.ts), over every page. -->
<script lang="ts">
  import Alert from '../shell/Alert.svelte'
  import { pluginAlerts } from './alerts.svelte'
</script>

{#if pluginAlerts.alert}<Alert alert={pluginAlerts.alert} close={() => { pluginAlerts.alert = undefined }} />{/if}
