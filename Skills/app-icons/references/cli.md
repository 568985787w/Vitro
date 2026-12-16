# The vitro command line

`vitro` runs Vitro's own executable without a window. It doesn't affect a running copy of Vitro. The command is at `Vitro.app/Contents/Resources/vitro`; SKILL.md names the installed path. To put it on the PATH:

```sh
ln -s /Applications/Vitro.app/Contents/Resources/vitro /usr/local/bin/vitro
```

- `vitro help` lists the commands and `vitro help <command>` shows a command's options.
- Every command accepts `--json` and then prints one JSON object on standard output.
- Exit status: 0 done, 1 problems found by check, verify or a failed bake, or an icon written without a missing image (`missingAssets` in the JSON), 2 usage error, 3 failure.
- Options are checked before a command runs: one it does not take, a value given to a switch (`--plain=true`) or an argument too many exits 2, and nothing is written.
- Appearance names: `default`, `dark`, `clear-light`, `clear-dark`, `tinted-light`, `tinted-dark`, or `all`. Several can be listed, separated by commas.
- Commands that write an icon create a new file by default. `--force` replaces an existing output, moving the old one to the Trash; `--in-place` changes the original and should be used only when asked.

## Commands

| Command | Purpose | Common options |
|---|---|---|
| `new` | Creates an .icon from SVG and picture files, one `--group [NAME=]FILE[,FILE…]` per group, groups and layers top to bottom | `--background FILL`, `--platform ios,macos`, `--squares unique`, `--link` so layers follow their files, `--vector` for Vitro vector layers |
| `set` | Changes values of the icon, a group or a layer, named as in icon.json, for every appearance or one | `--group G`, `--layer L` (a name, or a number from the top), `KEY=VALUE…`, `--appearance dark` or `mono`, `--platform watchos` (or `ios`, `macos` where each has a design of its own; with `--unset`, also their values left in a shared icon), `--unset KEY`, `--list`, `--dry-run`; writes `X Edited.icon` (or `-o`, `--in-place`) |
| `add` | Puts SVG and picture files into an icon as layers, top to bottom | `FILE…` with `--group G` or `--new-group NAME`, `--above X`, `--below X`, `--front`, `--back`, `--link`, `--vector` |
| `remove` | Takes layers or groups out; lists what followed them | `--layer L`, `--group G` (both repeatable) |
| `move` | Reorders layers or groups, or moves layers to another group | `--layer L` or `--group G` (repeatable), `--front`, `--back`, `--forward`, `--backward`, `--above X`, `--below X`, `--to G`, `--new-group NAME` |
| `duplicate` | Copies layers or groups just above, and exactly over, their originals | `--layer L`, `--group G`, `--name NAME` |
| `merge` | Makes one SVG layer of several in a group, the reverse of `split`; bitmaps can't be merged | `--layer L --layer L…` or `--group G`, `--name NAME` |
| `replace` | Shows another file in an image layer, which keeps its place and style; for one appearance it adds a copy shown only there | `FILE --layer L`, `--appearance dark` or `mono` |
| `align` | Lines layers up by what they draw: one to the canvas, several to each other | `left`, `center` or `right`, and `top`, `middle` or `bottom`; `--layer L`, `--group G`, `--to canvas`, `--together` to move them as one piece |
| `distribute` | Spreads three or more layers evenly between the first and the last | `horizontal` or `vertical`, `--layer L…` or `--group G`, `--by centers` |
| `flip`, `rotate` | Mirrors or turns layers, each about its own center; a group, or layers with `--together`, as one piece | `flip X.icon horizontal` or `vertical`; `rotate X.icon 15` (clockwise) or `--to 0` |
| `fit-grid` | Scales a layer, a group or all the artwork to one of the icon grid's squares or circles and centers it there | `canvas`, `square:768`, `square:512`, `square:256`, `circle:820`, `circle:512` or `circle:204`, `--layer L` or `--group G`, `--keep-center`, `--longest-side`; for a ring `--ring-edge` |
| `highlight` | Adds a group on top that draws only the edges of other layers, and follows them | `--layer L`, `--group G` (default: every layer shown), `--each` for one per layer, `--only-edge` to turn off the specular highlight of the layers' own groups |
| `intersect` | Adds a layer where two layers overlap, which follows both | `--layer A --layer B`, `--name NAME` |
| `draw` | Adds a rectangle, ellipse, polygon, star, superellipse, text, ring or grid as a layer that stays editable with `set` | `KIND KEY=VALUE…` with `--group G` or `--new-group NAME`, placed as in `add`, `--name NAME` |
| `combine` | Makes one shape of layers of a group, styled as the bottom one; `divide` makes a layer per piece | `union`, `subtract`, `intersect`, `exclude` or `divide`, `--layer L --layer L…` or `--group G`, `--name NAME` |
| `outline` | Turns text layers into shapes, which need no font | `--layer L`, `--group G` |
| `crossings` | Lists a group's crossings (`crossings=overlap`) or sets which stroke goes over | `--group G`, `--list`, `NUMBER=normal`, `flipped` or `merged`, `--weave`, `--reset` |
| `render` | Draws the icon to PNG | `--appearance all --overview -o out/`, `--size 64`, `--platform watchos`, `--generation 26`, `--plain` for the system's rendering, `--rtl`, `--tint POS,STR`, `--no-shape` / `--no-rim-highlights` / `--no-rim-edges` for the frame |
| `export iconset` | PNG files at every size, like Icon Composer's Export To ▸ Icon Set | `--sizes all --overview`, `--sizes mac` or `ios,300` (`full`, `all`, `mac`, `ios`, `watchos` and pixels), `--icns`, `--mac-shadow`, `--direction both`, the same frame options as `render` |
| `export svg-layers` | Vitro's shape, text and vector layers as SVG files for Icon Composer | |
| `export car` | Compiles with `actool` into Assets.car, plus AppIcon.icns for macOS | `--platform macos` |
| `passes` | One appearance's render as layered PNGs with blend modes, for Pixelmator Pro | `--appearance dark`, `--plain`, `--size 2048`, `--pixelmator` to stack them there, `--maps` to add the glass maps; see `layered-export.md` |
| `maps` | Each glass group's height, direction, shape and edge-blur maps, as the renderer computes them | `--size 2048`, `--platform watchos`, `--generation 26`; see "Glass maps" in `layered-export.md` |
| `patch` | Shadow, dark-edge, highlight and rim layers for crossings a group can't show, Apple's way, fitted from a reference version that it makes from the icon's Vitro crossings (or one given with `--ref`) | `[--keep-reference] [--bake] [--spot x,y] [--exclude x,y,r] [--lift x,y]`, or `--ref R.icon --upper NAME --spot x,y [--lift x,y]`; see "Crossing strokes" in `techniques.md` |
| `export grid` | Vitro's blueprint grid as one filled SVG, from its values; no .icon needed | `-o grid.svg`, `--platform watchos`, `--color #000000`, `--line-width 12`; see `composition.md` for every value |
| `import` | Creates an .icon from an app, an .ipa, an Assets.car, a system graphic icon, a simulator app, Calendar or Clock | `import Maps`, `import Photo --list` to search by name, `import graphic NAME`, `import simulator NAME --runtime 27.2` |
| `info` | Platforms, background, groups shown per appearance, each group's material, each layer, and Vitro-only features | |
| `check` | Too many groups, missing assets, files and names Xcode refuses, layers without an image in some appearance, SVG strokes and invisible shapes, upscaled images, iOS and macOS values a shared icon doesn't show but Xcode builds in, Vitro-only effects | `--strict` also fails on warnings |
| `fix strokes` | Converts SVG strokes to outlines and removes invisible shapes | writes `X Fixed.icon` |
| `fix files` | Fixes what Xcode can't use, as every save in Vitro does: other picture types and turned photos become upright PNGs, long names are shortened, missing images per appearance are added | writes `X Fixed.icon` |
| `bake` | Saves Vitro-only effects into the icon as one group | writes `X Baked.icon` |
| `verify` | Compiles with `actool`, renders each appearance with `ictool` and compares with Vitro | `-o out/` keeps the images |
| `fit-groups` | Merges neighboring groups until four are shown | `--max N`, `--dry-run`; writes `X Fitted.icon` |
| `split` | Splits an SVG image layer into image layers that overlay exactly where it drew, each placed and styled like the original | `--layer NAME`, `--group NAME`, `--by elements` (the default; a top-level `<g>` stays whole), `shapes` (holes stay with their shape) or `colors`; writes `X Split.icon` |
| `link` | Makes an image layer follow a file drawn elsewhere (an SVG or picture); split linked layers follow their elements by name | `FILE --layer NAME`, `--group NAME`, `--unlink`; writes `X Linked.icon` (or `-o`, `--in-place`) |
| `refresh` | Shows changed linked files again, keeping each layer's place and style; split parts are cut again and matched by name | Reports missing files, missing and new parts (exit 1 when something can't be followed); writes `X Refreshed.icon` (or `-o`, `--in-place`) |
| `doctor` | Checks the private renderer, the GPU, ictool and actool still behave as Vitro expects | Run it first after a macOS or Xcode update; if a required check fails, don't trust `passes`, `maps`, `patch` or `verify` |
| `skill install` | Installs this skill for an agent | `--dir PATH`; the default is `~/.claude/skills` |

