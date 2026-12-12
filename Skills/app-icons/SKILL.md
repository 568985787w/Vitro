---
name: app-icons
description: Design, build, check and deliver app icons for Apple platforms as Icon Composer documents (.icon), the layered Liquid Glass app icons of iOS, iPadOS, macOS and watchOS 26 and later. Use when someone wants to develop an icon concept or composition, split artwork into layers and groups, choose Liquid Glass properties such as specular highlights, shadows, translucency, blur, refraction and blend modes, create the dark, clear and tinted appearances, fix problems such as "Too many visible groups", strokes that fill in on iOS 26 or a subject that disappears in the clear appearance, render and compare icons with the vitro command line, edit renders by hand and bring them back into Icon Composer, or add an icon to an Xcode project. Also use when someone mentions Icon Composer, a .icon file, app icon appearances or Liquid Glass icons. Needs a model that can view images to judge renders.
---

# App icons

This skill covers the whole life of an app icon: the idea, the artwork, the layer and group structure in Icon Composer, the Liquid Glass materials, the appearances, checks, and delivery to Xcode. It uses the `vitro` command line that ships with Vitro.

The command is at `/Applications/Vitro.app/Contents/Resources/vitro`. `vitro skill install` writes the path of the installed copy here. Run `vitro help` for the commands and `vitro help <command>` for options. See `references/cli.md`. After a macOS or Xcode update, run `vitro doctor` first: `passes`, `maps`, `patch` and `verify` rely on private interfaces, and their results can't be trusted while a required check fails.

## How to use this skill

The guidance in this skill draws on the Human Interface Guidelines, Apple's WWDC sessions on app icons, the structure of Apple's own icons, and experience making icons with Icon Composer. It carries two kinds of weight.

- **HIG prohibitions take priority.** Where the HIG says an icon should not do something, such as include text that isn't essential, replicate Apple hardware, or bake shadows and highlights into the artwork, explain the guideline and its reason clearly and recommend an alternative that follows it. The SF Symbols license, described below, carries the same weight. The final decision remains with the person.
- **Everything else is a recommendation.** WWDC advice, measurements of Apple's icons, and working practices describe approaches that tend to produce clear, legible icons; none of them is required. When a request differs from one, mention the difference and its likely effect once, offer an alternative if there is one, and let the person choose. Then carry out their choice as well as possible.
- **Compare with images.** When the better option is unclear, render both versions side by side so the person can decide from the results.
- **Looking at images is part of the work.** Most steps end in judging renders: crops of the crossings, the clear and tinted appearances, before and after. Use this skill only if you can view images in this session (open a render and see it). If you can't, tell the person, don't judge a design from numbers alone, and do only the steps that need no looking, such as `vitro verify`, `vitro fix strokes`, `vitro fit-groups` or adding the icon to an Xcode project.
- **Offer a range of directions.** Propose more than one approach, and treat the techniques and examples in this skill as starting points to adapt rather than templates to copy.

### Limits of the tools

Some constraints come from Xcode and the system renderer rather than from design guidance. Explain them and offer a workaround; every design has to work within them.

- Xcode's asset compiler rejects an icon that shows **more than four groups** in any appearance on any platform, with "Too many visible groups". `vitro fit-groups`, or Arrange ▸ Fit to Four Groups in Vitro, merges groups when needed.
- The OS 26 renderer fills SVG strokes and invisible shapes; `vitro fix strokes` converts them.
- A flattened image of the whole icon doesn't work in the clear and tinted appearances.

### Rights and licenses

- **Imported system icons belong to Apple and to the owners of each app.** Use them to study structure. If a design starts to reuse their artwork, point it out.
- **The SF Symbols license prohibits using symbols, or images confusingly similar to them, in app icons, logos or other trademarked uses.** Symbols are fine in sketches, placeholders and test files. If a delivered design uses one, explain the license terms plainly; the decision and its responsibility belong to the person.

### Working practices

1. **Work on copies.** Copy the person's .icon, SVG and PNG files to a working folder. `vitro` writes new files by default, such as `X Fixed.icon` and `X Fitted.icon`; use `--in-place` only when asked.
2. **Render every step and show the images.** Use `vitro render --appearance all --overview`, crop and enlarge the parts that matter, and compare before and after side by side.
3. **Judge the result with the system renderer.** Icon Composer, Xcode and the system draw an icon through the same renderer; `vitro verify` and `vitro render --plain` show that result. Effects that only Vitro draws are listed in `references/vitro-features.md`.

## Workflow

