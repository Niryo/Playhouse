<!--
  The Skills Page example (SkillsPageComparison): SkillsPage.js above the Skills modal's header and
  gallery (SkillsPageComposite, from the gallery the app's Skills page draws), each 740 points wide.
-->
<script lang="ts">
  import ExamplePage from '../ExamplePage.svelte'
  import SkillsPageComposite from '../SkillsPageComposite.svelte'
  import { samples } from '../samples'
</script>

<ExamplePage title="Skills Page" page="SkillsPage" id="skills-page" width={740} stacked>
  {#snippet native()}<SkillsPageComposite skillsPage={samples.skillsPage} />{/snippet}
</ExamplePage>
