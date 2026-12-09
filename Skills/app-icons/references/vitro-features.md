# Effects only Vitro draws, and baking

Vitro draws some things that Icon Composer, `ictool`, `actool` and the system don't. They are stored under the `vitro` key in icon.json, which other tools ignore. `vitro info X.icon` lists them after each group and layer as "Vitro only".

## What only Vitro draws

| Feature | Stored as | On the system |
|---|---|---|
| Shape, text and vector layers (shapes: rectangles with circular or continuous corners, ellipses, polygons, stars, superellipses); concentric rings; blueprint grids; edge highlights; intersection layers; the results of Arrange ▸ Combine Shapes (Union, Subtract, Intersect, Exclude, Divide) | Ordinary SVG files in Assets; a shape's kind and values under the layer's `vitro` key | **Works.** Icon Composer treats them as SVG layers, without Vitro's parametric editing. |
| Image fills (a layer's shape filled with another layer or an image) and gradients of more than two colors, or of two not at the ends (icon.json's `linear-gradient` takes exactly two) | The asset is the filled artwork, a PNG cropped to what it draws, with a fill of None; where appearances differ, a copy of the layer per artwork, each shown only in its appearances through `hidden-specializations`. The original layer is stored under its `vitro` key (`written`), so Vitro reads it back as it was | **Works**, in every appearance. The filled artwork keeps its colors in dark (the system's dark recoloring doesn't apply to it). The rim of a bitmap is drawn a little unlike its vector's: edges differ slightly, insides match. The icon background takes two colors only. |
| Crossings: Merge, Overlap and Weave decide which stroke lies on top, also within one SVG and where one stroke crosses itself | The group's `vitro` key | Not drawn; `vitro patch X.icon` builds native patch layers from them (`techniques.md`), or bake it. |
| Chromatic dispersion | The group's `vitro` key | Not drawn; bake it. |
| Translucency fades in other directions | The group's `vitro` key | Not drawn; bake it. |
| A group drawn with the OS 26 design | The group's `vitro` key | Not drawn; bake it. |
| Layer rotation and flips (Rotation in the layer's Layout; Arrange ▸ Rotate Left / Right, Flip Horizontal / Vertical) | The asset is the artwork rotated or mirrored (an SVG wrapped in `rotate()` and a mirroring matrix, a bitmap redrawn); the angle, `flipped` and the unrotated source under the layer's `vitro` key. Flip Vertical is stored as a horizontal flip and a half turn | **Works**, in every appearance: Icon Composer and the system show the rotated or flipped asset. The fill keeps its top-to-bottom direction and the light stays where it is. Rings, grids, edge highlights and intersections don't rotate. Bitmaps at angles other than quarter turns are resampled once. |
| Linked files: an image layer following a file drawn elsewhere, and the parts of a split linked SVG following their elements by name | The layer's `vitro` key (`link`: the file's path, the part's name, a hash of the file) | **Works** as the artwork last saved: the asset is a copy of the file. Refreshing (`vitro refresh`, or Vitro while the icon is open) needs the file on this Mac. |
| Lighting angle | The `vitro` key | The system's light follows device motion and can't be fixed; baking approximates it. |
| Right-to-left preview | A view setting | Mirroring itself is stored in icon.json and works on the system; see `artwork.md`. |

`vitro render --plain` draws what Icon Composer and the system draw, without these features.

## Baking: vitro bake

- `vitro bake` takes the difference between Vitro's render and the render Icon Composer sees, and writes it as a top group named **Vitro Effects**: hard light blending, no glass or effects, and one 16-bit PNG each for default and dark, each shown only in its appearance through `hidden-specializations`, so they share one group. [Measured]
- In the app, File ▸ Save Vitro Effects into Icon bakes on every save.
- **Limits:**
  - It needs room for one more group. An icon that already shows four groups can't take it; reduce to three first with `vitro fit-groups --max 3` or simplify.
  - **It affects only default and dark.** The group is hidden in clear, tinted and on watchOS, which show the native result. Mono needs native techniques; see `appearances.md`.
  - It is a snapshot. After the icon is edited in Icon Composer, the baked images are stale; save again in Vitro or rerun `vitro bake`. `vitro check` reports a stale bake.
  - Lighting angle differences can only be approximated: the outline highlight turns with the light, and lower groups can't fully compensate.
- **Results,** measured as the difference between `ictool` and Vitro in default: inside-to-outside translucency 9.30 to 0.25 levels; dispersion 0.19 to 0.02; Finder drawn with the OS 26 design 4.09 to 1.00; an image fill in dark 18 to 0.95 (image fills are now saved into the artwork and need no baking). [Measured]
- Run `vitro verify` after baking; it compares the baked icon with Vitro's render.

## When to use Vitro-only features

- **For icons delivered to Xcode,** prefer what Icon Composer can express natively. Vitro-only effects reach only default and dark and must be rebaked after every edit.
- **Use them** when Icon Composer can't express something central to the design, such as handwritten crossings or dispersion, and the missing effect in mono is acceptable.
- **Alternatives:** native patch layers for crossings. The OS 26 design needs no baking, because the system already draws each OS with its own renderer.
- Concentric rings, blueprint grids, edge highlights, intersection layers, and shape and text layers are saved as SVG and are safe to use anywhere.
- Image fills and gradients of more than two colors are saved as the layer's artwork and are safe to use anywhere; to change them later, edit in Vitro (Icon Composer sees a bitmap).

## Exporting for Icon Composer

- `vitro export svg-layers X.icon` exports Vitro's shape, text and vector layers as SVG files with a Notes.txt describing anything Icon Composer can't express, such as placing the upper stroke of an Overlap crossing in a higher group by hand. Use it when the icon will continue in Icon Composer.
