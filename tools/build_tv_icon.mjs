// Apple TV icon and Top Shelf pictures, drawn from the same skull as the iPhone/Mac icon
// (Resources/piratic.icon). Run after changing the mark: `node tools/build_tv_icon.mjs`
// (needs Playwright's Chromium).
//
// Three layers for the tvOS parallax: Back = the iPhone icon's near-black gradient (opaque,
// full bleed), Middle = the bones, Front = the skull with see-through eyes. No shadow or gloss
// is drawn: the system adds its own when the icon is focused.
import { readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const { chromium } = createRequire(import.meta.url)('playwright')
const resources = join(dirname(fileURLToPath(import.meta.url)), '../Piratic/Resources')
const brand = join(resources, 'Assets.xcassets/AppIcon.brandassets')

const source = readFileSync(join(resources, 'piratic.icon/Assets/piratic.svg'), 'utf8')
const parts = source.match(/ d="([^"]+)"/)[1].match(/M[^M]+/g)
if (parts.length !== 9) throw new Error(`the mark has ${parts.length} parts, not 9: check which are bones`)
const boneParts = [0, 1, 6, 7]
const bones = parts.filter((_, index) => boneParts.includes(index)).join('')
const skull = parts.filter((_, index) => !boneParts.includes(index)).join('')

/// The mark's share of the picture's height, where its middle sits, and its lower edge's grey.
/// The icon's stays inside the zone the focused icon never crops. The shelf's is level with the
/// Settings gear, the middle of the room above the Dock (Sasha, 2026-12-26: any higher «выглядит
/// как огромный баг»). tvOS 27 draws the 720 rows 785 points high, then fills the screen below
/// with rows 720…450 flipped and blurred: a mark reaching past 450 glows under the Dock, so its
/// size is what fits above that line.
const mark = {
  icon: { share: 0.62, middle: 0.5, foot: '#cfcfd2' },
  shelf: { share: 0.28, middle: 358 / 720, foot: '#b4b4b8' },
}

function svg({ width, height, scale, share, middle, foot, layers }, box) {
  const k = (height * share) / box.height
  const x = width / 2 - k * (box.x + box.width / 2)
  const y = height * middle - k * (box.y + box.height / 2)
  const path = (d) => `<path d="${d}" fill="url(#mark)" transform="translate(${x} ${y}) scale(${k})"/>`
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${width * scale}" height="${height * scale}" viewBox="0 0 ${width} ${height}">
    <defs>
      <linearGradient id="back" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#1c1c1e"/><stop offset="1" stop-color="#0a0a0b"/></linearGradient>
      <linearGradient id="mark" gradientUnits="userSpaceOnUse" x1="0" x2="0" y1="${box.y}" y2="${box.y + box.height}"><stop offset=".35" stop-color="#fff"/><stop offset="1" stop-color="${foot}"/></linearGradient>
    </defs>
    ${layers.includes('back') ? `<rect width="${width}" height="${height}" fill="url(#back)"/>` : ''}
    ${layers.includes('bones') ? path(bones) : ''}
    ${layers.includes('skull') ? path(skull) : ''}
  </svg>`
}

const icon = (name, width, height, scales) =>
  [['Back', 'back'], ['Middle', 'bones'], ['Front', 'skull']].map(([file, layer]) => ({
    dir: `${name}.imagestack/${file}.imagestacklayer/Content.imageset`,
    file, width, height, scales, ...mark.icon, layers: [layer],
  }))
const shelf = (name, file, width) => ({
  dir: `${name}.imageset`, file, width, height: 720, scales: [1, 2], ...mark.shelf, layers: ['back', 'bones', 'skull'],
})
const pictures = [
  ...icon('App Icon', 400, 240, [1, 2]),
  ...icon('App Icon - App Store', 1280, 768, [1]), // Xcode takes one file here, no 2x
  shelf('Top Shelf Image', 'TopShelf', 1920),
  shelf('Top Shelf Image Wide', 'TopShelfWide', 2320),
]

const browser = await chromium.launch()
const page = await browser.newPage()
await page.setContent(source)
const box = await page.evaluate(() => {
  const { x, y, width, height } = document.querySelector('path').getBBox()
  return { x, y, width, height }
})
const files = []
for (const picture of pictures) {
  const images = []
  for (const scale of picture.scales) {
    const filename = `${picture.file}${scale === 2 ? '@2x' : ''}.png`
    const path = join(brand, picture.dir, filename)
    await page.setViewportSize({ width: picture.width * scale, height: picture.height * scale })
    await page.setContent(`<style>html,body{margin:0}svg{display:block}</style>${svg({ ...picture, scale }, box)}`)
    await page.screenshot({ path, omitBackground: !picture.layers.includes('back') })
    images.push({ filename, idiom: 'tv', ...(picture.scales.length > 1 && { scale: `${scale}x` }) })
    files.push(path)
  }
  const json = JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2)
  writeFileSync(join(brand, picture.dir, 'Contents.json'), json.replace(/":/g, '" :') + '\n')
}
await browser.close()
console.log(`${files.length} pictures written`)
