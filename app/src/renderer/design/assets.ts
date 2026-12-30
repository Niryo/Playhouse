/**
 * The app's named images (Playhouse/Assets.xcassets), which an Icon atom's `asset` names: drawn as
 * a template in the icon's color, or in their own colors with `original`.
 */
const svgs = import.meta.glob('../../../../Playhouse/Assets.xcassets/*.imageset/*.svg', {
  query: '?url', import: 'default', eager: true
}) as Record<string, string>
const pngs = import.meta.glob('../../../../Playhouse/Assets.xcassets/*.imageset/*@2x.png', {
  query: '?url', import: 'default', eager: true
}) as Record<string, string>

export const assets: ReadonlyMap<string, string> = new Map([...Object.entries(svgs), ...Object.entries(pngs)].map(([path, url]) => {
  const set = path.split('/').at(-2)!
  return [set.slice(0, -'.imageset'.length), url]
}))