Work through the steps roughly in order and check in with the person at each one. Skip, reorder or revisit steps when the work calls for it. When the request covers only part of the work, such as finishing the dark appearance, start at that step after running `vitro info` and `vitro render --appearance all --overview` on the current icon.

1. **State the core metaphor in one sentence.** Decide what the app does and how people will recognize it, then name one object or symbol that expresses it. See `references/principles.md`.
2. **Sketch, then simplify.** Draw a few directions that differ in approach, and remove detail until the subject is just recognizable. Filled, overlapping shapes seen from the front usually work best. Place and size the subject by eye as well as by the grid. See `principles.md`, `references/composition.md` and `references/centering.md`.
3. **Study related icons.** Import comparable system icons with `vitro import` and read their structure with `vitro info`. See `references/layers-and-groups.md` and `references/examples.md`.
4. **Split the artwork into layers and groups.** Separate elements by depth and by color, and plan no more than four groups. Export full-canvas 1024 × 1024 SVG or PNG files with text and strokes converted to outlines. See `layers-and-groups.md` and `references/artwork.md`. Build the icon from the files with `vitro new`; rearrange it later with `vitro add`, `move`, `remove`, `duplicate` and `merge`.
5. **Set the materials.** Start from Icon Composer's defaults and change a property only for a reason, with `vitro set`. See `references/materials.md`.
6. **Create the appearances.** Finish the default appearance first, derive dark from it, then annotate mono for clear and tinted. See `references/appearances.md`.
7. **Check and fix.**
   ```sh
   vitro check X.icon            # group count, missing assets, strokes, soft images, Vitro-only effects
   vitro fix strokes X.icon      # when check reports SVG strokes or invisible shapes
   vitro fit-groups X.icon       # when more than four groups are visible
   vitro verify X.icon -o out/   # compiles with actool and compares with Icon Composer's renderer
   ```
8. **Review at every size and in context.** Check all six appearances, small sizes, light and dark wallpapers, and the icon among others. See `references/review-and-delivery.md`.
9. **Deliver.** Add the .icon file to the Xcode project or export images. See `review-and-delivery.md`.

Specific techniques such as hidden glass layers for edge highlights, concentric rings, intersection layers, widened artwork under refracting glass, crossing strokes and drawn contact shadows are in `references/techniques.md`. Layered PNG passes for editing in Pixelmator Pro, the renderer's glass maps (`vitro maps`: height, edge direction and shape per group, for masks that follow the glass), how each group's refraction bends what is behind it (`vitro refraction`) and the rules for bringing edited images back into Icon Composer are in `references/layered-export.md`.

## Sources

Each guideline in the references names its source. When sources disagree about a fact, prefer them in this order:

- **[HIG]** Human Interface Guidelines, App icons.
- **[WWDC26]** WWDC26 session "Icon Composer for Beginners Group Lab". Some answers in this question-and-answer session are not documented elsewhere.
- **[WWDC25]** WWDC25 sessions "Say hello to the new look of app icons" and "Create icons with Icon Composer".
- **[Measured]** Measured with Icon Composer's renderer, Xcode's asset compiler or the iOS Simulator.
- **[Practice]** Learned while making icons.

HIG prohibitions carry the most weight, as described in "How to use this skill." The HIG's other recommendations, like the rest of this guidance, can be weighed against the goals of a design. A common case is changing elements between appearances: the HIG recommends the same features in every appearance, yet Apple's own icons switch parts in the clear and tinted appearances when an element can't be made to read there.

## Where to look

| Task | Reference |
|---|---|
| Concept, metaphor, simplicity, what to avoid | `references/principles.md` |
| icon.json, platforms, sizes, color spaces, OS 26 and OS 27 | `references/format.md` |
| Grids, including Vitro's blueprint grid; watchOS, small sizes | `references/composition.md` |
| Geometric and optical centering, optical size | `references/centering.md` |
| Splitting layers, groups, the four-group limit, how Apple's icons are built | `references/layers-and-groups.md` |
| Lighting, highlights, shadows, translucency, blur, refraction, blend modes | `references/materials.md` |
| Default, dark, clear and tinted appearances | `references/appearances.md` |
| Techniques | `references/techniques.md` |
| Preparing SVG and PNG artwork | `references/artwork.md` |
| Layered PNG passes, glass maps and Pixelmator Pro | `references/layered-export.md` |
| Effects only Vitro draws, baking | `references/vitro-features.md` |
| vitro commands and pipelines | `references/cli.md` |
| Review checklist and Xcode integration | `references/review-and-delivery.md` |
| Worked examples, with the example files in `examples/` | `references/examples.md` |
