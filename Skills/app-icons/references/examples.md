# Worked examples

## Vitro's app icon

The icon shows three glass faces over a blueprint grid. It has four groups and 17 layers.

| Group, top to bottom | Material | Layers |
|---|---|---|
| Top | Glass, automatic highlights, neutral shadow at 50 percent | The top face as SVG; a PNG for dark; a lift layer without glass |
| Left | Glass, blur 15 percent, refraction 7 percent depth and 10 percent strength | The left face as SVG; a PNG for dark; a shade without glass for dark |
| Right | Glass, translucency 80 percent, the same refraction | The right face as SVG; a PNG for dark; a shade without glass for dark |
| Backdrop | No highlights, no shadow, all layers without glass | Multiply shades, a glow, the grid, the background image and a fill |

**What it taught:**

- The first version, built in Vitro, had nine groups: one for each shade, the grid and the background. Xcode reported "Too many visible groups". The fix kept one group for each glass face and merged every group without glass into Backdrop. `vitro fit-groups` now does this automatically; on the nine-group original it differs from the source by 0.01 levels in default, 0.16 in dark and 0.23 to 0.59 in mono, closer than the hand-merged version. [Measured]
- **The shade problem:** the shade was a separate group whose multiply blend mode darkened the background below. In mono each group is drawn separately, so the shade was nearly invisible there. Once merged into Backdrop, it blended and became a gray patch in mono. Hiding the shade layers in mono reduced the mean difference in the four mono appearances from 1.83 to 0.39 levels. The grid, which also blended across groups, measured closer when kept, so this has to be measured case by case. [Measured]
- **The gradient background is hidden in mono.** With it shown, the clear appearance turned milky: mean brightness rose from 159 to 186 levels in clear light and from 128 to 175 in clear dark, the faces merged with the background and the grid nearly disappeared. Hidden, the clear glass stays transparent, and the grid remains visible at 0.25 opacity. [Practice] [Measured]
- The three faces use separate PNG images in dark, switched by appearance; the groups are shared and the layers change.
- Thinner grid lines needed higher opacity, and a dark blue line on the black dark background had to be lightened. Thin lines are the first thing to disappear at small sizes. [Practice]

## A knot with crossing strokes

**Problem:** a line that crosses itself, such as a knot or handwriting, must pass under itself at each crossing. Glass in one group fuses, so the crossings show no shadow or edge and look flat. [Measured]

**Files** in `examples/knot/`, all drawn for this example (see `NOTICE.md`):

- `Knot Original.icon`: a trefoil knot as one closed stroke, with its three crossings flat for the system. The knot layers are scaled 1.24 times and moved 27 points down, halfway from the outline's centre to the knot's centre of symmetry, which looked centred where either alone looked high or low. Its Vitro crossings are Overlap, with one crossing flipped so the strand goes over and under in turn.
- `Knot Reference.icon`: the reference `vitro patch` made from the original's Vitro crossings (kept with `--keep-reference`): at each crossing the upper stroke's part, to halfway to the next crossings, in a group of its own above (Crossings Over), the rest in Knot, and the dark gradient image cut along the same parts, so the system draws a real shadow at each crossing. The cut ends show as seams and bumps; they lie away from the crossings, which is all the reference is for, and the fit leaves them out.
- `Knot Patched.icon`: the original with the twelve patch layers `vitro patch` fitted from that reference: a shadow, a dark edge, a highlight and a bright rim for each class of appearance. Its Vitro crossings are off, so Vitro shows what the system draws.
- `Crossings Before and After.png`: the top crossing in default, dark, clear light and tinted dark, original above, patched below, as ictool renders them.

| Group, top to bottom | Contents |
|---|---|
| Knot | `knot.svg` with a system light fill, hidden in dark; `knot.gradient.png`, the same knot filled with a gradient, shown only in dark (2048 pixels at half the scale, so it stays sharp when enlarged). Translucency 60 percent (40 in dark), neutral shadow (layer color in dark). In the patched file this group also holds the twelve patch layers. |
| Background | A gradient image without glass, hidden in dark and in tinted (so clear stays transparent). |

- **The patch** is one command, from the original's Vitro crossings (Overlap, woven):
  ```sh
  vitro patch "Knot Original.icon" --keep-reference
  ```
  It printed what it chose, which can be given back with `--ref` to adjust by hand:
  ```sh
  --spot 467,351 --spot 557,281 --spot 418,591 --spot 313,547 --spot 651,512 --spot 666,626
  --exclude 611,438,60 --exclude 413,438,60 --exclude 512,609,60 --exclude 216,324,60 --exclude 808,324,60 --exclude 512,837,60
  --lift 512,316 --lift 365,569 --lift 659,569 --radius 36 --feather 16 --lift-radius 80
  ```
