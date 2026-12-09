# Editing renders and bringing them back into Icon Composer

Sometimes a detail can only be fixed by hand: a seam, a missing shadow, a highlight in the wrong place. This file covers editing rendered images in a bitmap editor such as Pixelmator Pro, and the rules for bringing the result back into Icon Composer.

## Getting images to edit

- **Layered passes:** `vitro passes X.icon --appearance dark` writes the render of one appearance as a folder of full-canvas 16-bit Display P3 PNGs, numbered bottom to top, with the blend mode in each file name, plus `00 Reference.png` (the complete render), `layers.json` and `README.txt`. Add `--plain` to split what Icon Composer and the system draw, `--size` for 256 to 4096 pixels (default 1024) and `--tint` for the tinted appearances. Stacked again, the files reproduce the render to within a hundredth of an 8-bit level; the command reports the figure. [Measured]
- **A flattened render** of one appearance, when no editing of separate effects is needed: `vitro render X.icon --appearance default --plain -o default.png`. Renders are 1024 × 1024 by default, transparent outside the icon's shape.
- The passes contain the icon inside its shape's square, without the outline highlight and outer shadow that Icon Composer adds. For each shown group, from the bottom:

| Pass | Blend mode | Content |
|---|---|---|
| Background | Normal | The background fill |
| Body | Normal | The glass itself, including refraction and blurred lower content seen through it |
| Drop Shadow | Normal | Shadow falling where nothing lies below the group |
| Cast Shadow | Multiply | Shadow cast onto lower groups, including what shows through the group |
| Dark Edges | Multiply | The dark rim along edges |
| Highlights | Linear Dodge | Edge light and specular highlights |
| Correction | Normal | Last, only when needed: the few pixels the passes above can't reach |

- A pass that changes no pixel by a full level is left out. Group names come from the document; an unnamed group takes the name of its main layer.
- The blend modes are computed on sRGB-encoded values with the W3C formulas that Pixelmator Pro and Photoshop use. Semitransparent pixels can't change color without changing alpha, so where a group is semitransparent its Body pass holds the finished look. Groups also affect each other at shared edges: turning on an upper group's highlights makes the lower group's edge more transparent. [Measured]
- Where a highlight lands on near-white glass, Linear Dodge clips at white, so the Highlights pass is white there at reduced opacity rather than the color it adds elsewhere.

## Glass maps

`vitro maps X.icon` writes, for each group with Liquid Glass, the maps the renderer computes before it draws the glass. They are read from the renderer's GPU work in a separate process; after a macOS update, run `vitro doctor` before relying on them. Every file is the whole canvas at X 0, Y 0, the same size as the passes (`--size`, default 1024), plus `maps.json` and `README.txt`. [Measured]

| Map | Content | Uses |
|---|---|---|
| height | 16-bit grey: 0.5 exactly on the shape's edge, rising inside toward 1 on a wide flat top, falling outside | A Levels or Curves adjustment around 0.5 makes a bevel mask that follows the renderer's own rounding; hand-drawn highlights and gradients clipped to it stay on the glass |
| direction | 16-bit RGB: the direction into the shape, red for x and green for y (downward), 0.5 for none | Light from one side: a gradient map on one channel picks out the edges that face it |
| shape | 16-bit grey: where the height reaches 0.5 | The group's outline as the renderer sees it, antialiased; a selection or mask |
| edge blur | 16-bit grey: the shape's edge, softened | What the chromatic shadow is colored through |

