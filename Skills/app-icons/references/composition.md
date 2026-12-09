# Composition

## Canvas and grid

- Export every layer at the full 1024 × 1024 canvas so each one sits at scale 1 with no translation. [WWDC25] [Practice]
- **Provide square, unmasked layers.** The system applies the rounded rectangle or circle for each platform. [HIG]
- **Keep primary content centered,** with room around it. Masks differ by platform, and off-center content gets clipped or feels crowded on some of them. The subject usually falls within the central 600 to 800 points; the background fills the canvas. [HIG] [Practice]
- **Optical and geometric centers differ.** Most subjects in Apple's icons are centered geometrically, but some solid shapes with lopsided mass, such as a house or a cloud, look balanced only after moving partway toward their centroid. Triangles and similar shapes need the same care. See `centering.md` for the methods, measurements of Apple's icons and optical size. [Measured] [Practice]
- Apple's design templates include the app icon grid. The blueprint grid drawn on several of Apple's developer tool icons, such as Xcode and Instruments, has a related structure: a center cross from edge to edge, lines at 256 and 768 points, and four closed corner cells whose rims follow the icon's edge. [WWDC25] [Measured]

### Vitro's blueprint grid

Vitro draws a grid with that structure from its own geometry, as a construction aid or as artwork. Insert ▸ Blueprint Grid adds it as a layer whose values can be edited in the inspector; `vitro export grid -o grid.svg` writes it as one filled SVG, and `--platform watchos` draws it for the 1088-point circle. [Measured]

| Value | Default | Meaning |
|---|---|---|
| `line-width` | 9.4 | Width of the lines at 256, 512 and 768 |
| `rim-inset` | 6 | Distance from the icon's edge to the middle of the corner cells' rim |
| `rim-inset-diagonal` | 1.6 | Extra inset where the rim crosses the diagonal |
| `rim-width` | 4.6 | Width of the rim |
| `rim-thinning` | 1 | How much thinner the rim is on the diagonal |
| `bend-start` | 43 | Where the 256 and 768 lines start to bend, measured back from the rim |
| `bend-reach` | 77 | Where the bend meets the rim, measured from the line |
| `line-handle`, `rim-handle` | 34, 45 | The bend's handles along the line and along the rim |

- The rim follows the icon's real outline: the continuous rounded rectangle on iOS and macOS, the circle on watchOS. The extra inset and thinning ease in toward the diagonal. Each line runs straight and then turns late and sharply into the rim, the way a lens bends a grid near its edge.
- With these defaults, the outer edge of the corner cells is within about 0.2 points of the grid on Xcode's icon on average. All shapes are generated; none are copied from Apple's artwork. [Measured]
- Every value can change. Thicker lines, a looser bend or a rim further in all give a different character, and a grid is a starting point, not a requirement.
- As artwork, a grid usually works as a flat layer without glass in the background group, at reduced opacity. Thin lines are the first detail to disappear at small sizes, so check 16 to 40 pixels, and lighten dark lines over a dark appearance. [Practice]

## Depth

- Express front-to-back order with layer order and groups: background, middle, foreground. Upper groups cast shadows onto and refract the groups below them. [WWDC25]
- Moderate overlap shows the thickness of the glass. Heavy overlap makes parts merge, because the glass layers in one group fuse into a single piece; see `layers-and-groups.md`. Photos reduced the overlap of its petals to leave room for the edges where they meet. [WWDC25]
- Don't create depth with perspective or oblique views; see `principles.md`.

## Platforms

- **macOS** uses the same rounded rectangle as iOS. Elements no longer extend outside the shape, and irregular outlines are gone. A former macOS-style object resting on a base should be redrawn as a flat, frontal shape that fills the new canvas. [HIG] [WWDC25]
- **watchOS**
  - The circular mask cuts off the corners of the square canvas. Enlarge elements that touch the rounded-rectangle edge so they reach the circle's edge again, or design them with bleed. Move corner elements inside the circle. [WWDC25]
  - Asymmetric compositions can look unbalanced in a circle. Recenter the subject for watchOS and remove detail for the smaller size, using a watchOS position specialization or separate layers. [WWDC26]
  - Avoid black backgrounds; the icon would merge with the black watch face and interface. [HIG]
- **iPadOS** uses the iOS icon. visionOS and tvOS icons use other formats and are not made in Icon Composer. [HIG]

## Small sizes

- Icons appear as small as 16 pixels on macOS and in Settings, Spotlight and folders on iOS. At small sizes, details disappear, thin lines break, nearby shapes merge, and edge highlights take up more of the shape. [HIG] [Measured]
- Check with `vitro export iconset X.icon --sizes all --overview` and inspect the smallest columns, or with `vitro render X.icon --size 32 --appearance all --overview`. Each size is rendered on its own rather than scaled down from 1024, as the system does. [Measured]
- When a small size fails, thicken lines, remove detail, enlarge the subject, and increase the value contrast between the subject and the background. An .icon file can't swap layers by size, so the same design must work at every size.
- The smallest common context is an app folder on the iPhone Home Screen. Check there; see `review-and-delivery.md`. [WWDC26]