- **The same as by hand, in one run.** The knot was first patched with a reference cut by a separate script and spots read off renders, over several rounds: the reference went over and under the other way round from the woven knot, a spot picked up the shadow of a piece end as a dark blot, and a missing spot above the band at the right crossing left its upper edge without a dark edge, so in clear the band read as passing under. From the crossings, the spots came out within 3 points of the hand-placed ones and the radius, feather and lift radius the same; against the hand-made reference, the result is as close as the hand-tuned patch in default, clear and tinted and closer in dark (2.18 to 1.83 levels within 100 points of the crossings, ictool). [Measured]
- **Spots** go on the lower strand on both sides of the upper strand, a quarter of a stroke past its edge. **Exclusions** go where a piece in the upper group meets one below (the reference's piece ends cast a rim and a shadow, so each circle has a radius of 0.8 strokes and is centred 0.13 strokes below the end). **Radius, feather and lift radius** are 0.48, 0.21 and 1.07 strokes: the hand-fitted 36, 16 and 80 for this 74.5-point stroke. [Measured]
- **Shadows and dark edges** are separate layers: the edge is the band within 4 pixels of the upper strand's outline, where its dark rim should run on over the lower strand, and the shadow is the rest. With one layer for both, the fit settled on the broad shadow's opacity and the edge stayed faint in clear. Apart, they fitted 0.075 and 0.275 in default, 0.075 and 0.3 in dark, and 0.1 and 0.55 in clear and tinted. Inside the spots, the black layers alone took the difference from the reference in ictool's renders from 2.72 to 1.56 levels in default, 3.27 to 2.72 in dark, 3.68 to 1.67 in clear light, 4.75 to 1.92 in clear dark, 4.21 to 2.48 in tinted light and 3.09 to 2.31 in tinted dark. [Measured]
- **No shape covers the upper strand's middle or the outermost 2 pixels of the knot.** In an earlier run the dark edge reached both and, fitted near full opacity in dark, showed as black slivers on the upper strand and in the notch beside the top crossing. [Measured]
- **Shadows were not enough.** What shows which strand is over is mostly lighter: in the reference the upper strand is its own piece of glass across the crossing, lighter there, its rim running on over the lower strand. Black can only darken. `--lift` at each crossing's centre adds white, Plus Lighter, glass-off layers per class from what the reference has lighter within 80 points, the rim along the upper strand's outline apart from the rest, fitted with ictool: highlights 0.125 in default and dark and 0.25 in clear and tinted, rims 0.275, 0.3 and 0.225. Within 80 points of the crossings, the difference from the reference in ictool went from 6.27 to 3.46 levels in default, 7.37 to 4.30 in dark, 5.48 to 3.99 in clear light, 7.92 to 5.69 in clear dark, 6.65 to 5.21 in tinted light and 5.45 to 4.51 in tinted dark, and the strands read as over and under. [Measured]
- **In clear and tinted the white layers add little.** In ictool's renders they take the difference around the crossings in clear light only from 4.07 to 3.78 levels, and nothing more above about 0.1 opacity: at 1 the render differs from 0.25 by 0.01 levels. The dark edges are what show which strand is over there. Vitro draws them the same since December 2026 (earlier versions drew them much brighter in clear and tinted); the command fits them with ictool when Xcode is installed all the same. [Measured]
- `vitro verify` on the patched file: actool compiles it, and Vitro and ictool differ by 0.13 to 0.40 levels on average in the six appearances, with 1.0 to 1.2 percent of pixels over 8 levels in clear and tinted, at the highlights. [Measured]
- **`vitro check` warns about `knot.svg`:** it is an unfilled stroke, which iOS 26 draws filled. It is left as a stroke so the check and `vitro fix strokes` can be tried on it; run `vitro fix strokes` on a copy before adding the icon to Xcode. An earlier version of this example, handwritten lettering as stroked paths, showed the OS 26 renderer filling the areas the strokes enclosed, and converting the strokes to outlines fixed it. [Measured]
- Crossings in Vitro: the knot works as it is, one closed stroke in one SVG. Vitro cuts it where it crosses itself, puts the later pass over at each crossing, and Weave makes it go over and under in turn, the second click the other way round; each crossing can also be flipped by itself. Overlap gives the best result, with the upper strand as its own piece of glass casting a shadow on the lower one, but only Vitro draws it. For the system, either bake it, which covers one appearance at a time and leaves faint changes all along the knot's outline (up to 47 levels at the edge, 0.6 percent of pixels away from the crossings, where the patch changes none by more than 2), or run `vitro patch` on it; see `techniques.md`. Baked, the crossings themselves come closest to Vitro's Overlap. [Measured]
- In dark, the knot uses a gradient PNG switched in by appearance. A Vitro image fill can replace that PNG; Vitro saves it the same way, as a copy of the layer shown only in dark.
- A layer or group shown only in one appearance must use `hidden-specializations` without a plain `"hidden": true`.
- **Lesson:** knots, handwriting and other self-crossing lines take considerable work with Liquid Glass. Decide during design whether to split strokes across groups, as Music Classical does, to patch the crossings, or to avoid them.

## A background and one subject

- The simplest structure: one group with one layer. The document fill is an automatic gradient generated from one blue, the subject has a system light fill, translucency is 30 percent and the shadow is neutral.
- In dark, the background becomes system dark automatically, because Icon Composer draws its own dark base.
- Even a single-layer icon needs all six appearances checked: a light subject on an automatic gradient can lose contrast in clear, where a system light mono fill helps; see `appearances.md`.
- A test version of this icon used an SF Symbol as its subject. That is fine for testing; the SF Symbols license doesn't allow it in a delivered icon. `vitro check` flagged the symbol's invisible bounding rectangle, which the OS 26 renderer fills.

## Rules drawn from these examples

- Plan four groups during design; put shadows, grids and backgrounds without glass in one group.
- Effects that rely on a group's blend mode over lower groups fail in mono; check clear and tinted separately.
- PNG layers need a separate image for dark; share the groups and switch the layers by appearance.
- Convert all strokes to outlines; keep SF Symbols to tests and sketches.
- Plan crossings in handwriting and self-crossing lines before building the icon.