## Pipelines

**Build an icon from exported artwork** and set its materials and appearances:

```sh
vitro new X.icon --group Subject=subject.svg --group Backdrop=hills.svg,sky.svg --background "linear:#8EC5FF,#1E5BD8"
vitro set X.icon --list                                                    # every value, as set takes it
vitro set X.icon --group Subject translucency=0.4 shadow=neutral:0.6 --in-place
vitro set X.icon --layer Backdrop/sky glass=off --in-place
vitro set X.icon --layer Subject/subject fill=#FFFFFF --appearance mono --in-place   # Clear and Tinted
vitro render X.icon --appearance all --overview -o renders
```

`vitro help set` lists the keys and how fills, shadows and refractivity are written. Without `--appearance` the base value changes; an appearance with its own value keeps it, and the output says so.

**Rearrange an icon's layers and groups:**

```sh
vitro add X.icon badge.svg --new-group Badge --in-place
vitro move X.icon --layer Backdrop/sky --new-group Sky --back --in-place
vitro move X.icon --group Badge --below Subject --dry-run
vitro merge X.icon --layer Backdrop/hills --layer Backdrop/trees --name land --in-place
```

`add`, `remove`, `move`, `duplicate` and `merge` name groups and layers as `set` does and print the new outline. Numbers count in the icon as it was before the command, so read the outline again before the next one, or use names. They write `X Edited.icon` unless `-o` or `--in-place` is given. Read the notes: a layer moved to a group with another position or scale is drawn elsewhere, and `merge` drops gradient fills that differ.

