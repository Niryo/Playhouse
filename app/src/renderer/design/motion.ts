/**
 * Motion shared by CSS and Svelte transitions. The durations are tokens.css's (--ph-duration-*),
 * read from the root so there is one source; under reduced motion the tokens are zero, so a
 * transition finishes at once instead of moving.
 */
import { cubicInOut } from 'svelte/easing'
import { fade, fly, slide, type FadeParams, type FlyParams, type SlideParams } from 'svelte/transition'

export type Duration = 'instant' | 'fast' | 'base' | 'slow'

/** The --ph-duration-<name> token in milliseconds, as the root resolves it now. */
export function duration(name: Duration): number {
  const value = getComputedStyle(document.documentElement).getPropertyValue(`--ph-duration-${name}`).trim()
  const ms = parseFloat(value)
  return Number.isFinite(ms) ? (value.endsWith('ms') ? ms : ms * 1000) : 0
}

/** Svelte's fade with the shared timing. */
export function phFade(node: Element, params: FadeParams & { speed?: Duration } = {}) {
  return fade(node, { easing: cubicInOut, ...params, duration: duration(params.speed ?? 'fast') })
}

/** Svelte's slide with the shared timing, as a Disclosure opens and closes. */
export function phSlide(node: Element, params: SlideParams & { speed?: Duration } = {}) {
  return slide(node, { easing: cubicInOut, ...params, duration: duration(params.speed ?? 'base') })
}

/** Svelte's fly with the shared timing, as a side panel or page slides in from an edge. */
export function phFly(node: Element, params: FlyParams & { speed?: Duration } = {}) {
  return fly(node, { easing: cubicInOut, ...params, duration: duration(params.speed ?? 'base') })
}
