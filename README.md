![Sprawl](Resources/banner.png)

# Sprawl

**A simple drawing app for macOS. Like Paint, but for the Mac.**

Sprawl is a free, open-source drawing app for anyone who misses a simple Paint on macOS.
Draw right away on an infinite canvas, or on a page with a fixed size. Pen, shapes, text, pictures and sticky notes,
saved automatically. No accounts, no cloud, no AI. Open it and draw.

**[Download Sprawl](../../releases/latest)** for Macs with Apple silicon and macOS 26

![Sprawl on black paper: a sketch of mountains and a lake, with two sticky notes](Resources/screenshot-black.png)

![Sprawl on white paper with dots: three steps of a plan joined by arrows, a sticky note and a selected drawing](Resources/screenshot-white.png)

## Install

1. Download the latest `Sprawl-….zip` from [Releases](../../releases/latest).
2. Open the zip file and drag **Sprawl** into your Applications folder.
3. The first time you open it, macOS says it cannot check Sprawl for malware. That is because Sprawl is not notarized
   by Apple, which needs a paid developer account. To open it anyway, click **Done**, then go to
   **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to Sprawl. You only need to do this once.

If you prefer not to run a downloaded app, [build it yourself](#build-it-yourself) from the source code.

**Updating:** Sprawl tells you when a new version is out. Download it the same way and replace Sprawl in your
Applications folder. Your boards stay as they are.

## Features

- **Infinite canvas** to pan as far as you like and zoom from 0.2% to 6400%, or a page with a fixed size (A4, square, widescreen)
- **Pen, marker and highlighter**, eraser, paint bucket and eyedropper
- **Shapes and arrows**, text and sticky notes
- **Pictures**: paste or drop them in, then resize, rotate and draw on them
- **Select** to move, resize, rotate, recolor, copy and paste, with unlimited undo
- **Black or white paper**, with dots or lines if you like
- **Save as PNG or PDF**: the whole board, a page, a selection or any area you choose
- **Boards**: as many as you like, in an overview with previews, all saved automatically.
  Deleted boards wait in Recently Deleted for 30 days, so you can restore them or delete them for good
- **⌥ Space** brings Sprawl to the front from any app

## Shortcuts

Every tool has a single-letter key: V select, P pen, E eraser, S shapes, T text, N sticky note, F paint bucket, I eyedropper.

<details>
<summary>All keyboard shortcuts</summary>

| Key | Action |
| --- | --- |
| V | Select |
| P / M / H | Pen / marker / highlighter |
| E | Eraser (press again to switch between parts and whole objects) |
| S | Shapes (last used) |
| L / A / R / O | Line / arrow / rectangle / ellipse |
| T | Text (Escape or a click elsewhere finishes) |
| N | Sticky note (Escape or a click elsewhere finishes) |
| F | Paint bucket |
| I | Eyedropper (Escape cancels) |
| C | Select an area to copy or save (Escape forgets it) |
| 1–9 | Colors |
| Shift while drawing a shape | Straight line, square, circle |
| Shift + drag with the pen | Select instead of drawing (the selection tool stays on; P draws again) |
| Shift + click | Add to or remove from the selection |
| Shift while resizing | Shapes keep their ratio, everything else stretches freely (except text) |
| Drag a side handle | Stretch in one direction (not for text) |
| Drag just outside a corner | Rotate (the cursor becomes a curved arrow) |
| Shift while rotating | Steps of 15° |
| ⌥ + drag | Duplicate |
| Arrow keys | Nudge the selection (with Shift: 10 steps) |
| ⌫ | Delete the selection |
| ⌘A / Escape | Select all / nothing |
| ⌘X / ⌘C / ⌘V / ⌘D | Cut / copy / paste (also pictures) / duplicate |
| ⇧⌘↑ / ⇧⌘↓ | Bring to front / send to back |
| Two-finger swipe, or Space + drag | Move the canvas |
| Pinch, or ⌘ + scroll | Zoom |
| ⌘+ / ⌘- | Zoom in / out |
| ⌘0 | Reset zoom to 100% (and go back to the drawing if it is out of view) |
| ⌘9 | Show everything |
| ⌘N | New board |
| ⌘O | All boards (again or Escape: back to the drawing) |
| ⌥ Space | Show or hide Sprawl from any app |
| ⇧⌘A | Select area |
| ⌘S | Save as PNG or PDF |
| ⇧⌘C | Copy as image |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌃⌘F | Full screen |

</details>

### The global shortcut

While ⌥ Space is on, Sprawl stays ready in the background after its window is closed (⌘Q quits it).
If another app uses the same keys, choose ⇧⌥ Space or Off under Sprawl > Open From Anywhere.
It needs no special permission: Sprawl only hears about this one key combination.

## Where drawings are stored

In `~/Library/Application Support/Sprawl/Boards/`, one folder per board. Pictures are kept as files in its `Images` folder;
those you deleted are removed the next time the board is opened. Deleted boards wait in `Deleted/` next to it for 30 days,
then they move to the Trash on your Mac.

## Privacy

Sprawl collects nothing and needs no account. Your drawings never leave your Mac.

The only time Sprawl goes online is to check for a new version, at most once a day. It asks GitHub for the latest
release and sends nothing about you or your drawings: no cookies, no ID, no usage data. Like any website, GitHub sees
your IP address. To turn this off, uncheck **Sprawl > Check for Updates Automatically**. You can still check by hand
with **Sprawl > Check for Updates…**. All of this is in [Sources/Updates.swift](Sources/Updates.swift).

## Build it yourself

You need an Apple silicon Mac with macOS 26 and the Command Line Tools (`xcode-select --install`). Xcode is not needed.
Get the source with **Code > Download ZIP** on this page (or `git clone`), then run this in its folder:

```bash
./build.sh
```

This creates `build.noindex/Sprawl.app` (Spotlight skips folders ending in `.noindex`, so only your installed copy shows up there).
Drag it into your Applications folder, or copy it there:

```bash
ditto build.noindex/Sprawl.app /Applications/Sprawl.app
```

## Development

`./test.sh` builds and runs the automated checks. They run in the background without showing a window and use a temporary data folder.
`SPRAWL_BENCHMARK=<folder> build.noindex/Sprawl.app/Contents/MacOS/Sprawl` measures how smoothly the canvas moves:
in an invisible window it moves test drawings quickly back and forth by itself and writes one line per frame into that folder.
The icon and the banner are drawn by `Resources/make-artwork.swift`.
`./release.sh` packs the app as `build.noindex/Sprawl-<version>.zip` for a GitHub release.
`./screenshots.sh` makes the screenshots above with the real app code and made-up drawings in a temporary data folder.
Set `SPRAWL_DATA_DIR` to run the app itself with a separate data folder.

## License

[MIT](LICENSE). Sprawl uses no third-party code, fonts or pictures. The symbols on its buttons come with macOS.
Sprawl is an independent project and not affiliated with Apple or Microsoft.
Mac and macOS are trademarks of Apple Inc. Paint is a trademark of Microsoft Corporation and is named here only for comparison.