**Arrange the artwork and give an appearance its own image:**

```sh
vitro align X.icon center middle --group Subject --together --in-place     # the whole subject, centered by what it draws
vitro distribute X.icon horizontal --group Bars --in-place
vitro fit-grid X.icon circle:820 --group Subject --in-place               # as big as the grid's large circle
vitro rotate X.icon -12 --group Subject --in-place
vitro replace X.icon moon.svg --layer Subject/sun --appearance dark --in-place
```

`align` centers by the artwork's bounds; check the result by eye, as `centering.md` explains. icon.json has no rotation or flip, so turned artwork is written as a file of its own. An image for Dark becomes a layer named “sun (Dark)” that only Dark shows, which Icon Composer can edit. Change that layer, not the original, to adjust it later. An appearance with its own position keeps it; the notes say so.

**Draw simple artwork** without an SVG file:

```sh
vitro draw X.icon rectangle size=560 corner=140 continuous=on --new-group Subject --name plate --in-place
vitro draw X.icon star points=6 inner=0.4 size=300 --group Subject --name star --in-place
vitro combine X.icon subtract --layer Subject/plate --layer Subject/star --name badge --in-place
vitro draw X.icon text text=A font="SF Pro Rounded" weight=heavy font-size=400 --new-group Letter --in-place
vitro outline X.icon --group Letter --in-place
```

`vitro help draw` lists each kind's keys. Sizes are points of the 1024 pt canvas. Draw detailed or irregular artwork as an SVG and `add` it. Blueprint grids are for design work; leave them out of the delivered icon unless they are part of the design.

**Weave crossing strokes** that are layers of one group:

```sh
vitro set X.icon --group Knot crossings=overlap --in-place
vitro crossings X.icon --group Knot --weave --in-place
vitro crossings X.icon --group Knot --list
vitro crossings X.icon --group Knot 2=flipped --in-place
```

Crossing numbers change when layers move, so list them again before changing one. Like the group effects below, crossings need baking.

**Use what only Vitro has,** when the native properties are not enough:

```sh
vitro set X.icon --group Lens refractivity=0.6,0.5 dispersion=0.4 --in-place
vitro set X.icon --group Subject translucency-fade=outside-in:0.2,0.8:ease-out --in-place
vitro set X.icon --layer Backdrop/sky "fill=linear:#0B1E5B,#3E7BFA 60%,#FFD27A" --in-place
vitro set X.icon --layer Subject/badge fill=layer:Backdrop/sky --in-place
vitro intersect X.icon --layer Subject/gear --layer Subject/spokes --in-place
vitro set X.icon bake-effects=on --in-place
```

`dispersion`, `translucency-fade` and `crossings` are group settings, the same in every appearance. Icon Composer and the system leave them out until they are baked (`vitro bake`, or `bake-effects=on` for every save), and baking serves Default and Dark only and takes one of the four groups. Gradients of several colors, `image:` and `layer:` fills are saved as a picture of the layer, which needs no baking. A highlight also takes a group. `vitro set X.icon --layer H follows=off` frees a highlight or intersection.

**Inspect an icon,** your own or a reference:

```sh
vitro info X.icon
vitro render X.icon --appearance all --overview -o renders
```

Open the overview image and show it to the person.

**Study a system icon's structure** without reusing its artwork:

```sh
vitro import Photo --list
vitro import Photos -o Photos.icon
vitro info Photos.icon
```

Keep imported icons in a working folder, apart from the project being delivered.

