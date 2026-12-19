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
- **Layer masks** — add (reveal all, hide all, from selection), paint on the mask by clicking its
  thumbnail, disable, invert, apply, delete, load as selection.
- **Adjustment layers** — any adjustment as a non-destructive layer with its own mask; double-click
  to change its settings.
- **Layer styles** — drop shadow, stroke and colour overlay (Layer ▸ Layer Style…), live and
  re-editable.
- **Editable text** — text layers keep their string, font, size and colour; double-click the
  layer or use Layer ▸ Edit Text…. Painting on a text layer rasterises it.
- **Painting** — brush (size, hardness, opacity), pencil, eraser, clone stamp, paint bucket,
  linear and radial gradients, rectangle / ellipse / line shapes, text.
- **Selections** — rectangular and elliptical marquee, lasso, magic wand; add / subtract /
  intersect with Shift and Option; feather, expand, contract, inverse; fill and stroke.
- **Edit** — snapshot undo/redo with a history panel, cut / copy / copy merged / paste through
  the system clipboard, move tool for layers or selected pixels (pixels moved off the canvas are
  kept until the layer is next edited), free transform with on-canvas handles (⌘T: drag handles
  to scale, outside to rotate, inside to move; Return applies, Esc cancels), numeric transform (⌥⌘T).
- **Image** — image size (resample), canvas size, crop tool, crop to selection, rotate, flip.
- **Adjustments** — brightness/contrast, levels, hue/saturation, color balance, threshold,
  posterize, invert, desaturate. Sliders preview live.
- **Filters** — gaussian blur, motion blur, unsharp mask, sharpen, noise, pixelate, vignette,
  emboss, find edges, sepia.
- **Files** — opens PNG, JPEG, TIFF, HEIC and other Image I/O formats; exports PNG, JPEG, TIFF;
  saves layered documents in its own `.pfun` format; opens and exports layered PSD (8-bit RGB or
  greyscale, with layers, masks, blend modes and opacity).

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
  input and exits non-zero on failure; CI runs it on macOS. `--screenshots DIR` also saves
  pictures of the window, which CI publishes as the `screenshots` artifact.
- `scripts/check-psd.py` — cross-checks PSD reading and writing against the independent
  `psd-tools` library (also run in CI).

## Limitations

- PSD: 8-bit RGB and greyscale only (no 16-bit, CMYK, PSB or ZIP-compressed layers). Export bakes
  layer styles into the pixels and merges each adjustment layer with the layers below it, because
  those have no portable PSD representation here; text is exported as pixels. Use `.pfun` to keep
  everything editable.
- Pixels moved off the canvas are kept only for the session, not saved to the file.
- No vector paths, CMYK or 16-bit editing.
