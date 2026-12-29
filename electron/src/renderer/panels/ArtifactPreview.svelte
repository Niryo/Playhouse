<!--
  A published artifact's preview (PHNativeArtifactPreview, MacArtifactPreview): an HTML page in a
  sandboxed frame that runs no script, loads nothing from outside the document and navigates
  nowhere; a PDF drawn page by page scaled to the pane's width (PDFView.autoScales); or a video with
  inline controls. PDF and video stream from main (playhouse-artifact:), which serves only the
  preview the daemon lists for this artifact. A preview that can't be read says so.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { Artifact } from '../../api'

  let { taskID, artifact }: { taskID: string; artifact: Artifact } = $props()

  const url = $derived(`playhouse-artifact://preview/${taskID}/${artifact.id}/${artifact.revision ?? ''}`)
  let html = $state<string | null | undefined>()
  let failed = $state(false)
  let pages: HTMLElement | undefined = $state()
  let width = $state(0)

  $effect(() => {
    if (artifact.format !== 'html') return
    const current = url
    html = undefined
    void window.playhouse.artifactDocument(taskID, artifact.id).then(document => { if (current === url) html = document })
  })

  /** The PDF, drawn into one canvas per page at the pane's width, redrawn when it resizes. */
  let pdf: import('pdfjs-dist').PDFDocumentProxy | undefined = $state.raw()
  $effect(() => {
    if (artifact.format !== 'pdf') return
    const current = url
    failed = false
    pdf = undefined
    let loaded: import('pdfjs-dist').PDFDocumentProxy | undefined
    void (async () => {
      try {
        const pdfjs = await import('pdfjs-dist')
        pdfjs.GlobalWorkerOptions.workerPort ??= new Worker(new URL('./pdf.worker.ts', import.meta.url), { type: 'module' })
        const response = await fetch(current)
        if (!response.ok) throw Error('Preview unavailable')
        const data = new Uint8Array(await response.arrayBuffer())
        loaded = await pdfjs.getDocument({ data, disableAutoFetch: true }).promise
        if (current !== url || !loaded.numPages) throw Error('Preview unavailable')
        pdf = loaded
      } catch {
        if (current === url) failed = true
      }
    })()
    return () => { void loaded?.destroy() }
  })

  $effect(() => {
    const documentProxy = pdf, host = pages, available = width
    if (!documentProxy || !host || available <= 0) return
    let cancelled = false
    void (async () => {
      const canvases: HTMLCanvasElement[] = []
      for (let number = 1; number <= documentProxy.numPages && !cancelled; number++) {
        const page = await documentProxy.getPage(number)
        const base = page.getViewport({ scale: 1 })
        const scale = Math.max(0.1, (available - 16) / base.width)
        const viewport = page.getViewport({ scale: scale * devicePixelRatio })
        const canvas = document.createElement('canvas')
        canvas.width = Math.floor(viewport.width)
        canvas.height = Math.floor(viewport.height)
        canvas.style.width = `${Math.floor(viewport.width / devicePixelRatio)}px`
        canvas.style.height = `${Math.floor(viewport.height / devicePixelRatio)}px`
        await page.render({ canvas, viewport }).promise
        canvases.push(canvas)
      }
      if (!cancelled) host.replaceChildren(...canvases)
    })().catch(() => { if (!cancelled) failed = true })
    return () => { cancelled = true }
  })

  let interacting = $state(false)
  let video: HTMLVideoElement | undefined = $state()
  onMount(() => () => {
    // AVPlayerView's dismantle: a closed preview stops playing.
    video?.pause()
  })
</script>

<div class="preview" data-testid="artifact-preview-{artifact.format}" bind:clientWidth={width}>
  {#if artifact.format === 'html'}
    {#if html}
      <iframe title={artifact.title} sandbox="" referrerpolicy="no-referrer" srcdoc={html}></iframe>
    {:else if html === null}
      <span class="unavailable">Preview unavailable</span>
    {:else}
      <span class="spinner" role="progressbar" aria-label="Loading"></span>
    {/if}
  {:else if artifact.format === 'pdf'}
    {#if failed}
      <span class="unavailable">Preview unavailable</span>
    {:else}
      <div class="pages" bind:this={pages} role="document" aria-label={artifact.title}></div>
      {#if !pdf}<span class="spinner overlay" role="progressbar" aria-label="Loading"></span>{/if}
    {/if}
  {:else}
    <!-- svelte-ignore a11y_media_has_caption -->
    <video bind:this={video} src={url} controls={interacting} tabindex="0"
      onpointerenter={() => interacting = true} onpointerleave={() => interacting = document.activeElement === video}
      onfocus={() => interacting = true} onblur={() => interacting = video?.matches(':hover') ?? false} preload="auto" aria-label={artifact.title} onerror={() => { failed = true }} class:hidden={failed}></video>
    {#if failed}<span class="unavailable">Preview unavailable</span>{/if}
  {/if}
</div>

<style>
  .preview { position: relative; flex: 1 1 auto; min-height: 0; display: flex; align-items: center; justify-content: center; }
  iframe { width: 100%; height: 100%; border: none; background: white; }
  .pages {
    align-self: stretch; width: 100%; overflow-y: auto; display: flex; flex-direction: column; align-items: center; gap: 8px; padding: 8px 0;
    box-sizing: border-box; background: var(--ph-color-window); justify-content: safe center;
  }
  .pages :global(canvas) { flex-shrink: 0; background: white; box-shadow: 0 1px 3px rgb(0 0 0 / 0.3); }
  video { width: 100%; height: 100%; background: black; object-fit: contain; }
  .hidden { display: none; }
  .unavailable { font-size: 13px; color: var(--ph-color-secondary); }
  .spinner {
    width: 14px; height: 14px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  .overlay { position: absolute; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
</style>
