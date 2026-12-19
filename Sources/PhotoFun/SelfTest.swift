import AppKit
import PhotoFunCore

/// Headless smoke test: builds the real window and drives every tool and command through the
/// same code paths the UI uses. Run with `PhotoFun --selftest`; exits non-zero on failure.
enum SelfTest {
    /// Saves a JPEG of a view as it would appear on screen (so the UI can be inspected from CI).
    static func screenshot(_ view: NSView?, name: String, directory: URL?) {
        guard let view = view, let directory = directory else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        var output = rep
        // Keep the file small: one pixel per point is plenty.
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        if rep.pixelsWide > width, let cg = rep.cgImage,
           let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: ImageCodec.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            if let scaled = ctx.makeImage() { output = NSBitmapImageRep(cgImage: scaled) }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = output.representation(using: .jpeg, properties: [.compressionFactor: 0.5]) {
            try? data.write(to: directory.appendingPathComponent(name + ".jpg"))
        }
    }

    static func run(appDelegate: AppDelegate, screenshotDirectory: URL? = nil) -> Int32 {
        var failures = 0
        func check(_ condition: Bool, _ what: String) {
            if condition {
                print("ok    \(what)")
            } else {
                failures += 1
                print("FAIL  \(what)")
            }
        }

        appDelegate.buildMenus()
        let controller = appDelegate.show(Document(width: 320, height: 240), title: "SelfTest", url: nil)
        controller.window?.layoutIfNeeded()
        let model = controller.model
        model.history.limit = 1000  // keep the very first state reachable for the final check
        let canvas = controller.canvas
        let red = RGBA(r: 255, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 255)

        func drag(_ tool: Tool, from a: CGPoint, to b: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
            controller.selectTool(tool)
            canvas.toolDown(at: a, modifiers: modifiers)
            for i in 1...8 {
                let t = CGFloat(i) / 8
                canvas.toolDragged(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), modifiers: modifiers)
            }
            canvas.toolUp(at: b, modifiers: modifiers)
        }
        func click(_ tool: Tool, at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
            controller.selectTool(tool)
            canvas.toolDown(at: p, modifiers: modifiers)
            canvas.toolUp(at: p, modifiers: modifiers)
        }
        func pixel(_ x: Int, _ y: Int) -> RGBA { model.composite[x, y] }

