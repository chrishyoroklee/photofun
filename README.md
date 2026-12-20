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
  merge down, merge visible (⇧⌘E, hidden layers are kept), stamp visible, flatten. Delete, with no
  selection, deletes the selected layer after asking; Undo brings it back.
- **Click to select** — with the move tool (Auto-Select ticked, the default) a click on the canvas
  selects the topmost layer under the pointer, and a drag selects and moves it in one go. Text
  responds anywhere in its box; double-click it to edit. Command-click or Command-drag keeps the
  current layer instead. The selected layer is outlined on the canvas.
- **Colours** — foreground and background squares under the tools; click one for the colour
  picker (saturation/brightness square, hue strip, H S B, R G B and a hex field that all stay in
  step). The small arrows swap the two colours (X); the small squares reset to black and white (D).
- **Clipping masks** — Layer ▸ Create Clipping Mask (⌥⌘G) clips a layer, or an adjustment layer,
  to the layer below, so it only shows (or only recolours) inside that layer's outline.
- **Layer groups** — New Group, Group Layer (⌘G), Ungroup (⇧⌘G); groups nest, collapse in the
  layers panel, and can be hidden, moved, transformed, blended, aligned or merged as one.
- **Vector shape layers** — the rectangle and ellipse tools (with “Vector Layer” ticked) and the
  pen tool make shape layers that are redrawn from their path, so they stay sharp however often
  they are scaled or rotated. Pen: click for corners, drag for curves, click the first point or
  press Return to finish, Delete removes the last point; Select ▸ From Pen Path makes a selection
  instead. Unticking “Fill” draws an outline of the chosen width instead of a filled shape.
- **Editing paths** — the Edit Path tool (A) works on the active shape layer: drag points and
  curve handles (Option bends one side only), click the outline to add a point, Option-click a
  point to switch between corner and curve, Delete removes it. Its options bar sets or removes
  the fill and the outline.
- **Placed images** — File ▸ Place… (⇧⌘P), or drag image files onto the canvas. A placed layer
  keeps its original pixels, so scaling it down and back up loses nothing.
- **Layer masks** — add (reveal all, hide all, from selection), paint on the mask by clicking its
  thumbnail, disable, invert, apply, delete, load as selection.
- **Adjustment layers** — any adjustment as a non-destructive layer with its own mask; Layer ▸ Edit
  Adjustment… changes its settings.
- **Layer styles** — drop shadow, stroke and colour overlay (Layer ▸ Layer Style…), live and
  re-editable.
- **Editable text** — the text dialog styles the selected characters (font, size, bold, italic,
  colour), so one layer can mix styles; alignment and an optional wrap width make paragraphs.
  Layer ▸ Edit Text… reopens it. Painting on a text layer rasterises it.
- **Painting** — brush (size, hardness, opacity), pencil, eraser, clone stamp, paint bucket,
  linear and radial gradients, rectangle / ellipse / line shapes, text. With a pen tablet,
  pressure controls the brush size and, optionally, how strongly it paints.
- **Retouching** — healing brush (paint over a blemish for spot healing, or Option-click a source
  first), dodge and burn, and Edit ▸ Content-Aware Fill (⇧⌫) for the selected area.
- **Guides, rulers, snapping** — rulers (⌘R) show pixel positions; drag out of a ruler, or use
  View ▸ New Guide…, to add guides; the move tool drags them, and off the canvas removes them.
  Moved layers and drawn shapes snap to guides, the canvas edges and its centre (⇧⌘; toggles).
- **Align and distribute** — Layer ▸ Align lines the layer or group up with the selection or the
  canvas; Layer ▸ Distribute spaces the layers of a group (or the top level) evenly.
- **Selections** — rectangular and elliptical marquee, lasso, magic wand, and a quick-selection
  brush (W) that grows to the object you drag over (Option subtracts); add / subtract /
  intersect with Shift and Option; feather, expand, contract, inverse; fill and stroke.
  Select ▸ Refine Edge… (⌥⌘R) smooths, feathers or shifts the edge, and its Edge Detection
  slider re-decides the pixels near the edge from the picture itself.
- **Edit** — snapshot undo/redo with a history panel, cut / copy / copy merged / paste through
  the system clipboard, move tool for layers or selected pixels (pixels moved off the canvas are
  kept until the layer is next edited), free transform with on-canvas handles (⌘T: drag handles
  to scale, outside to rotate, inside to move; Return applies, Esc cancels), numeric transform (⌥⌘T).
- **Image** — image size (resample), canvas size, crop tool, crop to selection, rotate, flip.
- **Adjustments** — curves (per channel, click to add points), brightness/contrast, levels, hue/saturation, color balance, threshold,
  posterize, invert, desaturate. Sliders preview live.
