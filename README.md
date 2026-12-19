# PhotoFun

A layer-based raster image editor for macOS, written in Swift (AppKit). Personal research project.

## Build and run

Requires macOS 12 or later with Xcode or the Xcode command line tools.

```sh
scripts/build-app.sh          # builds build/PhotoFun.app
open build/PhotoFun.app
```

For a quick run without bundling: `swift run -c release PhotoFun`.

Every push also builds the app on GitHub Actions; the packaged `PhotoFun.zip` is attached to the
run as the `PhotoFun-macOS` artifact. It is ad-hoc signed, so after downloading, right-click the
app and choose Open the first time (or run `xattr -dr com.apple.quarantine PhotoFun.app`).

## Features

- **Layers** — add, duplicate, delete, reorder, rename, hide, lock, opacity, 13 blend modes,
  merge down, merge visible, flatten.
- **Painting** — brush (size, hardness, opacity), pencil, eraser, clone stamp, paint bucket,
  linear and radial gradients, rectangle / ellipse / line shapes, text.
- **Selections** — rectangular and elliptical marquee, lasso, magic wand; add / subtract /
  intersect with Shift and Option; feather, expand, contract, inverse; fill and stroke.
- **Edit** — snapshot undo/redo with a history panel, cut / copy / copy merged / paste through
  the system clipboard, move tool for layers or selected pixels, numeric transform (scale, rotate).
- **Image** — image size (resample), canvas size, crop tool, crop to selection, rotate, flip.
- **Adjustments** — brightness/contrast, levels, hue/saturation, color balance, threshold,
  posterize, invert, desaturate. Sliders preview live.
- **Filters** — gaussian blur, motion blur, unsharp mask, sharpen, noise, pixelate, vignette,
  emboss, find edges, sepia.
- **Files** — opens PNG, JPEG, TIFF, HEIC and other Image I/O formats; exports PNG, JPEG, TIFF;
  saves layered documents in its own `.pfun` format.

### Tool shortcuts

| Key | Tool | Key | Tool |
| --- | --- | --- | --- |
| V | Move | B | Brush |
| M | Rectangular marquee | N | Pencil |
| O | Elliptical marquee | E | Eraser |
| L | Lasso | S | Clone stamp (Option-click sets the source) |
| W | Magic wand | K | Paint bucket |
| C | Crop (Return applies, Esc cancels) | G | Gradient |
| I | Eyedropper | U / Y / J | Rectangle / ellipse / line |
| T | Text | H / Z | Hand / zoom |

`X` swaps foreground and background, `D` resets them, `[` and `]` change the brush size.
Pinch, or Command-scroll, zooms.

## Layout

- `Sources/PhotoFunCore` — the imaging engine. Pure Swift with no platform dependencies
  (bitmaps, masks, compositing, brushes, filters, file format), so it also builds and tests on Linux.
- `Sources/PhotoFun` — the AppKit application.
- `Tests/PhotoFunCoreTests` — engine unit tests (`swift test`).
- `PhotoFun --selftest` drives every tool and menu command against a real window without user
  input and exits non-zero on failure; CI runs it on macOS.

## Not implemented

Layer masks, adjustment layers, layer styles, editable (non-rasterised) text, vector paths,
PSD import/export, CMYK or 16-bit modes, and interactive on-canvas transform handles.
