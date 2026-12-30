/**
 * The outline of a macOS popover: its body and its arrow as one path, so the glass, the
 * border and the shadow run unbroken from the body around the arrow, as NSPopover draws them.
 * The measurements are the native popover's (macOS 26, read from the screen fixtures at 1x):
 * 20-point corners, an arrow 11 points deep with 45-degree sides, a rounded tip and softened
 * feet, 25 points wide where its sides meet the body.
 */

export type PopoverEdge = 'top' | 'bottom' | 'left' | 'right'

/** The corner radius of the body. */
export const POPOVER_CORNER_RADIUS = 20
/** How far the arrow's tip stands off the body. */
export const POPOVER_ARROW_DEPTH = 11
/** The arrow's width where it meets the body. */
export const POPOVER_ARROW_WIDTH = 25

/** The 45-degree sides would meet this far off the body; the rounded tip stops at the depth. */
const APEX = POPOVER_ARROW_WIDTH / 2
const TIP_RADIUS = (APEX - POPOVER_ARROW_DEPTH) / (Math.SQRT2 - 1)
const FOOT_RADIUS = 6
/** How far the foot's curve reaches along the body edge and along the arrow's side. */
const FOOT_REACH = FOOT_RADIUS * Math.tan(Math.PI / 8)

/** How far the arrow's center stays from an end of its edge: clear of the corner and its curve. */
export const POPOVER_ARROW_CLEARANCE = POPOVER_CORNER_RADIUS + APEX + FOOT_REACH

/**
 * The corner radius of a popover `along` long on its arrow's edge and `across` deep: short
 * popovers (a one-line hint with a side arrow) round their corners less, so the arrow still fits
 * between them and the outline never folds back on itself.
 */
function cornerRadius(along: number, across: number): number {
  return Math.max(0, Math.min(POPOVER_CORNER_RADIUS, across / 2, along / 2 - APEX - FOOT_REACH))
}

/** Where the arrow's center may sit along its edge. */
export function popoverArrowRange(along: number, across = Infinity): [number, number] {
  const min = Math.min(cornerRadius(along, across) + APEX + FOOT_REACH, along / 2)
  return [min, Math.max(min, along - min)]
}

const round = (value: number) => Math.round(value * 1000) / 1000

/**
 * The outline of a `width` × `height` popover whose arrow sits on `edge`, centered `center`
 * points along that edge (from the left for top and bottom, from the top for left and right),
 * offset by `inset` so the path can sit in a box that also holds the arrow and the shadow.
 */
export function popoverPath(width: number, height: number, edge: PopoverEdge, center: number, inset = 0): string {
  // Draw with the arrow on the top edge in (u, v): u along the edge, v into the body. Then turn
  // it onto the real edge; every turn keeps the drawing direction, so the arcs keep their sweep.
  const along = edge === 'top' || edge === 'bottom' ? width : height
  const across = edge === 'top' || edge === 'bottom' ? height : width
  const local = edge === 'top' ? center : edge === 'bottom' ? width - center : edge === 'left' ? height - center : center
  const [min, max] = popoverArrowRange(along, across)
  const c = Math.min(Math.max(local, min), max)
  const place = (u: number, v: number): string => {
    const [x, y] = edge === 'top' ? [u, v] : edge === 'bottom' ? [width - u, height - v]
      : edge === 'left' ? [v, height - u] : [width - v, u]
    return `${round(x + inset)} ${round(y + inset)}`
  }
  const r = cornerRadius(along, across)
  const side = TIP_RADIUS / Math.SQRT2
  const foot = FOOT_REACH / Math.SQRT2
  const arc = (radius: number, sweep: 0 | 1, u: number, v: number) => `A ${round(radius)} ${round(radius)} 0 0 ${sweep} ${place(u, v)}`
  return [
    `M ${place(0, r)}`,
    arc(r, 1, r, 0),
    `L ${place(c - APEX - FOOT_REACH, 0)}`,
    arc(FOOT_RADIUS, 0, c - APEX + foot, -foot),
    `L ${place(c - side, -APEX + side)}`,
    arc(TIP_RADIUS, 1, c + side, -APEX + side),
    `L ${place(c + APEX - foot, -foot)}`,
    arc(FOOT_RADIUS, 0, c + APEX + FOOT_REACH, 0),
    `L ${place(along - r, 0)}`,
    arc(r, 1, along, r),
    `L ${place(along, across - r)}`,
    arc(r, 1, along - r, across),
    `L ${place(r, across)}`,
    arc(r, 1, 0, across - r),
    'Z',
  ].join(' ')
}