        // Every menu item must have something that responds to it.
        var orphanActions = [String]()
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let sub = item.submenu { walk(sub); continue }
                guard let action = item.action else { continue }
                let responders: [NSObject?] = [controller, appDelegate, NSApp, controller.window]
                if !responders.contains(where: { $0?.responds(to: action) ?? false }) {
                    orphanActions.append("\(item.title) -> \(action)")
                }
            }
        }
        if let main = NSApp.mainMenu { walk(main) }
        check(NSApp.mainMenu?.items.count == 9, "main menu has 9 menus")
        check(orphanActions.isEmpty, "all menu actions have a responder \(orphanActions)")

        // Painting tools.
        model.options.brushSize = 12
        model.options.hardness = 1
        model.foreground = .black
        drag(.brush, from: CGPoint(x: 20, y: 30), to: CGPoint(x: 120, y: 30))
        check(pixel(70, 30) == .black, "brush paints a continuous stroke")
        check(pixel(70, 60) == .white, "brush leaves other pixels alone")
        check(model.history.entries.count == 2 && model.isDirty, "stroke is one undo step")
        controller.performUndo(nil)
        check(pixel(70, 30) == .white, "undo restores pixels")
        controller.performRedo(nil)
        check(pixel(70, 30) == .black, "redo reapplies pixels")

        drag(.eraser, from: CGPoint(x: 60, y: 30), to: CGPoint(x: 80, y: 30))
        check(model.document.activeLayer.bitmap[70, 30].a == 0, "eraser clears to transparent")
        drag(.pencil, from: CGPoint(x: 20, y: 60), to: CGPoint(x: 120, y: 60))
        check(pixel(70, 60) == .black, "pencil draws")

        // Layers and shapes.
        controller.newLayer(nil)
        check(model.document.layers.count == 2 && model.document.activeIndex == 1, "new layer is added and active")
        model.foreground = red
        drag(.shapeEllipse, from: CGPoint(x: 150, y: 20), to: CGPoint(x: 250, y: 100))
        check(pixel(200, 60) == red, "ellipse shape fills with the foreground colour")
        check(model.document.layers[0].bitmap[200, 60] == .white, "shape went onto the new layer only")
        drag(.shapeRect, from: CGPoint(x: 10, y: 150), to: CGPoint(x: 60, y: 200))
        drag(.shapeLine, from: CGPoint(x: 10, y: 220), to: CGPoint(x: 100, y: 220))
        check(pixel(30, 170) == red && pixel(50, 220) == red, "rectangle and line shapes draw")

        // Selections.
        drag(.marqueeRect, from: CGPoint(x: 100, y: 120), to: CGPoint(x: 200, y: 200))
        check(model.document.effectiveSelection?.bounds() == IntRect(x: 100, y: 120, width: 100, height: 80), "rect marquee selects")
        check(model.selectionOutline.count == 4, "selection outline is available for marching ants")
        model.foreground = blue
        controller.fillForeground(nil)
        check(pixel(150, 160) == blue && pixel(90, 160) != blue, "fill is limited to the selection")
        drag(.marqueeEllipse, from: CGPoint(x: 180, y: 180), to: CGPoint(x: 240, y: 230), modifiers: [.shift])
        check((model.document.effectiveSelection?.bounds()?.maxX ?? 0) == 240, "shift-drag adds to the selection")
        controller.invertSelection(nil)
        check(model.document.selection?[5, 5] == 255, "inverse selection")
        controller.deselect(nil)
        check(model.document.selection == nil, "deselect")
        drag(.lasso, from: CGPoint(x: 250, y: 150), to: CGPoint(x: 300, y: 200))
        controller.selectTool(.lasso)
        canvas.toolDown(at: CGPoint(x: 250, y: 150))
        for p in [CGPoint(x: 300, y: 150), CGPoint(x: 300, y: 200), CGPoint(x: 250, y: 200)] { canvas.toolDragged(to: p) }
        canvas.toolUp(at: CGPoint(x: 250, y: 200))
        check(model.document.selection?[275, 175] == 255, "lasso selects a polygon")
        click(.wand, at: CGPoint(x: 150, y: 160))
        check(model.document.effectiveSelection?.bounds() == IntRect(x: 100, y: 120, width: 100, height: 80), "magic wand selects the blue block")
        controller.strokeSelection(width: 3)
        controller.selectAll(nil)
        check(model.document.selection?.isEmpty == false, "select all")
        controller.deselect(nil)

        // Move, bucket, gradient, eyedropper, clone.
        drag(.move, from: CGPoint(x: 150, y: 160), to: CGPoint(x: 160, y: 170))
        check(model.document.activeLayer.bitmap[205, 205] == blue, "move tool shifts the layer")
        controller.performUndo(nil)
        click(.eyedropper, at: CGPoint(x: 200, y: 60))
        check(model.foreground == red, "eyedropper picks the composite colour")
        controller.newLayer(nil)
        click(.bucket, at: CGPoint(x: 5, y: 5))
        check(model.document.activeLayer.bitmap[300, 230] == red, "paint bucket floods the empty layer")
        model.background = .white
        drag(.gradient, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 320, y: 0))
        let g0 = pixel(10, 100), g1 = pixel(310, 100)
        check(g0.g < 40 && g1.g > 215, "gradient runs from foreground to background")
        controller.deleteLayer(nil)
        click(.clone, at: CGPoint(x: 150, y: 160), modifiers: [.option])
        model.options.brushSize = 10
        click(.clone, at: CGPoint(x: 280, y: 20))
        check(model.document.activeLayer.bitmap[280, 20] == blue, "clone stamp copies from the source")

        // Text.
        model.foreground = .black
        controller.addText("PhotoFun", size: 36, at: CGPoint(x: 40, y: 100))
        check(model.document.activeLayer.name == "PhotoFun", "text becomes its own layer")
        check(model.document.activeLayer.bitmap.contentBounds() != nil, "text is rasterised")

        // Adjustments and filters through the same entry point as the menus.
        let beforeOps = model.history.entries.count
        for operation in Operations.adjustments + Operations.filters {
            model.setActiveLayer(1)
            controller.run(operation, interactive: false)
        }
        check(model.history.entries.count > beforeOps, "adjustments and filters run and are recorded")
        check(model.document.layers.allSatisfy { $0.bitmap.width == 320 && $0.bitmap.height == 240 }, "layers keep their size")

        // Layer management and transforms.
        let layerCount = model.document.layers.count
        controller.duplicateLayer(nil)
        check(model.document.layers.count == layerCount + 1, "duplicate layer")
        controller.moveLayerDown(nil)
        controller.moveLayerUp(nil)
        controller.flipLayerHorizontal(nil)
        controller.flipLayerVertical(nil)
        controller.transformLayer(scaleX: 0.5, scaleY: 0.5, degrees: 30)
        controller.mergeDown(nil)
        check(model.document.layers.count == layerCount, "merge down")
        controller.mergeVisible(nil)
        check(model.document.layers.count == layerCount + 1, "merge visible to a new layer")

        // Clipboard.
        drag(.marqueeRect, from: CGPoint(x: 100, y: 120), to: CGPoint(x: 200, y: 200))
        controller.copy(nil)
        let beforePaste = model.document.layers.count
        controller.paste(nil)
        check(model.document.layers.count == beforePaste + 1, "copy and paste through the system pasteboard")
        check(model.document.activeLayer.bitmap.contentBounds() == IntRect(x: 100, y: 120, width: 100, height: 80), "paste lands in place")

        // Files.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photofun-selftest-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let flat = model.document.flattenedBitmap()
        do {
            let native = dir.appendingPathComponent("test.pfun")
            try ImageCodec.save(model.document, to: native)
            let loaded = try ImageCodec.loadDocument(from: native)
            check(loaded.layers == model.document.layers, "native .pfun round trip keeps every layer")
            let png = dir.appendingPathComponent("test.png")
            try ImageCodec.export(flat, to: png, format: .png)
            let reloaded = try ImageCodec.loadDocument(from: png)
            var worst = 0
            let other = reloaded.layers[0].bitmap
            if other.data.count == flat.data.count {
                // Image I/O decodes premultiplied, so compare colour weighted by alpha:
                // nearly transparent pixels legitimately lose a little colour precision.
                for i in stride(from: 0, to: flat.data.count, by: 4) {
                    let a0 = Int(flat.data[i + 3]), a1 = Int(other.data[i + 3])
                    worst = max(worst, abs(a0 - a1))
                    for c in 0..<3 {
                        worst = max(worst, abs(Int(flat.data[i + c]) * a0 - Int(other.data[i + c]) * a1) / 255)
                    }
                }
            } else {
                worst = 255
            }
            check(worst <= 2, "PNG export and re-import match (max difference \(worst))")
            for format in [ExportFormat.jpeg, .tiff] {
                let url = dir.appendingPathComponent("test." + format.title.lowercased())
                try ImageCodec.export(flat, to: url, format: format)
                let back = try ImageCodec.loadDocument(from: url)
                check(back.width == 320 && back.height == 240, "\(format.title) export and re-import")
            }
        } catch {
            check(false, "file round trips threw \(error)")
        }

        // Canvas geometry.
        controller.rotateCanvasCW(nil)
        check(model.document.width == 240 && model.document.height == 320, "rotate canvas")
        controller.rotateCanvasCCW(nil)
        controller.flipCanvasHorizontal(nil)
        controller.flipCanvasVertical(nil)
        controller.rotateCanvas180(nil)
        drag(.crop, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 220, y: 170))
        check(canvas.pendingCrop == IntRect(x: 20, y: 20, width: 200, height: 150), "crop tool proposes a rectangle")
        canvas.commitPendingCrop()
        check(model.document.width == 200 && model.document.height == 150, "crop applies")
        controller.flattenImage(nil)
        check(model.document.layers.count == 1, "flatten image")

        // View.
        controller.setZoom(2)
        check(canvas.frame.size == NSSize(width: 400, height: 300), "zoom resizes the canvas view")
        click(.zoom, at: CGPoint(x: 50, y: 50), modifiers: [.option])
        check(abs(canvas.zoom - 1) < 0.001, "zoom tool zooms out with Option")
        controller.zoomToFit(nil)
        controller.zoomActual(nil)
        for tool in Tool.allCases { controller.selectTool(tool) }

        // Rendering: the view must actually draw the image.
        model.foreground = red
        controller.selectAll(nil)
        controller.fillForeground(nil)
        controller.deselect(nil)
        canvas.displayIfNeeded()
        if let rep = canvas.snapshot(), rep.pixelsWide > 0,
           let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) {
            check(color.redComponent > 0.9 && color.greenComponent < 0.15, "canvas view renders the document (\(rep.pixelsWide)×\(rep.pixelsHigh))")
        } else {
            check(false, "canvas view produced a snapshot")
        }

        // History panel jump.
        model.jumpHistory(to: 0)
        check(model.document.width == 320 && model.document.layers.count == 1, "history jump restores the first state")

        controller.window?.close()
        check(appDelegate.controllers.isEmpty, "closing the window releases the document")

        failures += Int(runLayerFeatures(appDelegate: appDelegate, screenshotDirectory: screenshotDirectory))

        print(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED (\(failures) failures)")
        return failures == 0 ? 0 : 1
    }

    /// Masks, adjustment layers, effects, editable text, free transform and PSD, on a second document.
    static func runLayerFeatures(appDelegate: AppDelegate, screenshotDirectory: URL?) -> Int32 {
        var failures: Int32 = 0
        func check(_ condition: Bool, _ what: String) {
            if condition {
                print("ok    \(what)")
            } else {
                failures += 1
                print("FAIL  \(what)")
            }
        }
        let red = RGBA(r: 255, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 255)
        let controller = appDelegate.show(Document(width: 640, height: 420), title: "Features", url: nil)
        let model = controller.model, canvas = controller.canvas
        model.history.limit = 1000
        controller.window?.setFrame(NSRect(x: 40, y: 40, width: 1100, height: 740), display: true)
        controller.window?.layoutIfNeeded()
        controller.zoomActual(nil)

        func drag(_ tool: Tool, from a: CGPoint, to b: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
            controller.selectTool(tool)
            canvas.toolDown(at: a, modifiers: modifiers)
            for i in 1...8 {
                let t = CGFloat(i) / 8
                canvas.toolDragged(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), modifiers: modifiers)
            }
            canvas.toolUp(at: b, modifiers: modifiers)
        }
        func pixel(_ x: Int, _ y: Int) -> RGBA { model.composite[x, y] }
        func difference(_ a: Bitmap, _ b: Bitmap) -> Int {
            guard a.data.count == b.data.count else { return 255 }
            var worst = 0
            for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
            return worst
        }

        // Background gradient and a shape on its own layer.
        model.foreground = blue
        model.background = .white
        drag(.gradient, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 640, y: 0))
        controller.newLayer(nil)
        model.foreground = red
        drag(.shapeEllipse, from: CGPoint(x: 200, y: 110), to: CGPoint(x: 440, y: 310))
        check(pixel(320, 210) == red, "shape layer is set up")
        let plainBackground = pixel(410, 286)

        // Layer effects.
        var style = LayerStyle()
        style.dropShadow = DropShadow()
        var stroke = StrokeStyle()
        stroke.color = .white
        stroke.size = 4
        style.stroke = stroke
        controller.setLayerStyle(style)
        check(Int(pixel(410, 286).r) < Int(plainBackground.r) - 20, "drop shadow darkens the background beside the shape")
        check(pixel(442, 210).r > 240 && pixel(442, 210).g > 240, "stroke effect outlines the shape")
        check(model.document.activeLayer.bitmap[442, 210].a == 0, "effects leave the layer's pixels alone")
        check(model.history.entries.last?.name == "Layer Style", "layer style is an undo step")

        // Layer mask, painted with the ordinary brush.
        controller.addLayerMask(nil)
        check(model.isEditingMask && model.document.activeLayer.mask != nil, "adding a mask switches painting to the mask")
        model.foreground = .black
        model.options.brushSize = 60
        model.options.hardness = 1
        model.options.opacity = 1
        drag(.brush, from: CGPoint(x: 330, y: 210), to: CGPoint(x: 450, y: 210))
        check(model.document.activeLayer.mask?[400, 210] == 0, "black paint lands on the mask")
        check(model.document.activeLayer.bitmap[400, 210] == red, "the layer's pixels are untouched")
        check(pixel(400, 210).b == 255 && pixel(400, 210).r < 250, "masked area shows the background")
        controller.toggleLayerMask(nil)
        check(pixel(400, 210) == red, "disabling the mask brings the pixels back")
        controller.toggleLayerMask(nil)
        model.foreground = .white
        drag(.brush, from: CGPoint(x: 330, y: 150), to: CGPoint(x: 340, y: 150))
        check(model.document.activeLayer.mask?[335, 150] == 255, "white paint keeps the mask open")
        model.setEditingMask(false)
        check(!model.isEditingMask, "painting switches back to the layer")

        // Adjustment layer.
        let historyBefore = model.history.entries.count
        controller.addAdjustmentLayer(.hueSaturation, values: [120, 0, 0], interactive: false)
        check(model.document.activeLayer.isAdjustment && model.document.layers.count == 3, "adjustment layer is added above")
        check(pixel(260, 210).g > 200 && pixel(260, 210).r < 60, "hue adjustment recolours the layers below")
        check(model.document.layers[1].bitmap[260, 210] == red, "adjustment is non-destructive")
        check(!model.canPaintOnActiveLayer, "adjustment layers cannot be painted on directly")
        drag(.brush, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 60, y: 20))
        check(model.history.entries.count == historyBefore + 1, "a blocked stroke records nothing")
        drag(.marqueeRect, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 320, y: 420))
        controller.addLayerMaskFromSelection(nil)
        check(model.document.selection == nil && model.document.activeLayer.mask?[100, 100] == 255, "mask from selection")
        check(pixel(380, 150) == red && pixel(260, 210).g > 200, "the adjustment only applies inside its mask")

        // Editable text.
        model.foreground = .black
        controller.addText("PhotoFun", size: 48, at: CGPoint(x: 40, y: 330))
        let textIndex = model.document.activeIndex
        let firstRender = model.document.activeLayer.bitmap
        check(model.document.activeLayer.text?.string == "PhotoFun", "text layer remembers its text")
        if var content = model.document.activeLayer.text {
            content.string = "Edited text"
            content.fontSize = 40
            controller.setText(content, layerIndex: textIndex)
        }
        check(model.document.layers.count == 4 && model.document.activeLayer.text?.string == "Edited text", "text is re-edited in place")
        check(model.document.activeLayer.name == "Edited text", "automatic layer name follows the text")
        check(model.document.activeLayer.bitmap != firstRender && model.document.activeLayer.bitmap.contentBounds() != nil, "edited text is re-rendered")

        // Move off the canvas and back without losing pixels.
        let beforeMove = model.document.activeLayer
        drag(.move, from: CGPoint(x: 100, y: 350), to: CGPoint(x: 800, y: 350))
        check(model.document.activeLayer.bitmap.contentBounds() == nil && model.document.activeLayer.offCanvas != nil,
              "moving a layer off the canvas keeps its pixels")
        check(model.document.activeLayer.text?.x == (beforeMove.text?.x ?? 0) + 700, "moved text stays editable")
        drag(.move, from: CGPoint(x: 300, y: 100), to: CGPoint(x: -400, y: 100))
        check(model.document.activeLayer.bitmap == beforeMove.bitmap, "moving it back restores every pixel")

        drag(.marqueeEllipse, from: CGPoint(x: 470, y: 40), to: CGPoint(x: 610, y: 150))
        controller.selectTool(.brush)
        controller.window?.displayIfNeeded()
        screenshot(controller.window?.contentView, name: "shot1", directory: screenshotDirectory)
        controller.deselect(nil)

        // Free transform with handles.
        model.selectLayer(1, editMask: false)
        let startBox = model.document.activeLayer.bitmap.contentBounds() ?? .zero
        check(canvas.beginFreeTransform() && canvas.isTransforming, "free transform starts")
        if let corner = canvas.transformHandlePoint(1, 1) {
            check(abs(corner.x - 440) < 1 && abs(corner.y - 310) < 1, "handles sit on the content bounds")
            canvas.toolDown(at: corner)
            canvas.toolDragged(to: CGPoint(x: corner.x + 40, y: corner.y + 30))
            canvas.toolUp(at: CGPoint(x: corner.x + 40, y: corner.y + 30))
        }
        let scaledBox = model.document.activeLayer.bitmap.contentBounds() ?? .zero
        check(abs(scaledBox.width - (startBox.width + 40)) <= 2 && abs(scaledBox.height - (startBox.height + 30)) <= 2,
              "dragging a corner handle scales (\(startBox.width)×\(startBox.height) → \(scaledBox.width)×\(scaledBox.height))")
        check(abs(scaledBox.x - startBox.x) <= 1 && abs(scaledBox.y - startBox.y) <= 1, "the opposite corner stays put")
        controller.window?.displayIfNeeded()
        screenshot(controller.window?.contentView, name: "shot2", directory: screenshotDirectory)
        canvas.commitFreeTransform()
        check(!canvas.isTransforming && model.history.entries.last?.name == "Free Transform", "Return applies the transform as one undo step")
        check(model.document.activeLayer.mask != nil && !model.document.activeLayer.style.isEmpty, "mask and effects survive a transform")

        let afterScale = model.document
        _ = canvas.beginFreeTransform()
        let inside = CGPoint(x: 300, y: 200)
        canvas.toolDown(at: inside)
        canvas.toolDragged(to: CGPoint(x: 350, y: 240))
        canvas.toolUp(at: CGPoint(x: 350, y: 240))
        check(model.document.activeLayer.bitmap != afterScale.activeLayer.bitmap, "dragging inside moves the content")
        canvas.cancelFreeTransform()
        check(model.document == afterScale, "Esc cancels a transform completely")

        _ = canvas.beginFreeTransform()
        let centre = CGPoint(x: CGFloat(scaledBox.x) + CGFloat(scaledBox.width) / 2, y: CGFloat(scaledBox.y) + CGFloat(scaledBox.height) / 2)
        canvas.toolDown(at: CGPoint(x: centre.x + 600, y: centre.y))
        canvas.toolDragged(to: CGPoint(x: centre.x, y: centre.y + 600))
        canvas.toolUp(at: CGPoint(x: centre.x, y: centre.y + 600))
        let rotatedBox = model.document.activeLayer.bitmap.contentBounds() ?? .zero
        check(abs(rotatedBox.width - scaledBox.height) <= 3 && abs(rotatedBox.height - scaledBox.width) <= 3,
              "dragging outside rotates (90° swaps width and height)")
        controller.newLayer(nil)  // any other command applies the pending transform first
        check(!canvas.isTransforming && model.history.entries.contains { $0.name == "Free Transform" }, "other commands apply a pending transform")
        controller.performUndo(nil)
        controller.performUndo(nil)
        check(model.document == afterScale, "undo steps back through the transform")

        // Rasterise and the remaining mask commands.
        let look = model.document.flattenedBitmap()
        controller.rasterizeLayer(nil)
        check(model.document.activeLayer.mask == nil && model.document.activeLayer.style.isEmpty, "rasterize bakes mask and effects")
        check(difference(model.document.flattenedBitmap(), look) <= 2, "rasterizing does not change the picture")
        controller.performUndo(nil)
        controller.applyLayerMask(nil)
        check(model.document.activeLayer.mask == nil && model.document.activeLayer.bitmap[400, 210].a == 0, "apply mask bakes it into transparency")
        controller.performUndo(nil)

        // Files: native format keeps everything; PSD keeps the picture and is readable by Image I/O.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photofun-features-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let flat = model.document.flattenedBitmap()
        do {
            let native = dir.appendingPathComponent("features.pfun")
            try ImageCodec.save(model.document, to: native)
            let loaded = try ImageCodec.loadDocument(from: native)
            check(loaded.layers.count == 4 && loaded.flattenedBitmap() == flat, "native format keeps masks, effects, adjustments and text")
            check(loaded.layers[3].text?.string == "Edited text" && loaded.layers[2].isAdjustment && !loaded.layers[1].style.isEmpty,
                  "native format keeps the layers editable")

            let psd = dir.appendingPathComponent("features.psd")
            try ImageCodec.export(model.document, to: psd, format: .psd)
            let reopened = try ImageCodec.loadDocument(from: psd)
            check(reopened.layers.count == 2, "PSD export writes layers (\(reopened.layers.map { $0.name }))")
            let psdDifference = difference(reopened.flattenedBitmap(), flat)
            check(psdDifference <= 3, "PSD round trip reproduces the picture (max difference \(psdDifference))")
            if let viaImageIO = ImageCodec.loadImage(from: psd) {
                let d = difference(viaImageIO, flat)
                check(d <= 3, "Apple's Image I/O reads the exported PSD identically (max difference \(d))")
            } else {
                check(false, "Apple's Image I/O can open the exported PSD")
            }
        } catch {
            check(false, "file round trips threw \(error)")
        }

        // The layer style editor's controls, rendered offscreen for inspection.
        let dialog = LayerStyleDialog(style: model.document.layers[1].style, defaultColor: red) { _ in }
        let dialogView = dialog.makeView()
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: dialogView.frame.width + 40, height: dialogView.frame.height + 40),
                            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        dialogView.setFrameOrigin(NSPoint(x: 20, y: 20))
        host.contentView?.addSubview(dialogView)
        host.orderFront(nil)
        check(dialog.style == model.document.layers[1].style, "style editor round-trips the layer's style")
        screenshot(host.contentView, name: "shot3", directory: screenshotDirectory)
        host.close()

        controller.window?.close()
        return failures
    }
}
