# Review and delivery

## Review

The most common mistake is approving an icon from a large render on a Mac display. Refraction, highlights and detail change considerably at small sizes. [WWDC26]

1. **All six appearances:** `vitro render X.icon --appearance all --overview`. For each, check that the subject is clear, the hierarchy holds, and nothing merges into a patch, turns gray or shows an unexpected edge.
2. **A range of sizes:** Icon Composer 27's waterfall view shows small to large sizes together. From the command line, `vitro export iconset X.icon --appearance all --sizes all --overview -o sizes` and inspect the smallest columns, 16, 29 and 40 pixels. [WWDC26] [Measured]
3. **The smallest context:** an app folder on the iPhone Home Screen shows icons at their smallest. The icon must still be recognizable there. [WWDC26]
4. **Different wallpapers:** Icon Composer's preview offers backgrounds and wallpapers. Check clear and tinted on light, dark and busy wallpapers.
5. **Platforms:** `--platform watchos` for the circle, edge elements and asymmetric compositions; `--platform macos`. In an icon whose iOS and macOS share one design, `vitro check` must report no platform-leftovers warning: Xcode would build those values into the app though Icon Composer doesn't show them.
6. **Among other icons:** the icon should be easy to find on a screen of third-party icons.
7. **On a device, outdoors:** install the app on an iPhone and look at the icon in sunlight, while moving, among dozens of other icons. [WWDC26] Only the person can do this step; suggest it.
8. **Simulators and Device Hub:** Icon Composer 27 works with the Devices app to preview several devices and appearances. [WWDC26] Use a new simulator rather than one the person already uses, or ask first.
9. **OS 26:** if the app supports iOS or macOS 26, check `--generation 26` and make sure `vitro check` reports no svg-strokes warning.

Show the images at each step. When a problem appears, return to the relevant step: composition, layers, materials or appearances.

## Technical checks

```sh
vitro check X.icon                # no errors
vitro verify X.icon -o verify     # actool compiles it; Vitro and ictool agree, or differ only by Vitro-only effects
```

- Common reasons verify fails: more than four groups, which `fit-groups` fixes; missing assets; Vitro-only effects that aren't baked. Use `--plain` to see the system's rendering and decide whether to bake or remove them.
- With a baked group, make sure it isn't stale; `check` reports `stale-bake`.

## Adding the icon to Xcode

- **Drag the .icon file into the Xcode project** next to the asset catalog, **not inside Assets.xcassets**. [WWDC26]
- Turn on **Target Membership** for the app target. [WWDC26]
- In the target's General settings, enter the **file name without the .icon extension** as the app icon name: `AppIcon` for `AppIcon.icon`. [WWDC26]
- **Delete the old AppIcon from the asset catalog** so the app doesn't use the wrong icon or hit a name conflict. [WWDC26]
- To confirm `actool` accepts the icon before building: `vitro export car X.icon -o car`.
- **Alternate app icons** are separate .icon files, each with its own dark, clear and tinted variants. [HIG]
- The App Store image is generated from the .icon file. For marketing images, use `vitro export iconset X.icon --appearance all` or Icon Composer's export. [WWDC25]

## Delivering without Xcode

- PNG files at every size: `vitro export iconset X.icon --appearance all --sizes all --icns`.
- For further editing in Icon Composer: the .icon file, plus `vitro export svg-layers` when it contains Vitro shape layers.
- Images for use outside the system, such as a website, a store banner or a presentation, can leave out the icon's frame. `--no-shape` (on `render` and `export iconset`) keeps the background out to the square's corners and every other glass effect, without the rounded-rectangle shape and its rim. `--no-rim-highlights` and `--no-rim-edges` keep the shape and leave out only that part of the rim. These images aren't app icons: the system always draws an icon with its shape and rim.

## Rights and sources

- Before delivery, check that every file in `Assets` was made for this icon or belongs to the person. If any artwork comes from imported system icons, SF Symbols or images of Apple hardware, point it out with the relevant terms.
- Keep imported reference icons in a separate working folder.
