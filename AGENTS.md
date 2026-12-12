# Vitro

Vitro is a SwiftUI macOS app for designing Liquid Glass app icons and studying
the glass itself. It opens and saves Icon Composer documents (`.icon`) and
draws them with the system's own icon renderer.

## Layout

- `Sources/GlassRenderer`: every use of private API. A scene goes in, a
  `CGImage` comes out. Keep private API out of `Sources/Vitro`.
- `Sources/Vitro`: the app and the `vitro` command line, one executable. The
  binary runs the CLI when its first argument is a command listed in
  `CLI.commands` (`CLI.swift`); otherwise it starts the app. The options each
  command takes are listed in `CLIOptions.swift` and checked before it runs.
- `Sources/Vitro/Tests`: the self-tests (see below).
- `SimGlass`: the helper that draws iOS glass inside an iOS simulator runtime.
- `Skills/app-icons`: the agent skill shipped with Vitro.

## Icon Composer compatibility

- A `.icon` saved by Vitro must open in Icon Composer and Xcode unchanged.
  Vitro's own settings go in `"vitro"` keys, which Icon Composer ignores.
- A value Icon Composer can't hold is either written into the layer's artwork
  (rotation, stretch, image and multicolor fills) or saved as Vitro Effects
  (File ▸ Save Vitro Effects into Icon). It is never dropped silently.
- In the inspector, such a value shows the Vitro badge after its row name
  (`.vitro(.effect)` or `.vitro(.artwork)` on `PropertyRow`), only while it
  is in use and only in `.icon` documents.
- An icon offers only what icon.json can store. A picture or movie behind an
  icon is the toolbar's canvas background, which is never exported.

## Self-tests

Self-tests run inside the app binary, driven by launch arguments, because they
need the real renderer, AppKit and the GPU. There is no XCTest target.

- Headless checks: `.build/release/Vitro --<name>check …`, for example
  `--transformcheck`, `--turncheck <folder>` or
  `--textcheck <in.icon> --textout <folder>` (the arguments each takes are in
  `SelfTest.runHeadlessIfRequested`). Each prints `ok` or `FAIL` per case and
  exits; read the output for `FAIL`. Checks that edit SVG layers (`--fillcheck`,
  `--linkcheck`, `--splitcheck`) need an icon with an SVG image layer.
- Window shots: `--shot group|layer|canvas` with options such as
  `--open <file.icon>`, then capture the printed window id.
- A new feature that changes how a document is saved or drawn gets a check
  next to the existing ones, registered in `SelfTest.runHeadlessIfRequested`.

## Interface text

Follow Apple's Human Interface Guidelines, and keep only text that states a
consequence or limit the control itself doesn't show.

- Title Case for menus, buttons, inspector rows and labels; sentence case for
  Settings, switches, tooltips and footers.
- Tooltips: one imperative line, about 60 characters at most, no period. Leave
  a control without one rather than restate its name.
- US spelling, curly quotes (’ “ ”), contractions (can’t, couldn’t), and a
  single `…` character.
- Terms: canvas background, Vitro Effects, All (not Every), Full Size, Design
  Generation.

## Documentation

`README.md` and `README.zh-CN.md` are the public introduction. Keep the two in
step when either changes.