- **Filters** — gaussian blur, motion blur, unsharp mask, sharpen, noise, pixelate, vignette,
  emboss, find edges, sepia.
- **Files** — opens PNG, JPEG, TIFF, HEIC and other Image I/O formats; camera RAW files open
  through a development dialog (exposure, white balance, shadows, sharpening, noise reduction)
  using the system RAW engine; exports PNG, JPEG (with quality), TIFF, CMYK TIFF and JPEG for
  print, PDF at a chosen resolution, and SVG (shapes as paths, plain text as text, everything else
  as embedded images); the source photo's EXIF, GPS and IPTC metadata is carried into exports;
  saves layered documents in its own `.pfun` format; opens and exports layered PSD (8-bit RGB or
  greyscale, with layers, groups, masks, blend modes and opacity).
- **Autosave** — documents with unsaved changes are copied to a recovery folder every 30 seconds
  (`~/Library/Application Support/PhotoFun/Recovery`). If the app stops without quitting
  normally, the next launch offers them back. Saving or closing a document removes its copy.
- **Large photos** — layers that are not being edited are stored cropped to their content, so a
  layer holding a small object on a large canvas costs only that object's area. The engine uses all cores. On a 24-megapixel image (4 cores, release build):
  brush updates about 2 ms each, full recomposite 0.25 s, curves 0.08 s, gaussian blur 1.1 s.
  Undo history is capped by memory (a quarter of RAM, at least 1 GB), dropping the oldest steps.

### Shortcuts

Tool keys follow Photoshop. Tools that share a key are cycled with Shift and the key; the plain
key returns to the one used last.

| Key | Tool | Key | Tool |
| --- | --- | --- | --- |
| V | Move | B | Brush, pencil |
| M | Rectangular, elliptical marquee | S | Clone stamp (Option-click sets the source) |
| L | Lasso | E | Eraser |
| W | Quick selection, magic wand | G | Gradient, paint bucket |
| C | Crop (Return applies, Esc cancels) | O | Dodge, burn |
| I | Eyedropper | P | Pen |
| J | Healing brush (Option-click sets a source) | A | Edit Path |
| T | Text | U | Rectangle, ellipse, line |
| H | Hand | Z | Zoom |

- `X` swaps foreground and background, `D` resets them.
- `[` and `]` change the brush size; Shift with them changes the hardness.
- Number keys set the tool's opacity (5 is 50%, 0 is 100%), or the layer's opacity when the tool has none.
- Hold Space to drag the canvas with any tool. Pinch, or Command-scroll, zooms.
- Tab hides and shows the panels; `F` or ⌃⌘F toggles full screen.
- ⌘M curves, ⌘L levels, ⌘U hue/saturation, ⌘I invert; Minimize is ⌃⌘M.
- ⇧⌘E merge visible, ⌥⇧⌘E stamp visible, ⌥⇧⌘W export.
- ⌥] and ⌥[ select the layer above or below; ⌘] and ⌘[ move the layer.
- ⇧⌘D reselects; Command-click a layer thumbnail to select its contents.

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
- `PHOTOFUN_BENCH=1 swift test -c release --filter BenchmarkTests` times the engine on a
  24-megapixel document.

## Limitations

- Editing is 8 bits per channel in sRGB. RAW files are developed once, on opening, into that
  8-bit working image; there is no 16-bit or wide-gamut pipeline, and CMYK is an export
  conversion (generic CMYK profile), not an editing mode.
- RAW development relies on the camera support built into macOS. It could not be exercised by the
  automated tests (see below), so treat it as untested.
- Healing and content-aware fill copy texture from one best-matching nearby area and blend the
  seam. They work well on skies, skin, walls and similar; they will not reconstruct structure
  such as edges running through the filled area.
- Vector shapes have one fill colour and one outline (no gradients or boolean operations), and a
  shape is a single closed path.
- Pen pressure is read from tablet events but has only been exercised with simulated pressure
  values, not a physical tablet. Tilt is not used.
- Quick selection grows by colour similarity from what you brush; it has no knowledge of objects,
  so a subject that shares colours with its background needs several strokes and Option-drags.
- A layer that fills the canvas (a photo) still costs a full canvas of memory, as does the layer
  being edited. Layer masks are always canvas-sized.
- No smart filters, artboards, linked files, layer comps, actions or channels panel.
- PSD: 8-bit RGB and greyscale only (no 16-bit, CMYK, PSB or ZIP-compressed layers). Export bakes
  layer styles, shapes, placed images and text into pixels and merges each adjustment layer with
  the layers below it. Clipping masks are written and read as PSD clipping flags. Use `.pfun` to keep everything editable.
- SVG export falls back to a single flattened image when the document has adjustment layers,
  clipping masks or masked groups; styled, wrapped or masked layers are embedded as images rather than paths or text.
- Pixels moved off the canvas are kept only for the session, not saved to the file.
