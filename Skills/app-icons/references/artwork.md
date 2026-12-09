# Preparing SVG and PNG artwork

Run `vitro check X.icon` after every change of artwork; it reports most of the problems below.

## SVG

### Convert strokes to outlines

- **The OS 26 renderer treats every SVG path as filled.** It ignores `fill="none"` on stroked paths, `fill-opacity="0"` and dashes, and counts shapes that are neither filled nor stroked as area. When the layer has a fill such as system light, the areas enclosed by strokes are painted solid. OS 27 doesn't have this problem, but the icon still breaks on OS 26. [Measured]
- Fix it in the design tool with Outline Stroke before exporting, or run `vitro fix strokes X.icon`, which replaces each affected SVG with a copy whose strokes are filled outlines and whose invisible shapes are removed, and writes `X Fixed.icon`. [Measured]
- Preview the OS 26 result with `vitro render X.icon --generation 26`.

### Invisible shapes

- Many exported SVG files contain an invisible bounding rectangle with `opacity="0"` or `fill="none"` that sets the artboard size; SVG files exported from the SF Symbols app have one. The OS 26 renderer draws it as a solid area, turning the layer into a square. [Measured]
- When a layer has a fill, its SVG serves only as a shape: any element opacity or fill opacity above 0 counts as 1, and only 0 is not drawn. A semitransparent shape inside such a layer becomes solid. Put it in its own layer and use layer opacity instead. [Measured]
- Remove these shapes before exporting, or run `vitro fix strokes`, which removes them as well.
- SF Symbols are fine in sketches, placeholders and test files; their license doesn't allow them in a delivered app icon, as described in `principles.md`. Test files made from a symbol also carry the invisible rectangle.

### Color

- Untagged SVG colors, written as hex, `rgb()` or color names, are read as **sRGB**. For more saturated Display P3 colors, set a P3 fill on the layer in Icon Composer, or turn on "Use Display P3 if untagged" for the document, which writes `"color-space-for-untagged-svg-colors": "display-p3"` at the root of icon.json; `ictool` accepts only this value. [Measured]
- SVG files saved by Icon Composer write colors as `color(display-p3 r g b)`. Values the system's SVG reader can't parse, such as `color(… / 0.5)` with alpha, `lab()` and `rec2020`, draw as **opaque black**, and `hsl()` draws with the wrong hue. [Measured]
- A layer fill, whether solid, gradient or system light, replaces all of the SVG's own colors and keeps only its shape. To keep several colors from the artwork, use the automatic fill or split the colors into separate layers (`vitro split X.icon --by colors`). [Measured]

### Other

- Convert text to outlines; fonts don't travel with the SVG. [WWDC25]
- Avoid masks, clipping paths, filters and linked images. Flatten or expand them before exporting. [Practice]
- Several paths in one SVG fuse into one piece of glass. When parts need their own edges or stacking order, export them as separate files, or split the SVG with `vitro split X.icon --layer NAME` (Split into Layers in Vitro); see `layers-and-groups.md`.

## PNG

- Use PNG for mesh gradients, textures, realistic details and drawn shadows, lossless with a transparent background. [HIG]
- **Export at the canvas size,** 1024 or larger, and keep the layer at scale 1. An image drawn larger than its pixels, through a scale above 1 or too few pixels, looks soft; `vitro check` reports it as an upscaled image. [Measured]
- Glass edges on a bitmap follow its alpha, so a feathered edge becomes a soft glass rim. Keep edges crisp. [HIG] [Practice]
- A fill can't recolor a PNG; it uses the image only as a shape. Export a separate image for dark. [WWDC25]
- Color spaces: sRGB, Display P3 or Gray Gamma 2.2, embedded in the file. [HIG]

## Right-to-left mirroring

- In right-to-left languages such as Arabic and Hebrew, the system can mirror marked layers horizontally, as in Calendar's dot grid and the tabs in Contacts. Use it only for elements with a direction, such as arrows or writing. Symmetric icons and icons without direction don't need it. [Measured]
- In icon.json: `"implicit-asset-mirroring": true` on the document and `"asset-mirroring": {"mirrorable": true}` or `false` on groups and layers. A layer's setting overrides its group's, and a group's overrides the document's. **Icon Composer's interface doesn't show these settings and Apple doesn't document them.** `actool` accepts them and the mirroring works in the iOS Simulator, but this may change. [Measured]
- Each marked artwork file flips as a whole page; layer positions and fills, including gradient direction, stay the same.
- Preview with `vitro render X.icon --rtl`.

## Checklist before Icon Composer

- [ ] Every file uses the full 1024 canvas, or 1088 for watchOS-only artwork.
- [ ] Text and strokes are outlines; no invisible shapes remain.
- [ ] No masks, clipping paths or filters; no baked shadows, highlights or blurs.
- [ ] File names are numbered in stacking order.
- [ ] PNG files are at least as large as they appear on the canvas, with crisp edges.
- [ ] `vitro check` reports no errors.
