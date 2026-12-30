import { inflateSync } from 'node:zlib'

/** An 8-bit RGB or RGBA PNG, as Playwright's screenshots are, decoded to RGBA rows. */
export type Bitmap = { width: number; height: number; rgba: Uint8Array }

export function decodePNG(png: Buffer): Bitmap {
  if (png.readUInt32BE(0) !== 0x89504e47) throw Error('Not a PNG')
  let offset = 8
  let width = 0, height = 0, channels = 0
  const data: Buffer[] = []
  while (offset < png.length) {
    const length = png.readUInt32BE(offset)
    const type = png.toString('ascii', offset + 4, offset + 8)
    const chunk = png.subarray(offset + 8, offset + 8 + length)
    if (type === 'IHDR') {
      width = chunk.readUInt32BE(0)
      height = chunk.readUInt32BE(4)
      const [depth, color, , , interlace] = chunk.subarray(8)
      channels = color === 6 ? 4 : color === 2 ? 3 : 0
      if (depth !== 8 || !channels || interlace) throw Error('Unsupported PNG format')
    } else if (type === 'IDAT') data.push(chunk)
    else if (type === 'IEND') break
    offset += 12 + length
  }
  const raw = inflateSync(Buffer.concat(data))
  const stride = width * channels
  const rows = new Uint8Array(height * stride)
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)]
    const line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1))
    for (let x = 0; x < stride; x++) {
      const left = x >= channels ? rows[y * stride + x - channels] : 0
      const up = y > 0 ? rows[(y - 1) * stride + x] : 0
      const corner = x >= channels && y > 0 ? rows[(y - 1) * stride + x - channels] : 0
      let value = line[x]
      if (filter === 1) value += left
      else if (filter === 2) value += up
      else if (filter === 3) value += (left + up) >> 1
      else if (filter === 4) {
        const estimate = left + up - corner
        const [a, b, c] = [Math.abs(estimate - left), Math.abs(estimate - up), Math.abs(estimate - corner)]
        value += a <= b && a <= c ? left : b <= c ? up : corner
      }
      rows[y * stride + x] = value & 255
    }
  }
  if (channels === 4) return { width, height, rgba: rows }
  const rgba = new Uint8Array(width * height * 4)
  for (let index = 0; index < width * height; index++) {
    rgba.set(rows.subarray(index * 3, index * 3 + 3), index * 4)
    rgba[index * 4 + 3] = 255
  }
  return { width, height, rgba }
}

export function pixel(bitmap: Bitmap, x: number, y: number): [number, number, number] {
  const index = (Math.min(bitmap.height - 1, y) * bitmap.width + Math.min(bitmap.width - 1, x)) * 4
  return [bitmap.rgba[index], bitmap.rgba[index + 1], bitmap.rgba[index + 2]]
}

/** The pixel at a normalized position, as the native cases' assertPixel samples it. */
export function pixelAt(bitmap: Bitmap, normalizedX: number, normalizedY: number) {
  return pixel(bitmap, Math.floor(bitmap.width * normalizedX), Math.floor(bitmap.height * normalizedY))
}

function isAccent([red, green, blue]: number[]) {
  return blue >= 170 && blue - red >= 120 && green <= 170
}

/** The share of accent-blue pixels, as the native cases' accentShare counts them. */
export function accentShare(bitmap: Bitmap) {
  let accent = 0
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) if (isAccent(pixel(bitmap, x, y))) accent++
  return accent / (bitmap.width * bitmap.height)
}

/** The mean color of the accent pixels, to tell the board's tint (#007ACC) from the system accent. */
export function accentMean(bitmap: Bitmap): number[] | undefined {
  const sum = [0, 0, 0]
  let count = 0
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) {
      const value = pixel(bitmap, x, y)
      if (!isAccent(value)) continue
      value.forEach((channel, index) => { sum[index] += channel })
      count++
    }
  return count ? sum.map(channel => channel / count) : undefined
}

/**
 * inkColor(of:): the mean colour, in 0…1, of an element's coloured pixels, or undefined when it draws
 * none, as grey text on a neutral background.
 */
export function inkColor(bitmap: Bitmap): [number, number, number] | undefined {
  const sum: [number, number, number] = [0, 0, 0]
  let count = 0
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) {
      const value = pixel(bitmap, x, y)
      const [most, least] = [Math.max(...value), Math.min(...value)]
      if (most / 255 <= 0.25 || (most - least) / most <= 0.35) continue
      value.forEach((channel, index) => { sum[index] += channel / 255 })
      count++
    }
  return count < 8 ? undefined : [sum[0] / count, sum[1] / count, sum[2] / count]
}

/** colorDistance: the largest channel difference between two ink colours; a missing one is infinitely far. */
export const colorDistance = (a?: number[], b?: number[]) => a && b ? Math.max(...a.map((channel, index) => Math.abs(channel - b[index]))) : Infinity

/** How many pixels wide an element's text is drawn, from its first to its last column that differs from its corner. */
export function inkWidth(bitmap: Bitmap): number {
  const background = pixel(bitmap, 0, 0)
  let first = Infinity, last = -1
  for (let x = 0; x < bitmap.width; x++)
    for (let y = 0; y < bitmap.height; y++) {
      if (Math.max(...pixel(bitmap, x, y).map((channel, index) => Math.abs(channel - background[index]))) <= 48) continue
      first = Math.min(first, x)
      last = x
      break
    }
  return last < 0 ? 0 : last - first + 1
}
