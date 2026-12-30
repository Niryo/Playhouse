import { nativeImage } from 'electron'

/** A composer holds 8 images; one more is enough to report the overflow, so no more are decoded. */
export const maxEncodedFiles = 9

/** The extensions the attach panel offers: the image types the native panel's filter allows. */
export const imageExtensions = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'heif', 'tif', 'tiff', 'bmp']

/** The largest encoded image a message carries (MacPlatformServices.attachmentImage). */
const maxBytes = 10_000_000
/** The longest side an oversized picture is decoded at, and the bound a shrinking PNG starts from. */
const maxDimension = 1600

/** The composer's message for an image it cannot attach (TaskConversationView.addImageData). */
export const invalidImageMessage = 'Choose up to 8 valid images that fit within 10 MB after encoding.'

/**
 * One attachment as the native composer encodes it: a picture too large to send as it is is
 * decoded at a bounded size and sent as JPEG; any other is sent as PNG, shrunk until it fits.
 * Undefined when the bytes are not an image Chromium can decode.
 */
export function attachmentImage(bytes: Buffer): string | undefined {
  const image = nativeImage.createFromBuffer(bytes)
  if (image.isEmpty()) return undefined
  const oversized = bytes.length > maxBytes
  if (oversized) {
    const { width, height } = image.getSize()
    const scale = Math.min(1, maxDimension / Math.max(width, height))
    const jpeg = image.resize({ width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)), quality: 'best' }).toJPEG(80)
    if (jpeg.length <= maxBytes) return `data:image/jpeg;base64,${jpeg.toString('base64')}`
  } else {
    const png = image.toPNG()
    if (png.length <= maxBytes) return `data:image/png;base64,${png.toString('base64')}`
  }
  const { width, height } = image.getSize()
  const scale = Math.min(1, maxDimension / Math.max(width, height))
  let w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale))
  while (w > 0 && h > 0) {
    const png = image.resize({ width: w, height: h, quality: 'best' }).toPNG()
    if (png.length <= maxBytes) return `data:image/png;base64,${png.toString('base64')}`
    w = Math.floor(w * 0.8)
    h = Math.floor(h * 0.8)
  }
  return undefined
}

/**
 * Encodes chosen, pasted or dropped files: one unreadable, over-limit or non-image file does not
 * drop the rest, and each rejected one comes back with the native message for it.
 */
export async function encodeAttachments(files: { name: string; bytes: Buffer | undefined }[]): Promise<{ images: string[]; errors: string[] }> {
  const images: string[] = []
  const errors: string[] = []
  for (const file of files) {
    // Decoding is synchronous: other IPC (turn events, history reads) runs between images.
    await new Promise(resolve => setImmediate(resolve))
    if (!file.bytes) {
      errors.push(`Only images can be attached for now; ${file.name} is not an image.`)
      continue
    }
    const url = attachmentImage(file.bytes)
    if (url) images.push(url)
    else errors.push(invalidImageMessage)
  }
  return { images, errors }
}
