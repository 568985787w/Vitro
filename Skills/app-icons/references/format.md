# Format: .icon, icon.json, platforms and sizes

## The .icon document

An Icon Composer document is a package folder containing `icon.json` and an `Assets` folder of SVG and PNG files. Icon Composer, Vitro, Xcode's asset compiler `actool` and Icon Composer's renderer `ictool` all read it. Editing icon.json directly is fine on a copy; `vitro fit-groups` and `vitro bake` work this way. [Measured]

## icon.json

The structure below was measured with Xcode 27.1's `ictool`. [Measured]

- The canvas is 1024 × 1024 points. `groups`, and the `layers` inside each group, are listed **top to bottom**: the first entry is frontmost.
- **Root keys:** `fill` or `fill-specializations` for the background; `groups`; `supported-platforms`, such as `{"circles": ["watchOS"], "squares": "shared"}`; and `features`, which Icon Composer writes when OS 27 properties are used: `specular-location` and `refractivity`.
- **Group keys:** `name`, `hidden`, `opacity`, `blend-mode`, `lighting` with the values `individual` or `combined`, `specular` with `true`, `false`, `"inside"` or `"outside"`, `shadow` such as `{"kind": "neutral", "opacity": 0.5}` where kind is `neutral`, `layer-color` or `none`, `translucency` such as `{"enabled": true, "value": 0.3}`, `blur-material` as a number, `refractivity` such as `{"enabled": true, "depth": 0.2, "strength": 0.5}` where strength may be negative, and `position`.
- **Layer keys:** `name`, `image-name` for the file in Assets, `hidden`, `opacity`, `blend-mode`, `glass`, `fill`, `position` and `asset-mirroring`. Without `image-name`, `image-name-specializations` gives the layer an image per appearance or platform; see below.
- **Position:** `{"scale": s, "translation-in-points": [x, y]}` with y pointing down. A layer is drawn at its artwork's own size, an SVG's width and height or viewBox or a bitmap's pixels, times scale, centered at the translation. A group's translation is not multiplied by the group's scale; its layers' translations are. A layer's center is therefore 512 + group translation + group scale × layer translation.
- **Defaults** when a key is missing: individual lighting, specular highlights on, translucency on at 30 percent, neutral shadow at 50 percent, no blur, no refraction, glass on for each layer, and each layer filled with its artwork's own colors. The root fill defaults to white; `automatic` and `none` at the root mean system light.
- **Objects must be complete.** A `translucency` object with only `enabled` makes the whole file unreadable.
- Unknown keys are ignored. Vitro stores its own settings under a `vitro` key, which Icon Composer may drop when it saves.

### Fill values

| Value | Meaning |
|---|---|
| `"automatic"` or missing | The artwork's own colors. In dark and mono, an `automatic` or missing fill draws the fill that default shows on the same platform; only default's own `automatic` is the artwork's colors. [Measured] |
| `"system-light"`, `"system-dark"` | The system light and dark colors, which adapt to the appearance. |
| `{"solid": "display-p3:r,g,b,a"}` | A solid color. Other color spaces: `srgb`, `extended-srgb`, `gray:v,a`. |
| `{"linear-gradient": [c1, c2], "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}` | A two-color linear gradient. |
| `{"automatic-gradient": "srgb:…"}` | A soft gradient generated from one color, typically for the background. |
| `"none"` | No fill: the artwork's colors for a layer, system light for the root. |

### Values per appearance and platform

- A value that differs by appearance or platform is written as `<key>-specializations`: a list of `{"value": …}` entries with optional `"appearance"`, `light`, `dark` or `tinted`, and optional `"idiom"`: `square` for iOS and macOS together, `iOS` or `macOS` where each has a design of its own, or `watchOS`. The entry with neither is the base value.
- **Precedence:** platform and appearance, then platform, then appearance, then the base value. iOS and macOS go on to the values they share (`square`) before the appearance's. Default uses the `light` entries. [Measured]
- **A plain key wins.** When a key is written both plain and as `-specializations`, Icon Composer and Xcode use only the plain one, even `null`. Write one or the other. [Measured]
- **An image per appearance:** `image-name-specializations` with no plain `image-name` shows another file in each appearance or platform. Icon Composer, `ictool` and Xcode all draw it, but Icon Composer's inspector can't set it, and beside a plain `image-name` it has no effect. Xcode refuses the icon when an appearance of a platform that shows the layer has no image. Vitro lists such a layer as one layer per image; `vitro check` reports missing images and `vitro fix files` adds them. [Measured]
- The `tinted` appearance key is the **mono** annotation in Icon Composer. It drives all four mono appearances: clear light, clear dark, tinted light and tinted dark. icon.json therefore holds three sets of values, default, dark and mono, and the system derives six appearances from them. [WWDC25] [Measured]
- **To hide a layer in only some appearances,** use `hidden-specializations`, with `true` as the base value and `false` for the appearance where it shows. Don't also write a plain `"hidden": true`; that hides it everywhere. [Measured]
- The most common specializations in 105 system icons are layer fill (316 mono, 251 dark), layer opacity (156 mono, 144 dark), group shadow (83 mono, 73 dark), group specular (51 mono), group translucency (46 mono), layer glass (42 dark) and group blend mode (35 dark). [Measured]

