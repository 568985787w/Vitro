# Materials: lighting, highlights, shadows, translucency, blur, refraction and blend modes

Start from Icon Composer's defaults for a new group and change a property only for a reason. Render all six appearances after each change. The statistics below come from 105 imported system icons, 66 from macOS and 39 from the iOS 27.2 simulator. [Measured]

## Group properties

### Lighting

- **Individual**, the default, gives each layer in the group its own glass edge and highlight. **Combined** lights the whole group as one piece of glass.
- System icons use individual lighting in 320 groups and combined in 14. Combined suits several pieces that form one object whose seams should not show.

### Specular highlights

- On or off. OS 27 adds placement: **automatic**, the default, chooses from the relative brightness of foreground and background; **inside** suits a foreground darker than its background; **outside** suits a background darker than the foreground. OS 27 highlights are sharper than in OS 26 and add a dark edge. [WWDC26]
- System icons: on with automatic placement in 144 groups, outside in 69, off in 66, inside in 55.
- **Narrow elements that look pillowy with glass,** such as the date on a calendar, need the group's specular highlights off or the layer's Liquid Glass off. [WWDC25]
- On handwritten strokes, automatic matched inside, while outside differed by 0.76 levels on average. [Measured]

### Shadow

- **Neutral** is the default at 50 percent. **Chromatic**, written as `layer-color`, tints the shadow with the layer's color. **None** turns it off. OS 27 draws ring shadows with more defined edges. [WWDC26]
- System icons: neutral in 188 groups, chromatic in 81, none in 65. The median opacity is 0.5; common values are 0.5, 0.6, 0.3, 0.7 and 1.
- **When to use chromatic shadows:** a colorful foreground on a light or white background, where a colored shadow suggests light passing through tinted glass. Switch to neutral in the dark and mono appearances with a specialization. [WWDC25] In system icons, 75 of the 83 mono shadow specializations are neutral, while dark specializations often use chromatic shadows, 41 against 29 neutral.
- The bottom group of background elements usually has its shadow off, so the background doesn't appear to float.

### Translucency

- On or off, with an amount. Translucency lets lower groups show through, which strengthens the glass but softens the icon and lowers legibility.
- System icons: on in 189 groups and off in 145. The median amount is 0.3; common values are 0.2, 0.3 and 0.5.
- For OS 27, Apple lowered translucency on most of its own icons in favor of sharpness and legibility; Podcasts keeps some to show refraction between layers. **Existing .icon files are not adjusted automatically.** [WWDC26]
- Translucency also affects **layers without glass** in the group and shifts their color. Groups that hold patches or drawn shadows with glass off usually have translucency off. [Measured]

### Blur

- Frosts what shows through the group from below. 53 system groups use blur, with a median of 0.5. Combined with translucency, it lets lower groups show without competing.

### Refraction

- Available in OS 27 with **depth**, the height and roundness of the edge, and **strength**, which may be negative for inverse refraction. Icon Composer 27 presents them as a two-dimensional control: vertical for depth, horizontal for strength, with a modifier key to lock one axis. [WWDC26]
- 51 system groups use refraction, including negative strengths such as depth 0.1 with strength −0.84.
- Refraction is sensitive to the number of shapes and the amount of overlap, and small changes are magnified at small sizes. For overlapping layers, moderate values usually work at both large and small sizes. [WWDC26]
- Refraction bends mostly near the glass's edge, so artwork under its middle barely changes. If the refraction doesn't show, widen the artwork where it passes under the glass rather than raising the strength: see Widened artwork under refracting glass in `techniques.md`. [Measured]

### Group opacity and blend mode

- Group opacity is almost always 1.
- A group's blend mode applies to the groups below it. System icons: normal 266, multiply 22, plus lighter 19, screen 11, lighten 6, overlay 4, hard light 2, plus darker 2, darken 1, soft light 1.
- **In the mono appearances each group is drawn separately,** so cross-group blend modes have almost no effect there. A shadow layer that darkens the groups below through a multiply group disappears in clear and tinted. [Measured]

## Layer properties

### Liquid Glass

- On in 397 system layers and off in 195. A layer without glass is flat color. Turn glass off for pre-rendered images such as a camera lens or magnifying glass, drawn shadows and patches, thin lines, text, and any element that needs color without glass. [WWDC26] [Measured]
- Switching glass off in the dark appearance is a common specialization, used 42 times.

### Blend modes

- System layers: normal 557, plus lighter 15, multiply 11, screen 5, plus darker 3.
- **Choosing a mode** [WWDC26]:
  - **To darken:** darken, multiply or plus darker. Plus darker keeps more of the underlying color's vibrancy and suits light backgrounds.
  - **To lighten:** lighten, screen or plus lighter. Screen tends to look gray; plus lighter keeps high saturation. Podcasts uses plus lighter, consistent with how system controls blend glass.
  - Blend modes avoid the flat, opaque look of normal and suggest colored glass overlapping.
- A layer that is alone in its group, or at the bottom of its group, blends only with empty space; the group's blend mode is the one that takes effect. [Measured]

### Opacity

- 403 system layers have opacity 1 and **62 have opacity 0**. The zero-opacity layers all switch on in some appearance through a specialization, or the reverse. Opacity is most often specialized for mono, 156 times, and dark, 144 times.
- Use different opacities of one color, such as 0.4, 0.7 and 1, to create depth. [HIG]

### Fill

- System layers: solid 193, the artwork's colors 160, automatic 135, linear gradient 94, automatic gradient 8.
- Document backgrounds: linear gradient 39, system light 37, system dark 19, automatic gradient 6, solid 4. **In the dark appearance every one of the 84 specialized backgrounds is system dark.**
- Icon Composer 27 generates a background gradient from a brand color. [WWDC26]

## Updating an icon from OS 26 to OS 27

Existing .icon files draw with the new renderer without being recompiled, but review them in Icon Composer 27: [WWDC26]

1. Choose specular highlight placement for overlapping layers: automatic, inside or outside.
2. Lower translucency for sharpness.
3. Adjust shadows for the new ring shadows.
4. Calibrate refraction for overlapping layers, usually to moderate values that work at both large and small sizes.

Compare the two renderers with `vitro render X.icon --generation 26 -o g26` and `--generation 27 -o g27`.

## Common pitfalls

- Recreating system glass in a design tool; its glass model differs and can't match. Leave effects to Icon Composer's group properties. [WWDC26]
- Turning every effect on in every group. Background groups usually have shadow and highlights off; patch groups have glass, highlights, shadow and translucency off.