- The maps are the same in every appearance; `--appearance` only picks which groups are shown. The platform (round watch icons) and `--generation 26` change them. [Measured]
- A group whose layers all have Liquid Glass off has no maps; the renderer computes none for it. [Measured]
- The values are data and are stored unchanged, tagged so that 0.5 shows as mid grey. Edit copies, not the maps.
- `vitro passes X.icon --maps` writes them to a `Maps` folder inside the passes folder; with `--pixelmator` they become a hidden group "Maps" at the top of the document.
- To see them while editing, Vitro's View ▸ Glass Maps draws them over the canvas: Height as contour lines (the shape's edge, 0.5, in yellow), Direction as a hue, or Edge Blur. It shows the selected group, or every glass group when none is selected, and updates shortly after each edit.
- `vitro refraction X.icon` measures how each group with Refraction on bends what is behind it: per group, `<group> refraction.png` holds the offset in canvas points from each pixel to where the glass takes what it shows (R = 0.5 + x / 512, G = 0.5 + y / 512, y down) and how much of what is behind shows (B), plus `Refraction grid.png`, the icon with a grid as each group's glass shows it (its lines invert the colours below them, or turn black or white where the inverse would not stand out, as on middle grey). It is measured on the renderer's own output, so the group's strength and depth settings are included. Generation 26 hardly refracts. View ▸ Glass Maps ▸ Refraction draws the same grid over the canvas. [Measured]

## Pixelmator Pro

- `vitro passes X.icon --pixelmator` also opens the passes in Pixelmator Pro, without bringing it to the front, as one unsaved document: each pass is a layer with its blend mode set, and `00 Reference` is a hidden layer on top for comparison. The first run asks for permission to control Pixelmator Pro (Privacy & Security ▸ Automation). In a test, Pixelmator Pro's own export of the stacked document matched the reference to within one 8-bit level. [Measured]
- To stack them by hand: open `01` as a document, add the rest in order with higher numbers on top, and set each layer's blend mode to the one in its file name. Every layer is the whole canvas at X 0, Y 0.
- Pixelmator Pro crops transparent margins when it imports a PNG and centers the remaining content, which misaligns layers. The passes keep a nearly invisible pixel, alpha 1/65535, in two opposite corners to preserve the full canvas; keep such a pixel in any layer added by hand. [Measured]
- Export edited images as 16-bit PNG in Display P3.

## Bringing results back into Icon Composer

- **Default and dark: a flattened image works.** Merge the edited result into one 1024 × 1024 PNG (the passes' default size) and add it as a layer at scale 100 percent, centered, with the layer's Liquid Glass off, in a group with shadow, highlights and translucency off. Show it only in its appearance with `hidden-specializations`, and hide the original groups in that appearance. Icon Composer adds the outline highlight and outer shadow again. In a test, an unedited `00 Reference.png` brought back this way differed from the original icon by 0.07 levels on average and at most 3, at antialiased edges. [Measured]
- Bringing the passes back as separate layers, with multiply as Multiply and linear dodge as Plus Lighter, adds about 0.09 levels on average and up to 29 levels on individual pixels, because Icon Composer's blending differs slightly from Pixelmator Pro's. For an exact result, flatten before bringing it back. [Measured]
- **Clear and tinted: a flattened image doesn't work.** The mono appearances treat it as content and brighten it, a difference of 30 to 55 levels. Use patch layers instead, which `vitro patch` builds; see "Crossing strokes" in `techniques.md`. [Measured]
- Layers without glass still work in mono but are weakened: black darkens strokes but not the background, and white lightens only the background. All four mono appearances respond by a common factor, so one patch is a compromise between them. [Measured]
- A flattened image replaces the icon's live materials in that appearance: it no longer responds to lighting and tilt. Use this only for appearances where the hand-edited result matters more than the dynamic effect, and point this out.

## Pitfalls

- The renderer outputs extended-range sRGB with HDR headroom. Drawing it into an ordinary 8-bit Core Graphics context tone-maps it and darkens the image by about 4 levels. Draw into an extended-range context and clamp, or compare files written as PNG and read back. [Measured]
- `actool` rounds layer positions and downsamples bitmaps when it compiles an icon. Positions computed from icon.json are exact; compiled positions are not.
- In a compiled icon, hidden layers remain with opacity 0 and groups are never removed, so group indices include empty groups.
- The full-bleed output for the clear appearance is channel-encoded data for system compositing, red on black. Use the composited output for anything a person will look at.
- The renderer needs at least one group to produce an image; to render only the background, add a group at opacity 0.
