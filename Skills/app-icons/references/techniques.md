# Techniques

These patterns come from system icons and from icons built with this workflow. Decide what problem a technique solves before using it, and render all six appearances afterward.

## Hidden glass layers for edge highlights

- **How:** place a glass layer with the same shape as the subject in a top group and make it invisible. The renderer still draws its edge highlight and dark rim. Three ways to hide it: a fill with alpha 0, layer opacity 0, or a white layer in a multiply group. The group typically uses inside highlights, no shadow and no translucency. About 15 of 1,264 icons on a Mac use this. [Measured]
- **Uses:**
  - One continuous highlight around pieces that are assembled, without seams between them: a merged outline on top, as in Step-by-Step Help's sheets of paper, Xcode's hammer and the Tips light bulb. Turn highlights off in the groups below so the edge is drawn once.
  - Each shape keeping its own highlight above the overlaps: a copy of each shape on top, as in Passwords, Contacts, Music and iCloud.
  - Vector highlights over a PNG: Fitness draws its rings as a PNG with glass off and adds a vector highlight layer above.
- In Vitro, Insert ▸ Edge Highlight ▸ Outline or Each Layer creates these layers, keeps them aligned with their sources, and saves them as ordinary SVG files that Icon Composer reads.

## Intersection layers

- A layer shaped like the overlap of two layers, placed just above the lower one, brightens or darkens the overlap. [Measured]
  - System Settings: spokes ∩ gear, white, glass off, opacity 1 in default, 0.4 in dark and 0.5 in mono.
  - App Store: slash ∩ crossbar, plus lighter, shown only in dark.
  - iCloud+: the overlap of each pair of neighboring bubbles in its own group between the two, using plus lighter to brighten or plus darker to darken.
- In Vitro, the layer's shortcut menu offers New Layer from Intersection, which follows both source layers.

## Widened artwork under refracting glass

- **Problem:** refraction bends what is behind the glass mostly near its edge and hardly at all across its middle. In Stocks, the dot (refraction depth 0.28, strength 0.12) moves what is behind it by up to about 38 points within 60 points of its edge, and by less than 1 point across its middle 100 points. A line passing under the middle looks the same inside the glass as outside, so the glass doesn't read as a lens. [Measured]
- **How:** make the artwork wider under the glass than outside it: a wider copy of the stroke, clipped to the glass's outline, with the same fill and in the same layer or group as the stroke so the two fuse. Stocks widens its blue line from 36 to 48 points and its graph line from about 30 to 42 points (1.3 to 1.4 times), each clipped to the circle of the dot above. The width changes exactly at the glass's edge, where the bend and the edge highlight hide the step, so the line reads as magnified by the glass. [Measured]
- **Steps:**
  1. Find the refracting group's outline and the artwork below that crosses it.
  2. Draw a copy of that artwork 1.3 to 1.4 times as wide (a wider stroke, or the outline offset by about 15 percent of the width on each side).
  3. Intersect the copy with the glass's outline: Intersect in a vector editor, or New Layer from Intersection in Vitro.
  4. Put it in the stroke's own SVG, or in a layer of the same group with the same fill, so it fuses with the stroke without a seam.
  5. Check with `vitro refraction` or View ▸ Glass Maps ▸ Refraction: if the grid stays straight across the glass's middle, the widening is what shows the lens there. Render small sizes as well.
- Raising the strength instead also moves the edge further, and small changes there are magnified at small sizes (see Refraction in `materials.md`). Widening lets the glass keep moderate values.
- With inverse refraction (negative strength), narrowing the artwork would be the matching change. No system icon does this. [Untested]

## Concentric rings

- A ring inset from the icon's outline reads as a frame and stays concentric with the system shape. The iOS and macOS outline is a continuous rounded rectangle with a corner radius of 266.24 on the 1024 canvas; the watchOS outline is the 1088 circle. An inner ring uses the same continuous corner with the radius reduced by the inset. [Measured]
- In Vitro, Insert ▸ Concentric Ring draws one with adjustable inset and width and saves it as SVG.

## Crossing strokes

