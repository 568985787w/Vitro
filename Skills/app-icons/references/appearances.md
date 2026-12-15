# Appearances: default, dark, clear and tinted

## Three annotations, six appearances

- icon.json holds three sets of values: **default**, the base values; **dark**, with `appearance: dark`; and **mono**, with `appearance: tinted`. The system derives six appearances from them: default, dark, clear light, clear dark, tinted light and tinted dark. All four clear and tinted appearances use the mono values. [WWDC25] [Measured]
- Work in order: finish and approve the default appearance, derive dark from it rather than drawing a new icon, then annotate mono. [HIG]
- **Keep the same features in every appearance.** Change colors, opacity and materials, not shapes or composition. [HIG]
- Alternate app icons need their own dark, clear and tinted variants. [HIG]
- Render all six with `vitro render X.icon --appearance all --overview`.

## Dark

- **Don't reuse the light colors unchanged.** On a dark background, Dictionary's dark red bookmark lost its contrast and its brand color, so it was adjusted for dark. [WWDC25]
- Dark icons should feel subdued: slightly lower brightness and saturation. [HIG]
- Use the system dark background. Every specialized background in the dark appearance of the system icons is system dark, and Icon Composer draws its own dark base in that appearance. [Measured]
- Adjust vector layers with dark specializations of fill, opacity and blend mode. **A PNG layer's colors can't be changed by a fill;** export a separate PNG for dark and switch the two by appearance. [WWDC25]
- In system icons, dark layer fills are often gradients and colors, white, 0.8 gray, and in 10 cases system light. Shadows in dark often switch to chromatic or a higher opacity.
- Turning a layer's glass off in dark, used 42 times in system icons, can make an element clearer.

## Mono: clear and tinted

### How the system renders mono

- The system recolors each group by luminance. Clear renders transparent glass, brighter where the icon is lighter; tinted uses the color the person chose. **Only the values of the original colors remain.** [WWDC25]
- **Each group is drawn separately.** Blend modes between groups have almost no effect. [Measured]
- **Layers without glass are weakened.** Black can darken strokes but not the background; white can lighten the background. The four mono appearances respond to the same non-glass layer by a common factor, so one patch layer has to compromise between them. [Measured]
- **A flattened PNG of the whole icon fails in mono.** The mono appearances treat it as content and brighten it, a difference of 30 to 55 levels. Use layered artwork. [Measured]
- On iOS 27, the systemwide Liquid Glass transparency setting **does not affect app icons in the clear appearance**; Apple locked them for legibility. Getting the mono annotation right is therefore sufficient. [WWDC26]

### Annotating mono

- **Use the full range of values.** Make the most recognizable element pure white or near white, map the other elements to distinct grays, and keep dark areas truly dark. Automatic conversion is not enough on its own. [WWDC25] [WWDC26]
- Mono fills in system icons are mostly grays: white is most common, then 0, 0.5, 0.8, 0.6, 0.9 and 0.7, plus 59 linear gradients. Mono highlights are often set to outside, 36 times, or inside, 11 times; translucency varies. [Measured]
- **When tinted looks gray or text is hard to read,** especially with bright or desaturated tints such as yellow, widen the mono value range further: very dark shadows and a white or near-white subject. Prefer the system background presets over a custom background, and avoid thin lines. [WWDC26]
- **When the subject is too light to stand out in clear,** set the subject layer's mono fill to **system light**. [Practice]
- **When a gradient background makes clear look cloudy,** hide the background layer in the mono annotation. A gradient or image background converts to a range of gray values in mono, which clouds the clear glass; without it, the clear appearance is more transparent and the subject stands out. In Icon Composer, hide the layer while a clear or tinted appearance is selected; icon.json records `"hidden-specializations": [{"value": false}, {"appearance": "tinted", "value": true}]`. The change also applies to tinted, so check both. Vitro's own icon does this; see `examples.md`. [Practice] [Measured]
- **When the hierarchy flattens in clear,** because layers that differed by color have similar values, give those layers black, white and gray mono fills, for example white for the subject, 0.6 gray for secondary elements and black or 0.2 gray for background elements. [Practice]
- **When a photo or painted artwork turns flat or muddy in clear,** add a version made for mono and switch the two by appearance. Mono keeps only the values of the original colors, so colors of similar brightness, such as a pastel wash or a rainbow, merge into one gray. Preview and Image Capture do this: without its alternative, Preview's color wash becomes an almost even light gray, and Image Capture's colored arches blend into the trees and sky. Both alternatives are grayscale images with regraded values. [Measured]
  - **Regrade rather than desaturate;** the system already removes the color. Widen the range, make the subject the lightest area and let the rest fall darker. Preview's alternative darkens the upper corner and keeps the lower half near white.
  - **Keep the same picture,** with the same framing, size and position, so the icon keeps its features in every appearance. A grayscale PNG is enough.
  - **Put both images in the same group,** so the swap adds no group. Give the original an opacity of 1 and 0 in mono, and the alternative 0 and 1 in mono. In Icon Composer, change the opacity while a clear or tinted appearance is selected; icon.json records `"opacity-specializations": [{"value": 0}, {"appearance": "tinted", "value": 1}]` on the alternative. Glass can switch the same way: Image Capture turns glass on for its mono image only.
  - The alternative shows in clear and tinted alike, so check tinted with several tint colors. Dark keeps the original; if dark needs its own version, that is a separate dark specialization.
  - Icon Composer's inspector has no image per appearance, so switch two layers, by opacity as above or by `hidden-specializations`. In Vitro, Image ▸ Replace for Dark… or Replace for Mono… in the layer's inspector adds the copy with the new image and hides the original there; replacing again changes the copy. It keeps the layer's position and scale, so export the alternative at the same page size as the original. icon.json can also name an image per appearance with `image-name-specializations`; see `format.md`. [Measured]
  - Render clear and tinted with and without the alternative, side by side, and keep it only if it reads better.
- Shadows and darkening layers that relied on a cross-group blend mode nearly vanish in mono, and after groups are merged they can become a gray patch. Hide them in mono with an opacity specialization of 0, or move them into the same group as the layer they darken. `vitro fit-groups` measures and applies this automatically. [Measured]
- A good mono annotation also confirms that the icon reads without color, which helps people with color vision deficiencies. [WWDC26]

### Changing elements between appearances

The HIG asks for the same features in every appearance, so that people recognize the icon whichever appearance they choose. Changing an element is still a reasonable choice when it can't be made to read in an appearance, when it disappears, merges into a patch or shows a broken crossing, or when the person wants a distinct look. Apple's own icons switch parts and patches by appearance in Music Classical and Developer. Explain the trade-off and show all six appearances. Swapping a photo for a regraded version of the same picture doesn't change the features, so it stays within the HIG.

## Checklist

- [ ] Default, dark, clear light, clear dark, tinted light and tinted dark are rendered and reviewed.
- [ ] Tinted is checked with several tint colors: `vitro render X.icon --appearance tinted-light,tinted-dark --tint POS,STR`, where POS is the position on the color spectrum and STR the strength, each from 0 to 1. Try several positions such as 0.1, 0.3, 0.6 and 0.85, at high and low strength, and especially bright tints like yellow.
- [ ] In grayscale, the subject separates from the background and its parts separate from each other.
- [ ] The brand color is still recognizable in dark.
- [ ] Any layer hidden or replaced in one appearance is intentional and has been discussed.
