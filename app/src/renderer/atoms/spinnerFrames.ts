// The frames of AppKit's spinning progress view (NSProgressIndicator), measured from the sprite its
// layer steps through: 8 round spokes, 24 frames a turn. In the first frame the top spoke is the
// strongest and each spoke counterclockwise from it is one step older and fainter. A spoke fades
// evenly for 7 steps, then brightens again over the last one.

export const frameCount = 24
const spokes = 8
/** A spoke's opacity when it is newest, and what it loses with each step it ages. */
const newest = 0.55
const fade = 0.07

function opacity(age: number): number {
  const faded = Math.min(age, spokes - 1)
  const returning = Math.max(0, age - (spokes - 1))
  const oldest = newest - fade * (spokes - 1)
  return newest - fade * faded + (newest - oldest) * returning
}

function strip(): string {
  let lines = ''
  for (let frame = 0; frame < frameCount; frame++)
    for (let spoke = 0; spoke < spokes; spoke++) {
      const age = (frame * spokes / frameCount - spoke + spokes) % spokes
      lines += `<line x1="16" y1="2" x2="16" y2="8" opacity="${opacity(age).toFixed(3)}" transform="translate(${frame * 32} 0) rotate(${spoke * 360 / spokes} 16 16)"/>`
    }
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${frameCount * 32} 32" preserveAspectRatio="none">`
    + `<g stroke="#000" stroke-width="3.7" stroke-linecap="round">${lines}</g></svg>`
}

/** Every frame side by side, as a mask image `frameCount` spinners wide. */
export const frameStrip = `url("data:image/svg+xml,${encodeURIComponent(strip())}")`