**Check before delivery:**

```sh
vitro check X.icon                        # an svg-strokes warning leads to fix strokes
vitro fix strokes X.icon                  # writes "X Fixed.icon"
vitro fit-groups "X Fixed.icon"           # only for too-many-groups; writes "X Fixed Fitted.icon"
vitro verify "X Fixed Fitted.icon" -o verify
vitro export iconset "X Fixed Fitted.icon" --appearance all --sizes all --overview -o sizes
```

**Edit an appearance by hand:**

```sh
vitro passes X.icon --appearance dark --plain --pixelmator   # writes "X-dark Passes/" and opens it as layers
vitro passes X.icon --plain --pixelmator --maps              # also the glass maps, in a hidden group "Maps"
```

After editing, bring the merged result back as described in `layered-export.md`.

**Compare OS 26 and OS 27:**

```sh
vitro render X.icon --generation 26 --appearance all --overview -o g26
vitro render X.icon --generation 27 --appearance all --overview -o g27
```

## JSON output

- `new --json`: `path`, `groups` (top to bottom, each with `index`, `name` and `layers`, whose `index` and `name` are what `set` takes), `notes` and `problems` as in `check`.
- `set --json`: `target`, `variant` (null for the base), `changes` (each with `key`, `before` and `after`), `notes`, and `path` (null when nothing was written). `set --list --json`: `objects`, each with `target`, `name`, `group`, `layer` and `values` (`value` and the `variants` that override it).
- `add`, `move`, `duplicate` and `merge --json`: `items` (each with `group`, `layer` and `name`, the numbers as they are now), `groups` as in `new`, `notes`, `problems`, and `path` (null when nothing was written). `remove` gives `removed` and `merge` also `merged`, the titles of what is gone.
- `replace`, `highlight`, `intersect`, `draw`, `combine` (also `combined`) and `outline --json`: as `add`. `crossings --json`: `groups`, each with `group`, `name` and `crossings` (`number`, `over`, `under`, `center` in canvas points, `state`); after a change also `changes`, `notes` and `path`. `fit-grid --json`: `changes` (`target`, and `before` and `after` with the artwork's `center` and `size`, or a ring's `edge` and `distance`), `notes` and `path`. `align`, `distribute`, `flip` and `rotate --json`: `changes` (each with `target`, and `before` and `after` with `center` and `size` of what the layer draws, in canvas points, `rotation` and `flipped`), `notes` and `path` (null when nothing was written).
- `check --json`: `{"ok", "errors", "warnings", "problems": [{"code", "severity", "message", "fix"}]}`. The codes are `too-many-groups`, `missing-asset`, `missing-image`, `asset-type`, `asset-name`, `asset-orientation`, `long-name`, `empty-group`, `svg-loops` (an SVG's `<use>` elements show themselves; Icon Composer and Xcode can't read it), `svg-strokes`, `upscaled-image`, `platform-leftovers`, `vitro-effects` and `stale-bake`; `fix` names the suggested command.
- `passes --json`: `folder`, `layers` (bottom to top, each with `file` and `blend`), `groups` and `recomposeError8bit` with the `max` and `mean` difference of the passes stacked again, and `fromFilesMax` and `fromFilesMean` for the PNG files read back and stacked.
- `maps --json`: `folder`, `canvas` and `groups` (bottom to top, each with `name` and `files`: `height`, `direction`, `shape` and `edgeBlur`; a group whose layers all have Liquid Glass off has none).
- `patch --json`: `output`, `layers` (each with `name`, `appearance`, `kind` (`shadow` for the black layers, `highlight` for the white ones) and the fitted `opacity`) and `difference8bit` per appearance, `before` and `after`, from `vitro` and, when found, `ictool` (with highlights, for the shadow layers alone); with `--lift`, `liftDifference8bit` the same around the lift points against the reference; without `--ref`, `reference` (its path) and `fromCrossings` (`group`, `crossings`, `spots`, `exclude`, `lifts`, `radius`, `feather`, `liftRadius`, `notes`); with `--bake`, `baked` (the appearances the picture serves).
- `doctor --json`: `checks`, each with `id`, `ok`, `required` and `detail`.
- `info --json`: `platforms`, `background`, `visibleGroups` with the number of groups per appearance, and `groups`, each with `material`, `vitroOnly` and `layers`.
- `fit-groups` and `verify` report the mean difference per appearance in 8-bit levels. Under 1 level is hard to see; 1 to 3 levels calls for a visual comparison; more than 3 is a visible difference with a cause worth finding.

## Comparing images

- The renderer outputs extended-range sRGB with HDR headroom. Drawn into an ordinary Core Graphics context it is tone-mapped and about 4 levels darker. Compare images written as PNG and read back; vitro's own comparisons do this. [Measured]
- `ictool` renders in Display P3, and vitro compares in Display P3.