## Platforms

- Icon Composer offers two shapes: **iOS and macOS**, which share one rounded-rectangle design by default, and **watchOS**, which is circular. [WWDC25]
- **Unique** (`"squares": ["iOS", "macOS"]`) gives iOS and macOS designs of their own, values with `"idiom": "iOS"` or `"macOS"`. In a shared icon Icon Composer and `ictool` ignore such values, but Xcode still builds them in, so the app's icon can differ from what Icon Composer shows. Icon Composer can't remove them while shared and shows only a leftover position, dimmed. `vitro check` warns of them (`platform-leftovers`): remove them with `vitro set --platform ios --unset KEY`, or with Remove Variation on their rows in Vitro's inspector, or keep the icon Unique. [Measured]
- **iOS, iPadOS and macOS** use a 1024 × 1024 canvas. The system applies the mask; don't draw rounded corners or a frame. Since macOS 26, macOS icons use the same rounded rectangle and no longer have irregular outlines. [HIG] [WWDC25]
- **watchOS** uses a 1088 × 1088 canvas with the 1024 artwork centered, leaving 32 points on every side. The circle cuts off the corners of the square, so elements near the edges need adjustment; see `composition.md`. [Measured] [HIG]
- Icon Composer's watchOS icon has no appearances: `ictool` draws all six appearances as the default on watchOS. [Measured]

## OS 26 and OS 27

- OS 27 adds specular highlight placement with automatic, inside and outside options, refraction including inverse refraction, and ring shadows. Apple also lowered translucency on most of its own icons. Files that use these properties list `specular-location` or `refractivity` under `features`. [WWDC26] [Measured]
- The same .icon file draws with the OS 26 renderer on OS 26, where the OS 27 properties have no effect. The upgrade checklist is in `materials.md`.
- `vitro render --generation 26`, `27` or `off` shows each renderer; `off` draws the flat artwork without effects.
- Files saved before Icon Composer 27 may write refraction as `"refractivity": true` with `refractivity-strength` and `refractivity-depth`, and the highlight placement as `specular-highlight-placement`. Icon Composer, `ictool` and Vitro read them; a change to the value writes today's form. [Measured]

## Artwork formats and color

- **Prefer vector artwork,** SVG or PDF. Convert text to outlines and strokes to filled shapes; see `artwork.md`. [HIG] [WWDC25]
- **Use PNG** for mesh gradients, textures and raster illustration, exported at the full canvas size or larger and never upscaled. [HIG]
- **Color spaces:** sRGB, Gray Gamma 2.2 and Display P3. Untagged SVG colors are read as sRGB; see `artwork.md`. [HIG] [Measured]
- **Files Xcode takes:** SVG, PNG, JPEG and HEIC, told by the extension. It ignores a photo's EXIF orientation, and fails on file names that start with a period or run over 250 characters and on layer or group names over 240. Saving in Vitro, or `vitro fix files`, writes other pictures and turned photos as upright PNGs and shortens such names. [Measured]
- **A single flat image** is split by the system into two layers, foreground and background, and thin lines and text get no glass. Layered artwork gives much better results. [HIG] A highly illustrative icon that can't be split into layers may still be supplied as one image; the system adds a specular edge highlight. [WWDC25]

## Icon Composer and Vitro

- Vitro reads and writes the same .icon documents and keeps Icon Composer's values as they are. Settings that only Vitro draws are stored under the `vitro` key and ignored elsewhere; `vitro bake` makes them visible to the system. See `vitro-features.md`.
- Vitro also edits right-to-left mirroring, `implicit-asset-mirroring` and `asset-mirroring`, which `actool` accepts but Icon Composer's interface does not show and Apple does not document.
