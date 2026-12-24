<p align="center">
  <img src=".github/images/icon-default.png" alt="The Vitro icon" width="128">
</p>

<h1 align="center">Vitro</h1>

<p align="center">
  <a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a>
</p>

> **Simplified Chinese Localization Fork**
> This repository tracks upstream [jhao941/Vitro](https://github.com/jhao941/Vitro) (MIT License) with full macOS Simplified Chinese UI localization (`zh-Hans.lproj`) and automated daily upstream sync (`scripts/workflows/sync-upstream.yml`). On English macOS systems, Vitro continues to display in English; on Simplified Chinese macOS systems, it displays in Simplified Chinese automatically. See [README.zh-CN.md](README.zh-CN.md) for details.

Vitro is a Mac app for designing Liquid Glass app icons and for studying
Liquid Glass itself. It opens and saves Icon Composer documents, draws them
with the same renderer the system uses, and places the glass of different
OS releases side by side on one canvas.

<!-- Video, 15–20 seconds: the exploded 3D view turning, glass from iOS 26,
iOS 27 and macOS 27 on one canvas, then the Refraction view. -->

## Features

- **Edit Icon Composer documents.** Open and save `.icon` files with groups,
  layers, Liquid Glass and all six appearances, for iOS, macOS and watchOS.
- **Go beyond Icon Composer.** Rotate, flip and stretch layers; add shapes,
  text and multicolor gradients; split, recolor and merge SVGs; link layers to
  files from Illustrator, Figma or Inkscape. Vitro saves the results as
  ordinary artwork, so they look the same in Icon Composer, Xcode and on
  device.
- **Add effects Icon Composer can’t draw.** Weave strokes where they cross, add
  chromatic dispersion, and save these Vitro Effects into the icon as images.
- **Align to the icon grid.** Fit layers to the grid’s squares and circles,
  snap while dragging, and add concentric rings or a blueprint grid.
- **Compare glass across releases.** Draw each group with the 26 or 27 icon
  glass, or with the system materials of macOS 27 and installed iOS simulator
  runtimes, without starting Simulator.
- **Look inside icons.** Open app icons from your Mac or an iOS simulator as
  layered documents, separate the layers in 3D, and overlay the glass’s
  height, direction and refraction on the canvas.
- **Export icon sets.** Export every appearance at every size, with .icns
  files and an overview, previewing small sizes pixel by pixel.
- **Edit in Pixelmator Pro.** Split an appearance into blended layers, edit
  them in Pixelmator Pro and bring the changes back.
- **Work from the command line or with an agent.** The `vitro` command
  creates, edits, renders, checks and exports icons; the included app-icons skill
  guides an agent such as Claude Code from design to delivery.

## Requirements

- A Mac with macOS 27. Vitro uses the icon renderer and glass materials built
  into macOS 27.
- Xcode 27, to build Vitro and to compile and compare icons with
  `vitro verify`, which uses Xcode’s `actool` and Icon Composer
- iOS simulator runtimes, to use iOS glass (optional; install them in Xcode
  Settings > Components)
- Pixelmator Pro, to edit icons as layered images (optional)

## Getting started

1. Download the disk image from the
   [latest release](https://github.com/jhao941/Vitro/releases/latest).
2. Open it and drag Vitro to the Applications folder.
3. Open Vitro.

Vitro opens with an empty icon, as File > New Icon makes. To place glass over
a picture or a movie instead, choose File > New Scene. To open an existing
icon, choose File > Open; to open the icon of an app, choose File > Import Icon.

### Build from source

1. Clone the repository:

   ```bash
   git clone https://github.com/jhao941/Vitro.git
   ```

2. In the Vitro folder, run:

   ```bash
   ./run.sh
   ```

   It builds Vitro in `.build/Vitro.app` and opens it.

### Use the command line

To use the `vitro` command from any folder, link it into a folder in your
path. On a Mac with Apple silicon, `/usr/local/bin` may not exist yet;
creating it and linking into it require an administrator password:

```bash
sudo mkdir -p /usr/local/bin
```

```bash
sudo ln -s /Applications/Vitro.app/Contents/Resources/vitro /usr/local/bin/vitro
```

If you built Vitro from source, link to
`"$PWD/.build/Vitro.app/Contents/Resources/vitro"` instead.

Run `vitro help` to see the commands, and `vitro help` followed by a command
name for its options. For example, to create an icon from two SVG files and
give it a dark background of its own:

```bash
vitro new Sun.icon --group Sun=sun.svg --group Hills=hills.svg --background "#FFD27A"
```

```bash
vitro set Sun.icon fill=system-dark --appearance dark --in-place
```

`vitro add`, `remove`, `move`, `duplicate` and `merge` change its layers and
groups:

```bash
vitro move Sun.icon --group Hills --front --in-place
```

`vitro replace` changes a layer's image, in every appearance or only in Dark or
Mono. `vitro align`, `distribute`, `flip` and `rotate` arrange layers, and
`vitro fit-grid` scales artwork to a square or circle of the icon grid:

```bash
vitro align Sun.icon center middle --group Sun --together --in-place
vitro fit-grid Sun.icon circle:820 --group Sun --in-place
```

`vitro set` also changes what only Vitro has, such as dispersion, translucency
directions and gradients of several colors. `vitro highlight` and
`vitro intersect` add layers that follow others:

```bash
vitro highlight Sun.icon --group Sun --in-place
```

`vitro draw` adds shapes, text, concentric rings and blueprint grids, which
`vitro set` can change later. `vitro combine` unites, subtracts, intersects,
excludes or divides shapes, `vitro outline` turns text into shapes, and
`vitro crossings` sets which stroke goes over at each crossing:

```bash
vitro draw Sun.icon star points=8 size=500 --group Sun --name Rays --in-place
vitro set Sun.icon --layer Rays points=12 inner=0.6 --in-place
```

### Install the agent skill

```bash
vitro skill install
```

This installs the app-icons skill in `~/.claude/skills`, where Claude Code
finds it. For another agent, choose its skills folder with
`--dir`. The skill relies on viewing renders, so use it with a model that
can see images.

## How it works

**Icons.** Vitro draws icons with the renderer that macOS uses for app
icons, the same one behind Icon Composer and `ictool`. An icon in Vitro
looks the way it looks on the system, and `vitro verify` measures the
remaining difference against Icon Composer.

**System glass.** The materials in a scene come from the system itself.
Vitro reads the glass presets that SwiftUI and AppKit define on macOS 27
each time it starts, so the presets always match the installed system. For
iOS glass, Vitro runs a small helper inside each iOS simulator runtime that
Xcode has installed. The helper draws the glass with that runtime’s own
SwiftUI, without starting Simulator or opening a window, and returns the
result to the canvas.

## Credits

- [**SimRun**](https://github.com/unixzii/SimRun) by unixzii (MIT License)
  showed how to run an iOS simulator runtime’s code in a process of your own.
  Vitro’s iOS glass helper follows this approach.
- [**decant**](https://github.com/kylebshr/decant) by kylebshr inspired the
  import of app icons as layers.
- The icon browser’s Cover Flow view is based on the
  [Cover Flow tutorial](https://www.youtube.com/watch?v=XCWYi34cmlY) by Kavsoft.

## Disclaimer

Vitro is an independent project. It isn’t affiliated with, sponsored by or
endorsed by Apple Inc.

Vitro relies on private frameworks in macOS and in the iOS simulator
runtimes. It can’t be distributed through the App Store, and a future
version of macOS or Xcode may change or break it; `vitro doctor` checks
whether it still works after an update.

This repository contains no Apple icons, artwork or other assets. Icons you
open from apps on your Mac belong to their owners; use them for study, and
don’t redistribute them.

Apple, Mac, macOS, iOS, watchOS, Xcode and SwiftUI are trademarks of Apple
Inc. Other names are trademarks of their respective owners. If you’re a
rights holder and want something changed or removed, open an issue.

## License

The code in this repository is available under the [MIT License](LICENSE).
The license doesn’t cover Apple’s software, icons or materials.