- Glass layers in one group fuse, without shadows or edges where they meet, so one stroke can't pass under another stroke in the same group. [Measured]
- Approaches, from simplest:
  1. **Groups.** Put the upper segment in a higher group. Music Classical splits its clef into parts across two groups. This uses up the four-group budget quickly.
  2. **Cut pieces.** Cut the lower stroke where the upper one crosses, as in Google Drive and Developer.
  3. **Patch layers,** Apple's way: shape layers with a black fill, multiply blend mode and glass off on top of the group (and white, plus lighter ones for the highlights), with opacity above 0 only in their own appearance. `vitro patch` builds and fits them:
     1. **Set the crossings in Vitro.** Crossings Overlap on the group, then Weave or flip each crossing until the right stroke is over everywhere. One SVG may hold all the strokes, or one stroke that crosses itself.
     2. **Run** `vitro patch X.icon [--keep-reference]`. From the crossings it makes a reference version: at each crossing, the upper stroke's part near it (to halfway to its next crossings) goes into a group of its own above, so the system draws a real shadow there; parts of crossings a stroke is over at in a row join up. Because it cuts by crossing, a cyclic weave works too (three bars, each over one and under another). Bitmaps of the group, such as a dark-only gradient image, are cut along the same parts. It then places spots on the lower stroke on both sides of each crossing, leaves out the reference's cut ends, and fits the layers by rendering. It takes about 100 seconds, prints the spots, exclusions and lift points it used, and turns Vitro's Crossings off in the result (Vitro would otherwise draw each crossing twice). `--keep-reference` keeps the reference next to the result as `X Crossings Reference.icon`.
     3. **What it writes:** `X Patched.icon` with, per appearance class (light, dark, and clear and tinted, which share one setting in icon.json), `junction-shadow-*` and `junction-edge-*` (black; the edge is the band within 4 pixels of the upper stroke's outline, fitted apart so it keeps its strength in clear) and `junction-highlight-*` and `junction-rim-*` (white, plus lighter: what shows which stroke is over is mostly lighter, the upper stroke's own glass and its rim running on across the lower one). One shape per class, because each appearance's line lies a pixel or two apart. No shape covers the upper stroke's middle or the icon's outermost 2 pixels. The highlights are fitted with ictool when Xcode is installed. The person can adjust every opacity in Icon Composer.
        - **`--bake`** goes further in Default, and in Dark when Vitro draws the crossings there (not over a bitmap, such as the knot's dark gradient): a Hard Light picture of Vitro's crossings, kept to about a stroke around them, takes the place of that appearance's patch layers in a group of its own, `Crossings Baked`. It needs room for one more group. On the knot it halves Default's difference from the reference (1.85 → 0.91 levels within 100 points of the crossings); the whole bake gets 0.89 but changes 0.62 % of the pixels elsewhere, by up to 47 levels, against 0.05 % here. Clear and tinted always keep the patch layers: a picture can't follow their recolouring.
     4. **Check** each crossing in all six appearances in ictool's renders, cropped and enlarged, before and after:
        - Does the right stroke read as over in clear? There the white layers add little (nothing above about 0.1 opacity) and the dark edges carry the crossing; they need spots on both sides of the upper stroke.
        - A dark blot or sliver near a crossing: a spot picking up a piece end's shadow (add `--exclude x,y,r`), or a shape reaching an outline.
        - Dark spots in tinted dark; the notch where two strokes meet the background in dark.
     5. **Adjust:** run again with `--spot`, `--exclude` or `--lift` added (they add to the ones it places), `--radius`, `--feather` or `--lift-radius` to replace its own (0.48, 0.21 and 1.07 strokes), or `--ref "X Crossings Reference.icon" --upper GROUP --ref-upper "Crossings Over"` with the printed values edited.
     6. **A reference by hand,** when Vitro's Crossings can't cut the artwork (strokes drawn as bitmaps, a reference with its own glass settings): copy the icon and move the upper stroke into a group of its own; a group meant for one appearance only must be hidden in the others with `hidden-specializations`. Then `vitro patch X.icon --ref R.icon --upper NAME [--upper dark:NAME] [--ref-upper NAME] --spot x,y … [--exclude x,y,r] [--radius 28 --feather 12] [--lift x,y …]`. Spots are in canvas points from the top left: from an SVG layer with viewBox size w × h, scale s and offset (tx, ty), (512 + tx − w·s/2 + x·s, 512 + ty − h·s/2 + y·s). A wrong name makes the command list the layers shown.
     7. **A worked example:** `examples/knot` holds a trefoil knot before patching, the reference the command made and the patched result; `examples.md` has the command, what it chose and how it compares with patching by hand.
  4. **Crossings in Vitro, baked.** Vitro's Overlap and Weave draw crossings directly but only in Vitro; baking carries them to the system one appearance at a time, closest to Overlap at the crossings, but as a picture of the whole difference, with faint changes along every outline. `vitro patch --bake` keeps the picture to the crossings and uses patch layers for the rest. See `vitro-features.md`.
- Strokes that loop over one another, where each passes over the next, need pieces, groups and drawn shadows together, as in App Store and Developer. [WWDC26]

## Automatic gradient backgrounds

- Set the document fill to an automatic gradient generated from one brand color. In dark the system uses its own dark base, so no dark value is needed. [WWDC26] [Measured]

## Highlights and sparkles with plus lighter

- Small highlights, glints and sparkles in white or a light color with plus lighter stay saturated instead of turning gray. Podcasts uses plus lighter. [WWDC26]
- System icons use plus lighter on 15 layers and 19 groups.

## Duplicated parts for thickness and for being above and below

- The same part placed in two groups with different opacities and blend modes, such as plus darker, screen and overlay, reads as both above and below another part, or as thicker. Developer does this with its brush and pencil. [Measured]
- A backing of the whole shape at 40 percent opacity in the bottom group makes a shape split into pieces read as one object, as in Music Classical. [Measured]

## Drawn contact shadows

- Small shadows between parts are drawn as PNG layers with **glass off and multiply**, with fill and opacity set per appearance. Developer uses a light blue gradient at 0.76 in default, dark blue at 0.27 in dark and black at 0.45 in mono. Place each above the part it falls on. [Measured]
- To hide unwanted seams, add covers above with glass off and normal blending, switched by appearance, as in Music Classical.
- This doesn't contradict the rule against baked-in effects: the shadow is a separate layer adjusted per appearance, not painted into the subject's artwork.

## Opacity for depth

- Several layers of one color at different opacities, such as 0.4, 0.7 and 1, show depth and hold up better in mono than different hues. Photos also reduced the overlap of its petals to leave room for the edges where they meet. [HIG] [WWDC25]

## Realistic details

- Elements that need realism, such as a camera lens or a magnifying glass, can be pre-rendered images with the **layer's glass turned off**; the rest of the icon keeps vector artwork and system glass. [WWDC26]

## Narrow elements that look pillowy

- Turn off the group's specular highlights, or turn off the layer's glass, for narrow elements such as a calendar's date. [WWDC25]
