# Layers and groups

## What each one controls

- **A layer** is one artwork file, SVG or PNG. A layer has its own fill, opacity, blend mode, Liquid Glass switch and position. [WWDC25]
- **A group** is a stack of layers. Lighting, specular highlights, shadow, translucency, blur and refraction are group properties shared by its layers. A group also has its own opacity, blend mode and position. [WWDC25]
- **The glass layers in one group fuse into one piece of glass.** Layers in the same group don't cast shadows onto each other, and there is no edge where they meet. With individual lighting each layer gets its own edge highlight, but still no shadow. To show one piece resting on another with a shadow, put them in different groups. [Measured]
- Upper groups cast shadows onto the groups below and refract them. [WWDC25]

## How to split the artwork

1. **Split by depth.** Background, subject and foreground details each become a layer or a group.
2. **Split by color.** Parts at the same depth but in different colors become separate layers, so each can get its own color in the dark and mono appearances; fills are set per layer. Translate, for example, separates the characters from the speech bubbles. [WWDC25]
3. **Give parts that need their own shadow or material their own group.** Parts that share a material but differ in color stay in one group as separate layers.
4. **Rebuild cutouts as overlapping shapes.** A shape made by subtracting one path from another shows the background through the hole and draws a highlight around it. Rebuild it as two solid shapes, one on top of the other, so the system draws a real overlap with shadow and refraction. Podcasts and the eyes of a character are typical cases. [WWDC26] [WWDC25]
5. **Split artwork that arrived as one SVG.** `vitro split X.icon --layer NAME` (Arrange ▸ Split into Layers in Vitro) makes one image layer per top-level element, per separate shape (`--by shapes`) or per color (`--by colors`), each the same file with the other parts removed, so the parts overlay exactly. Each part gets its own glass edge, shadow and specular highlight, so compare renders before and after. A gradient fill on the layer spans each part separately. Splitting by color stacks each color as one layer; where colors interleave, the result notes it. In Vitro's inspector, an SVG image layer also lists its own colors (while its fill is Automatic or None in some appearance), to recolor one throughout the file, and its elements, to delete one or extract it to a layer. Arrange ▸ Merge Layers combines SVG layers of one group into one SVG image layer: splitting and merging back gives the original pixels. A solid fill is written into the merged artwork's colors; a gradient fill can't be kept. [Measured]
6. **Keep artwork drawn elsewhere in step.** `vitro link X.icon FILE --layer NAME` (Link to File… in Vitro's inspector, or Insert ▸ Linked Image…) makes an image layer follow an SVG or picture exported from Illustrator, Figma, Inkscape or Sketch. When the file changes, `vitro refresh X.icon` (or Vitro, while the icon is open) shows it again and keeps the layer's position, glass, fill and appearances. Split a linked layer and each part follows its element by name (its id or label): name the elements in the drawing app so they survive edits. A renamed or removed element leaves its part as it was and is reported, as are new elements no layer shows. Editing the artwork in Vitro (recolor, delete or extract an element, replace the image) ends the link. The link lives under the layer's `vitro` key; Icon Composer and Xcode see the artwork as it was when last saved. [Measured]
6. **Set simple backgrounds in Icon Composer.** A solid color or gradient background doesn't need an exported layer; use the document fill, such as system light, a gradient or an automatic gradient. [WWDC25]

## The four-group limit

- Icon Composer allows up to four groups, which Apple considers a reasonable limit for an icon's complexity. [WWDC25] Other tools, including Vitro, can create more groups and `ictool` renders them, but Xcode's asset compiler rejects an icon that shows more than **four groups** in any appearance on any platform and reports "Too many visible groups". [Measured]
- A group hidden in every appearance doesn't count. A group shown in only one appearance counts in that appearance.
- In 105 system icons, 8 show one group, 20 show two, 30 show three and 45 show four. Of their groups, 211 hold one layer, 64 hold two and 38 hold three; more is rare. Most system icons therefore have three or four groups of one or two layers each. [Measured]
- Common arrangements:
  - Two groups: background elements and the subject, or the subject in two parts.
  - Three groups: a base of background elements and shadows, the subject, and foreground details.
  - Four groups: add a group for patches, highlights or content shown in a single appearance.
- **Different appearances within four groups:** groups are shared by all appearances, but layers inside them can switch by appearance through opacity of 0 or 1 or `hidden-specializations`. Music Classical's dark appearance uses a second set of parts inside the same groups. [Measured]

## More than four groups: vitro fit-groups

- `vitro fit-groups` merges neighboring groups, keeping their stacking order, until four remain, or fewer with `--max N`. It merges groups with the same material first, then groups without glass layers, then glass groups. Each group's opacity, blend mode, visibility and position move onto its layers, and specializations are combined appearance by appearance. [Measured]
- It then renders all six appearances with `ictool`, reports the mean difference from the original in 8-bit levels, and compiles the result with `actool`. `--dry-run` prints only the plan.
- **What can be lost:**
  - When glass groups merge, the merged group keeps the material of the group with more glass layers; the other group's shadow, lighting and highlights are lost.
  - A group whose blend mode darkened or lightened the groups below needs an opaque base layer after merging. The command adds one when it measures closer to the original.
  - In the mono appearances each group is drawn separately, so a cross-group blend that was nearly invisible there can become a gray patch after merging. The command measures whether hiding those layers in mono is closer and applies it if so.
- **Typical results:** Vitro's own icon went from 9 to 4 groups with mean differences of 0.01 levels in the default appearance, 0.16 in dark and 0.23 to 0.59 in the mono appearances. Maps went from 4 to 3 groups, merging two glass groups with different materials, at 0.34 levels, and from 4 to 2 groups at 1.29. Differences under 1 level are hard to see; above 1 level, compare the renders visually. [Measured]
- Planning four groups from the start is better. Use fit-groups for icons that already have too many groups or that came from another tool, and always look at the result.

## Exporting from a design tool

- **Export each layer at the full canvas size,** 1024 × 1024 with transparency elsewhere, so it lands in place in Icon Composer. Apple provides an export script for Illustrator with its design templates. [WWDC25]
- **Number the files** in stacking order, such as `1-background.svg` and `2-body.svg`. Icon Composer creates layers from file names and keeps the order when files are dragged in together. [WWDC25]
- **Convert text and strokes to outlines.** Don't export masks or clipping paths, and don't export the rounded-rectangle or circle mask. Keep edges crisp. [HIG] [WWDC25]
- **Use SVG for vector shapes and PNG for complex gradients and textures.** [HIG]
- Run `vitro check` after each export; it reports strokes, invisible shapes and upscaled images. See `artwork.md`.

## How Apple builds its icons

Imported system icons show recurring patterns. Study them with `vitro import <App>`, `vitro info` and `vitro render --appearance all --overview`.

- **Google Drive: cut pieces in one group.** The three shapes are cut along their overlaps so they don't overlap at all, and sit in one group with individual lighting, so each piece has its own glass edge. The color of a shape passing under another is painted into the artwork as a gradient. Shadows are off and translucency is 0. This suits flat, interlocking shapes without cast shadows. Only color can be painted in; light and shadow painted onto a glass layer would be lit a second time.
- **Developer: pieces, duplicates across groups and drawn shadows.** The pencil is split into a part below the ruler and a part above it. Several parts appear in two groups at different opacities and blend modes, such as plus darker, screen and overlay, so they read as both above and below. Contact shadows are drawn PNG layers with glass off and multiply, each with fills and opacities per appearance: a light blue gradient at 0.76 in default, dark blue at 0.27 in dark and black at 0.45 in mono. A correction layer with glass off fixes the remaining spots.
- **Music Classical: a self-crossing line.** The clef is split into parts across two groups, which decides which part lies on top at each crossing. The bottom group holds a backing of the whole clef at 40 percent opacity so the parts read as one object. The top group, with specular highlights off, holds patches: a multiply shadow filled dark red at 0.52 where one part passes over another, and covers with glass off that hide unwanted seams, one set for light and one for dark, switched by opacity. The dark appearance uses another set of parts with different colors and glass settings, also switched by opacity. The groups are shared; the layers inside them change with the appearance.

All three stay within four groups. Crossing techniques are described further in `techniques.md`.
