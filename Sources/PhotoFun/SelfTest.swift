import AppKit
import CoreImage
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
        // These checks move the layer they made active; click-to-select has its own checks.
        controller.model.options.autoSelect = false
        controller.window?.layoutIfNeeded()
        let model = controller.model
        model.history.limit = 1000  // keep the very first state reachable for the final check
        model.options.shapeAsLayer = false  // this run checks pixel shapes; vector layers are covered later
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
        failures += Int(runProFeatures(appDelegate: appDelegate, screenshotDirectory: screenshotDirectory))
        failures += Int(runStudioFeatures(appDelegate: appDelegate, screenshotDirectory: screenshotDirectory))
        failures += Int(runPickingFeatures(appDelegate: appDelegate, screenshotDirectory: screenshotDirectory))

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
        // These checks move the layer they made active; click-to-select has its own checks.
        controller.model.options.autoSelect = false
        let model = controller.model, canvas = controller.canvas
        model.history.limit = 1000
        model.options.shapeAsLayer = false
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

    /// A tiny linear DNG (16-bit RGB), to exercise the RAW development path without a camera file.
    static func syntheticDNG(width: Int, height: Int) -> Data {
        var data = Data()
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255)] }
        func u32(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8((v >> 24) & 255)] }
        var pixels = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                let level = 6000 + (x * 40000) / max(1, width - 1)
                pixels += u16(level) + u16(y < height / 2 ? level : level / 2) + u16(level / 2)
            }
        }
        // Entries: (tag, type, count, inline value bytes or external payload).
        var entries = [(tag: Int, type: Int, count: Int, payload: [UInt8])]()
        func short(_ tag: Int, _ values: [Int]) { entries.append((tag, 3, values.count, values.flatMap(u16))) }
        func long(_ tag: Int, _ values: [Int]) { entries.append((tag, 4, values.count, values.flatMap(u32))) }
        func ascii(_ tag: Int, _ text: String) { let b = Array(text.utf8) + [0]; entries.append((tag, 2, b.count, b)) }
        func bytes(_ tag: Int, _ values: [UInt8]) { entries.append((tag, 1, values.count, values)) }
        func rational(_ tag: Int, signed: Bool, _ values: [(Int, Int)]) {
            entries.append((tag, signed ? 10 : 5, values.count, values.flatMap { u32($0.0 & 0xFFFF_FFFF) + u32($0.1) }))
        }
        long(254, [0]); long(256, [width]); long(257, [height]); short(258, [16, 16, 16]); short(259, [1])
        short(262, [34892]); ascii(271, "PhotoFun"); ascii(272, "SelfTest")
        long(273, [0])  // strip offset, patched below
        short(274, [1]); short(277, [3]); long(278, [height]); long(279, [pixels.count]); short(284, [1])
        bytes(50706, [1, 4, 0, 0]); bytes(50707, [1, 1, 0, 0]); ascii(50708, "PhotoFun SelfTest")
        short(50717, [65535])
        rational(50721, signed: true, [(32406, 10000), (-15372, 10000), (-4986, 10000), (-9689, 10000), (18758, 10000),
                                       (415, 10000), (557, 10000), (-2040, 10000), (10570, 10000)])
        rational(50728, signed: false, [(1, 1), (1, 1), (1, 1)])
        short(50778, [21])

        let ifdOffset = 8
        var extraOffset = ifdOffset + 2 + entries.count * 12 + 4
        var extra = [UInt8]()
        var ifd = u16(entries.count)
        var stripSlot = 0
        for e in entries {
            ifd += u16(e.tag) + u16(e.type) + u32(e.count)
            if e.tag == 273 { stripSlot = ifdOffset + ifd.count }
            if e.payload.count <= 4 {
                ifd += e.payload + [UInt8](repeating: 0, count: 4 - e.payload.count)
            } else {
                ifd += u32(extraOffset + extra.count)
                extra += e.payload
                if extra.count % 2 == 1 { extra.append(0) }
            }
        }
        ifd += u32(0)
        extraOffset += extra.count
        data.append(contentsOf: [0x49, 0x49, 42, 0] + u32(ifdOffset))
        data.append(contentsOf: ifd)
        data.append(contentsOf: extra)
        let stripOffset = data.count
        data.append(contentsOf: pixels)
        data.replaceSubrange(stripSlot..<stripSlot + 4, with: u32(stripOffset))
        return data
    }

    /// Curves, retouching, vector layers, groups, placed images, guides, alignment, rich text and
    /// the print/vector export formats, on a third document.
    static func runProFeatures(appDelegate: AppDelegate, screenshotDirectory: URL?) -> Int32 {
        var failures: Int32 = 0
        func check(_ condition: Bool, _ what: String) {
            if condition {
                print("ok    \(what)")
            } else {
                failures += 1
                print("FAIL  \(what)")
            }
        }
        let red = RGBA(r: 255, g: 0, b: 0), grey = RGBA(r: 128, g: 128, b: 128)
        let controller = appDelegate.show(Document(width: 640, height: 420), title: "Pro", url: nil)
        // These checks move the layer they made active; click-to-select has its own checks.
        controller.model.options.autoSelect = false
        let model = controller.model, canvas = controller.canvas
        model.history.limit = 1000
        controller.window?.setFrame(NSRect(x: 40, y: 40, width: 1200, height: 780), display: true)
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
        func click(_ tool: Tool, at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
            controller.selectTool(tool)
            canvas.toolDown(at: p, modifiers: modifiers)
            canvas.toolUp(at: p, modifiers: modifiers)
        }
        func pixel(_ x: Int, _ y: Int) -> RGBA { model.composite[x, y] }
        func difference(_ a: Bitmap, _ b: Bitmap) -> Int {
            guard a.data.count == b.data.count else { return 255 }
            var worst = 0
            for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
            return worst
        }
        func nearGrey(_ p: RGBA, _ tolerance: Int = 14) -> Bool {
            abs(Int(p.r) - 128) <= tolerance && abs(Int(p.g) - 128) <= tolerance && abs(Int(p.b) - 128) <= tolerance
        }
        func lastStep() -> String { model.history.entries.last?.name ?? "" }

        // Curves: destructive, as an adjustment layer, and the editor's point handling.
        model.foreground = .black
        model.background = .white
        drag(.gradient, from: CGPoint(x: 0, y: 200), to: CGPoint(x: 640, y: 200), modifiers: .shift)
        let midtone = Int(pixel(320, 200).r)
        let lift = [[CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 200), CurvePoint(x: 255, y: 255)]]
        controller.applyCurves(lift)
        check(Int(pixel(320, 200).r) > midtone + 40 && pixel(2, 200).r < 12 && pixel(637, 200).r > 243,
              "curves lift the midtones and keep black and white (\(midtone) → \(pixel(320, 200).r))")
        check(lastStep() == "Curves", "curves is one undo step")
        controller.performUndo(nil)
        check(Int(pixel(320, 200).r) == midtone, "undo restores the tones")
        controller.addAdjustmentLayer(.curves, values: Adjustment.curves(channels: lift).values, interactive: false)
        check(model.document.activeLayer.adjustment?.kind == .curves && Int(pixel(320, 200).r) > midtone + 40,
              "curves adjustment layer applies non-destructively")
        check(model.document.activeLayer.adjustment?.curveChannels.first?.count == 3
              && Int(model.document.layers[0].bitmap[320, 200].r) == midtone, "curve points are kept for re-editing")
        let editor = CurveEditorView(channels: [])
        editor.setPoint(CurvePoint(x: 128, y: 200))
        editor.channel = 1
        editor.setPoint(CurvePoint(x: 64, y: 40))
        editor.setPoint(CurvePoint(x: 64, y: 50))
        check(editor.result[0].count == 3 && editor.result[1].count == 3 && editor.result[1][1].y == 50 && editor.result[2].isEmpty,
              "curve editor adds and moves points per channel")
        controller.performUndo(nil)
        controller.performUndo(nil)

        // A flat grey canvas for the retouching tools.
        model.options.shapeAsLayer = false
        model.foreground = grey
        drag(.shapeRect, from: CGPoint(x: -10, y: -10), to: CGPoint(x: 650, y: 430))
        check(pixel(5, 5) == grey && pixel(630, 410) == grey, "canvas filled with grey")

        // Dodge and burn.
        model.options.brushSize = 30
        model.options.hardness = 0.5
        model.options.exposure = 0.5
        drag(.dodge, from: CGPoint(x: 250, y: 50), to: CGPoint(x: 350, y: 50))
        check(pixel(300, 50).r > 138 && pixel(300, 75) == grey, "dodge lightens under the brush (128 → \(pixel(300, 50).r))")
        check(lastStep() == Tool.dodge.title, "dodge is one undo step")
        drag(.burn, from: CGPoint(x: 250, y: 100), to: CGPoint(x: 350, y: 100))
        check(pixel(300, 100).r < 118, "burn darkens under the brush (128 → \(pixel(300, 100).r))")

        // Spot healing, healing from a chosen source, content-aware fill.
        model.options.hardness = 1
        model.options.brushSize = 12
        model.foreground = .black
        click(.brush, at: CGPoint(x: 300, y: 200))
        check(pixel(300, 200) == .black, "blemish painted")
        model.options.brushSize = 30
        drag(.heal, from: CGPoint(x: 297, y: 200), to: CGPoint(x: 303, y: 200))
        check(nearGrey(pixel(300, 200)) && nearGrey(pixel(296, 203)), "spot healing removes the blemish (\(pixel(300, 200).r))")
        check(lastStep() == Tool.heal.title, "healing is one undo step")
        model.options.brushSize = 12
        click(.brush, at: CGPoint(x: 500, y: 300))
        model.options.brushSize = 30
        click(.heal, at: CGPoint(x: 400, y: 300), modifiers: .option)
        drag(.heal, from: CGPoint(x: 497, y: 300), to: CGPoint(x: 503, y: 300))
        check(nearGrey(pixel(500, 300)), "healing from an Option-clicked source removes the blemish (\(pixel(500, 300).r))")
        model.options.brushSize = 20
        click(.brush, at: CGPoint(x: 150, y: 300))
        check(pixel(150, 300) == .black, "second blemish painted")
        drag(.marqueeRect, from: CGPoint(x: 132, y: 282), to: CGPoint(x: 168, y: 318))
        controller.contentAwareFill(nil)
        check(nearGrey(pixel(150, 300)) && nearGrey(pixel(142, 308)), "content-aware fill replaces the selection (\(pixel(150, 300).r))")
        check(lastStep() == "Content-Aware Fill", "content-aware fill is one undo step")
        controller.deselect(nil)

        // Vector shape layers stay sharp when transformed.
        model.options.shapeAsLayer = true
        model.options.opacity = 1
        model.foreground = red
        drag(.shapeEllipse, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 180))
        check(model.document.layers.count == 2 && model.document.activeLayer.shape != nil && pixel(150, 140) == red,
              "ellipse tool makes a vector shape layer")
        check(model.document.layers[0].bitmap[150, 140] == grey, "the shape did not touch the layer below")
        controller.transformLayer(scaleX: 2, scaleY: 2, degrees: 0)
        let crisp = ShapeContent.ellipse(x0: 50, y0: 60, x1: 250, y1: 220, fill: red).rasterized(width: 640, height: 420)
        let shapeError = difference(model.document.activeLayer.bitmap, crisp)
        check(model.document.activeLayer.shape != nil && shapeError <= 2,
              "a scaled shape is redrawn from its path, not resampled (max difference \(shapeError))")

        // Pen tool: path to shape layer, and path to selection.
        controller.selectTool(.pen)
        for p in [CGPoint(x: 400, y: 60), CGPoint(x: 480, y: 60), CGPoint(x: 440, y: 130)] {
            canvas.toolDown(at: p)
            canvas.toolUp(at: p)
        }
        check(canvas.penAnchors.count == 3, "pen tool collects anchors")
        canvas.finishPenPath()
        check(model.document.layers.count == 3 && model.document.activeLayer.shape?.anchors.count == 3 && pixel(440, 80) == red,
              "pen path becomes a shape layer")
        check(lastStep() == "Pen Shape" && canvas.penAnchors.isEmpty, "pen shape is one undo step")
        controller.selectTool(.pen)
        canvas.toolDown(at: CGPoint(x: 520, y: 40))
        canvas.toolDragged(to: CGPoint(x: 540, y: 40))
        canvas.toolUp(at: CGPoint(x: 540, y: 40))
        for p in [CGPoint(x: 600, y: 40), CGPoint(x: 560, y: 110)] {
            canvas.toolDown(at: p)
            canvas.toolUp(at: p)
        }
        controller.pathToSelection(nil)
        check(model.document.selection?[560, 60] == 255 && model.document.selection?[530, 100] == 0 && model.document.layers.count == 3,
              "pen path becomes a selection")
        controller.deselect(nil)

        // Groups.
        controller.groupLayers(nil)
        let groupIndex = model.document.layers.firstIndex { $0.isGroup } ?? -1
        check(model.document.layers.count == 4 && groupIndex == 3
              && model.document.layers[2].parentID == model.document.layers[3].id, "Group Layer wraps the layer in a group")
        if groupIndex >= 0 {
            model.selectLayer(groupIndex, editMask: false)
            check(!model.canPaintOnActiveLayer, "groups cannot be painted on directly")
            model.perform("Hide Group") { $0.layers[groupIndex].visible = false }
            check(pixel(440, 80) != red, "hiding a group hides its members")
            controller.performUndo(nil)
            check(pixel(440, 80) == red, "undo shows the group again")
            drag(.move, from: CGPoint(x: 440, y: 80), to: CGPoint(x: 440, y: 180))
            check(pixel(440, 180) == red && pixel(440, 75) != red && model.document.layers[2].shape != nil,
                  "moving a group moves its members and keeps them vector")
            let rowsBefore = controller.layersPanel.rows.count
            controller.toggleGroupCollapsed(at: groupIndex)
            check(rowsBefore == 4 && controller.layersPanel.rows.count == 3, "collapsing a group hides its rows in the layers panel")
            controller.toggleGroupCollapsed(at: groupIndex)
            let grouped = model.document
            controller.ungroupLayers(nil)
            check(model.document.layers.count == 3 && !model.document.layers.contains { $0.isGroup || $0.parentID != nil },
                  "Ungroup releases the members")
            controller.performUndo(nil)
            check(model.document == grouped, "undo restores the group")
            model.selectLayer(groupIndex, editMask: false)
            let beforeMerge = model.document.flattenedBitmap()
            controller.mergeDown(nil)
            check(model.document.layers.count == 3 && !model.document.layers.contains { $0.isGroup }
                  && difference(model.document.flattenedBitmap(), beforeMerge) <= 1, "merging a group keeps the picture")
            controller.performUndo(nil)
        }

        // Placed images keep their source, so scaling down and back up loses nothing.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photofun-pro-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var checker = Bitmap(width: 200, height: 120, fill: .white)
        for y in 0..<120 {
            for x in 0..<200 where (x / 10 + y / 10) % 2 == 0 { checker[x, y] = RGBA(r: 20, g: 90, b: 200) }
        }
        let checkerURL = dir.appendingPathComponent("checker.png")
        try? ImageCodec.export(checker, to: checkerURL, format: .png)
        check(canvas.registeredDraggedTypes.contains(.fileURL), "the canvas accepts dropped files")
        model.selectLayer(model.document.layers.count - 1, editMask: false)
        controller.placeFiles([checkerURL], at: CGPoint(x: 320, y: 300))
        let placedBox = model.document.contentBounds(at: model.document.activeIndex)
        check(model.document.activeLayer.smart?.source == checker && model.document.activeLayer.name == "checker",
              "a dropped file becomes a placed layer that keeps its original pixels")
        check(placedBox == IntRect(x: 220, y: 240, width: 200, height: 120), "it lands where it was dropped (\(String(describing: placedBox)))")
        check(canvas.isTransforming, "placing starts a free transform")
        canvas.cancelFreeTransform()
        check(model.document.activeLayer.smart != nil, "cancelling the transform keeps the placed layer")
        let placedPixels = model.document.activeLayer.bitmap
        controller.transformLayer(scaleX: 0.25, scaleY: 0.25, degrees: 0)
        let small = model.document.contentBounds(at: model.document.activeIndex)
        check(small?.width == 50 && small?.height == 30, "placed layer scales down")
        controller.transformLayer(scaleX: 4, scaleY: 4, degrees: 0)
        let regrown = difference(model.document.activeLayer.bitmap, placedPixels)
        check(regrown <= 2, "scaling a placed layer back up restores every pixel (max difference \(regrown))")

        // Guides, snapping, rulers.
        controller.addGuide(vertical: true, position: 100)
        controller.addGuide(vertical: false, position: 210)
        check(model.document.guides.count == 2 && model.options.showGuides, "guides are added")
        model.options.snap = true
        drag(.move, from: CGPoint(x: 320, y: 300), to: CGPoint(x: 203, y: 300))
        check(model.document.contentBounds(at: model.document.activeIndex)?.x == 100,
              "a moved layer snaps to a guide (left edge at \(model.document.contentBounds(at: model.document.activeIndex)?.x ?? -1))")
        model.options.snap = false
        drag(.move, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 203, y: 300))
        check(model.document.contentBounds(at: model.document.activeIndex)?.x == 103, "with snapping off it moves freely")
        model.options.snap = true
        controller.setRulersVisible(false)
        check(!controller.rulersVisible, "rulers hide")
        controller.setRulersVisible(true)
        check(controller.rulersVisible, "rulers show")

        // Align and distribute.
        controller.align(.left)
        check(model.document.contentBounds(at: model.document.activeIndex)?.x == 0, "align left edges to the canvas")
        controller.align(.verticalCenter)
        let aligned = model.document.contentBounds(at: model.document.activeIndex) ?? .zero
        check(aligned.y + aligned.height / 2 == 210, "align vertical centres to the canvas")
        controller.align(.right)
        check(model.document.contentBounds(at: model.document.activeIndex)?.maxX == 640, "align right edges to the canvas")
        controller.distribute(horizontally: true)
        let doc = model.document
        let centres = doc.siblings(of: doc.activeIndex).compactMap { i -> Double? in
            guard !doc.layers[i].locked, let b = doc.contentBounds(at: i), b != doc.bounds else { return nil }
            return Double(b.x) + Double(b.width) / 2
        }.sorted()
        var even = centres.count >= 3
        if centres.count >= 3 {
            let step = (centres[centres.count - 1] - centres[0]) / Double(centres.count - 1)
            for i in 1..<centres.count where abs(centres[i] - centres[i - 1] - step) > 1.5 { even = false }
        }
        check(even && lastStep() == "Distribute Horizontally", "distribute spaces the layers evenly (\(centres))")
        check(doc.contentBounds(at: 0) == doc.bounds, "distribute leaves the background where it is")

        // Rich text: mixed colours, wrapping, alignment.
        let rich = NSMutableAttributedString(string: "Red ", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)])
        rich.append(NSAttributedString(string: "Blue", attributes: [
            .font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)]))
        var richText = TextContent(string: rich.string, fontSize: 40, color: red, x: 30, y: 340)
        richText.rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])
        controller.setText(richText, layerIndex: nil)
        var redPixels = 0, bluePixels = 0
        let richBitmap = model.document.activeLayer.bitmap
        for y in 330..<420 {
            for x in 0..<400 {
                let p = richBitmap[x, y]
                if p.a > 200 && p.r > 200 && p.b < 60 { redPixels += 1 }
                if p.a > 200 && p.b > 200 && p.r < 60 { bluePixels += 1 }
            }
        }
        check(redPixels > 50 && bluePixels > 50 && model.document.activeLayer.text?.rtf != nil,
              "one text layer mixes styles (\(redPixels) red, \(bluePixels) blue pixels)")
        let richIndex = model.document.activeIndex

        model.foreground = .black
        var wrapped = TextContent(string: "wrap wrap wrap wrap wrap wrap", fontSize: 24, color: .black, x: 250, y: 240)
        controller.setText(wrapped, layerIndex: nil)
        let oneLine = model.document.contentBounds(at: model.document.activeIndex) ?? .zero
        wrapped.boxWidth = 150
        controller.setText(wrapped, layerIndex: model.document.activeIndex)
        let boxed = model.document.contentBounds(at: model.document.activeIndex) ?? .zero
        check(oneLine.width > 200 && boxed.width <= 152 && boxed.height > oneLine.height * 2,
              "text wraps to its box width (\(oneLine.width)×\(oneLine.height) → \(boxed.width)×\(boxed.height))")
        wrapped.string = "Hi"
        wrapped.boxWidth = 180
        wrapped.alignment = 2
        controller.setText(wrapped, layerIndex: model.document.activeIndex)
        let rightAligned = model.document.contentBounds(at: model.document.activeIndex) ?? .zero
        check(rightAligned.x > 250 + 120 && rightAligned.maxX <= 250 + 182, "right-aligned text sits at the right of its box (x \(rightAligned.x))")
        controller.performUndo(nil)

        // The text dialog's styling controls.
        let textDialog = TextDialog(existing: nil, defaultSize: 36, color: red)
        let textDialogView = textDialog.makeView()
        textDialog.textView.insertText("Hello World", replacementRange: NSRange(location: 0, length: 0))
        check(textDialog.content()?.string == "Hello World" && textDialog.content()?.rtf == nil, "uniform text stays plain")
        textDialog.textView.setSelectedRange(NSRange(location: 0, length: 5))
        textDialog.setColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        textDialog.toggleTrait(.boldFontMask)
        let styled = textDialog.content()
        check(styled?.rtf != nil && styled?.string == "Hello World", "styling part of the text makes it rich text")
        if let styled = styled {
            let attributed = ImageCodec.attributedString(for: styled)
            let first = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            let later = attributed.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? NSColor
            let firstBlue = first?.usingColorSpace(.sRGB)?.blueComponent ?? 0, laterRed = later?.usingColorSpace(.sRGB)?.redComponent ?? 0
            check(firstBlue > 0.9 && laterRed > 0.9, "the styled ranges survive being stored")
        }

        // Screenshot of the window: two-column tools, rulers, guides, groups, vector and placed layers.
        model.selectLayer(richIndex, editMask: false)
        controller.selectTool(.move)
        controller.window?.displayIfNeeded()
        screenshot(controller.window?.contentView, name: "shot4", directory: screenshotDirectory)

        // Files.
        let flat = model.document.flattenedBitmap()
        do {
            let native = dir.appendingPathComponent("pro.pfun")
            try ImageCodec.save(model.document, to: native)
            let loaded = try ImageCodec.loadDocument(from: native)
            check(loaded.flattenedBitmap() == flat && loaded.guides == model.document.guides, "native format keeps the picture and guides")
            check(loaded.layers.count == model.document.layers.count
                  && loaded.layers.filter { $0.shape != nil }.count == 2
                  && loaded.layers.contains { $0.smart?.source == checker }
                  && loaded.layers.contains { $0.isGroup }
                  && loaded.layers.contains { $0.text?.rtf != nil },
                  "native format keeps groups, shapes, placed images and rich text editable")

            let psd = dir.appendingPathComponent("pro.psd")
            try ImageCodec.export(model.document, to: psd, format: .psd)
            let reopened = try ImageCodec.loadDocument(from: psd)
            let psdDifference = difference(reopened.flattenedBitmap(), flat)
            check(reopened.layers.contains { $0.isGroup } && psdDifference <= 3,
                  "PSD keeps the group and the picture (max difference \(psdDifference))")

            for format in [ExportFormat.tiffCMYK, .jpegCMYK] {
                let url = dir.appendingPathComponent(format == .tiffCMYK ? "print.tif" : "print.jpg")
                try ImageCodec.export(model.document, to: url, format: format, dpi: 300)
                let source = CGImageSourceCreateWithURL(url as CFURL, nil)
                let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                check(image?.colorSpace?.model == .cmyk && image?.width == 640 && image?.height == 420,
                      "\(format.title) export is a CMYK file")
                if let back = ImageCodec.loadImage(from: url) {
                    let p = back[150, 140]
                    check(p.r > 180 && p.g < 110 && p.b < 110, "\(format.title) reads back with the right colours (\(p.r),\(p.g),\(p.b))")
                } else {
                    check(false, "\(format.title) can be read back")
                }
            }

            let pdf = dir.appendingPathComponent("pro.pdf")
            try ImageCodec.export(model.document, to: pdf, format: .pdf, dpi: 144)
            let pdfDocument = CGPDFDocument(pdf as CFURL)
            let box = pdfDocument?.page(at: 1)?.getBoxRect(.mediaBox) ?? .zero
            check(pdfDocument?.numberOfPages == 1 && abs(box.width - 320) < 0.5 && abs(box.height - 210) < 0.5,
                  "PDF export has one page at the physical size (\(box.width)×\(box.height) pt at 144 dpi)")

            let svg = dir.appendingPathComponent("pro.svg")
            try ImageCodec.export(model.document, to: svg, format: .svg)
            let svgText = (try? String(contentsOf: svg, encoding: .utf8)) ?? ""
            let parsed = try? XMLDocument(contentsOf: svg, options: [])
            check(parsed?.rootElement()?.name == "svg" && svgText.contains("<path") && svgText.contains("<image"),
                  "SVG export is valid XML with vector paths and embedded images (\(svgText.count) characters)")
            if let image = NSImage(contentsOf: svg), let rendered = ImageCodec.bitmap(from: image) {
                check(rendered.width > 0, "macOS can render the exported SVG (\(rendered.width)×\(rendered.height))")
            } else {
                print("skip  macOS could not render the exported SVG on this system")
            }

            // Metadata from the source photo is carried into exports.
            model.imageProperties = [
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "PhotoFun 50mm", kCGImagePropertyExifISOSpeedRatings: [400]] as [CFString: Any],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Self Test", kCGImagePropertyTIFFModel: "TestCam"] as [CFString: Any],
            ]
            let photo = dir.appendingPathComponent("meta.jpg")
            check(controller.export(to: photo, format: .jpeg, quality: 0.9), "export through the window controller")
            let carried = ImageCodec.imageProperties(of: photo)
            let exif = carried?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = carried?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            check(exif?[kCGImagePropertyExifLensModel] as? String == "PhotoFun 50mm" && tiff?[kCGImagePropertyTIFFArtist] as? String == "Self Test"
                  && tiff?[kCGImagePropertyTIFFModel] as? String == "TestCam", "EXIF and TIFF metadata survive export")
            check((exif?[kCGImagePropertyExifPixelXDimension] as? Int) == 640, "exported EXIF records the new pixel size")
        } catch {
            check(false, "pro file round trips threw \(error)")
        }

        // RAW development (best effort: a synthetic linear DNG; real camera files are not available here).
        check(ImageCodec.isRAW(URL(fileURLWithPath: "/tmp/a.dng")) && ImageCodec.isRAW(URL(fileURLWithPath: "/tmp/a.CR2"))
              && !ImageCodec.isRAW(checkerURL), "RAW files are recognised by type")
        // A Bayer DNG made by scripts/make-dng.py when available, otherwise a hand-written linear one.
        var dng = dir.appendingPathComponent("synthetic.dng")
        try? syntheticDNG(width: 64, height: 48).write(to: dng)
        if let sample = ProcessInfo.processInfo.environment["PHOTOFUN_RAW_SAMPLE"], FileManager.default.fileExists(atPath: sample) {
            dng = URL(fileURLWithPath: sample)
        }
        check(ImageCodec.canDevelopRAW(dng) == (ImageCodec.developRAW(dng, maxSide: 64) != nil),
              "RAW support is detected before the development dialog is offered")
        if let developed = ImageCodec.developRAW(dng) {
            let w = developed.width, h = developed.height
            let left = developed[w / 10, h / 4], right = developed[w * 9 / 10, h / 4]
            check(w >= 48 && h >= 32 && Int(right.r) > Int(left.r) + 40,
                  "a DNG is developed through the RAW pipeline (\(w)×\(h), \(left.r) → \(right.r))")
            var brighter = RawSettings()
            brighter.exposure = 1
            if let pushed = ImageCodec.developRAW(dng, settings: brighter) {
                check(Int(pushed[w / 3, h / 4].r) > Int(developed[w / 3, h / 4].r) + 10, "RAW exposure setting changes the development")
            } else {
                check(false, "RAW development with settings")
            }
            if let preview = ImageCodec.developRAW(dng, maxSide: 64) {
                check(max(preview.width, preview.height) <= 70, "RAW preview is developed at reduced size (\(preview.width)×\(preview.height))")
            } else {
                check(false, "RAW preview development")
            }
            check(ImageCodec.rawWhiteBalance(dng) != nil, "RAW white balance is readable")
            let rawDialog = RawDialog(url: dng)
            check(rawDialog.makeView().frame.width > 0, "RAW dialog builds")
            print("ok    RAW sample used: \(dng.lastPathComponent)")
        } else {
            // Say which stage gave up, so the cause is visible from the log.
            var stage = "sample exists: \(FileManager.default.fileExists(atPath: dng.path)) (\(dng.lastPathComponent))"
            if let filter = CIRAWFilter(imageURL: dng) {
                stage += ", filter ok, native size \(filter.nativeSize)"
                if let output = filter.outputImage {
                    stage += ", output extent \(output.extent)"
                    let made = CIContext().createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: ImageCodec.sRGB)
                    stage += made == nil ? ", render failed" : ", render ok"
                } else {
                    stage += ", no output image"
                }
            } else {
                stage += ", CIRAWFilter refused the file"
            }
            let viaImageIO = ImageCodec.loadImage(from: dng)
            stage += ", Image I/O decode: \(viaImageIO.map { "\($0.width)×\($0.height)" } ?? "failed")"
            print("skip  RAW development untested — \(stage)")
        }

        // Dialog views, rendered offscreen for inspection.
        let curvesDialog = CurvesDialog(channels: [[CurvePoint(x: 0, y: 0), CurvePoint(x: 80, y: 50), CurvePoint(x: 170, y: 210),
                                                    CurvePoint(x: 255, y: 255)]]) { _ in }
        let curvesView = curvesDialog.makeView()
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: curvesView.frame.width + textDialogView.frame.width + 60,
                                                height: max(curvesView.frame.height, textDialogView.frame.height) + 40),
                            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        curvesView.setFrameOrigin(NSPoint(x: 20, y: 20))
        textDialogView.setFrameOrigin(NSPoint(x: curvesView.frame.width + 40, y: 20))
        host.contentView?.addSubview(curvesView)
        host.contentView?.addSubview(textDialogView)
        host.orderFront(nil)
        screenshot(host.contentView, name: "shot5", directory: screenshotDirectory)
        host.close()

        controller.clearGuides(nil)
        check(model.document.guides.isEmpty, "guides are cleared")
        controller.performUndo(nil)
        check(model.document.guides.count == 2, "clearing guides can be undone")

        controller.window?.close()
        return failures
    }

    /// Packed layer storage, clipping masks, shape strokes and path editing, pen pressure,
    /// quick selection, edge refinement and crash recovery, on a fourth document.
    static func runStudioFeatures(appDelegate: AppDelegate, screenshotDirectory: URL?) -> Int32 {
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photofun-studio-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        Recovery.directoryOverride = dir.appendingPathComponent("recovery")

        let controller = appDelegate.show(Document(width: 640, height: 420), title: "Studio", url: nil)
        // These checks move the layer they made active; click-to-select has its own checks.
        controller.model.options.autoSelect = false
        let model = controller.model, canvas = controller.canvas
        model.history.limit = 1000
        controller.window?.setFrame(NSRect(x: 40, y: 40, width: 1200, height: 780), display: true)
        controller.window?.layoutIfNeeded()
        controller.zoomActual(nil)

        func drag(_ tool: Tool, from a: CGPoint, to b: CGPoint, modifiers: NSEvent.ModifierFlags = [], pressure: Double = 1) {
            controller.selectTool(tool)
            canvas.toolDown(at: a, modifiers: modifiers, pressure: pressure)
            for i in 1...8 {
                let t = CGFloat(i) / 8
                canvas.toolDragged(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), modifiers: modifiers, pressure: pressure)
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
        func lastStep() -> String { model.history.entries.last?.name ?? "" }
        func steps() -> Int { model.history.entries.count }

        // Layer memory: layers that are not being edited are stored cropped to their content.
        model.options.shapeAsLayer = false
        controller.newLayer(nil)
        model.foreground = red
        drag(.shapeRect, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 180))
        controller.newLayer(nil)
        model.foreground = blue
        drag(.shapeEllipse, from: CGPoint(x: 300, y: 200), to: CGPoint(x: 400, y: 300))
        let fullLayer = 640 * 420 * 4
        check(model.document.layers[1].isPacked && model.document.layers[1].storedPixelBytes <= 110 * 90 * 4,
              "an inactive layer is stored cropped to its content (\(model.document.layers[1].storedPixelBytes) of \(fullLayer) bytes)")
        check(!model.document.layers[2].isPacked && !model.document.layers[0].isPacked,
              "the layer being edited and the full background stay canvas-sized")
        check(pixel(150, 140) == red && pixel(350, 250) == blue && pixel(50, 50) == .white, "the picture is unchanged by packing")
        model.selectLayer(1, editMask: false)
        check(model.document.layers[2].isPacked, "switching layers packs the one that was left")
        model.foreground = .black
        model.options.brushSize = 10
        model.options.hardness = 1
        drag(.brush, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 60, y: 20))
        check(!model.document.layers[1].isPacked && model.document.layers[1].bitmap[40, 20] == .black
              && model.document.layers[1].bitmap[150, 140] == red, "painting on a packed layer unpacks it with its pixels intact")
        check(model.document.pixelBytes <= fullLayer * 2 + 110 * 110 * 4,
              "three layers cost two canvases plus the ellipse (\(model.document.pixelBytes) of \(fullLayer * 3) bytes)")
        check(model.history.storedBytes < model.history.entries.count * fullLayer * 2,
              "undo history counts the packed sizes (\(model.history.storedBytes) bytes in \(model.history.entries.count) states)")
        check(controller.layersPanel.rows.count == 3, "layers panel shows packed layers")

        // Clipping masks.
        model.selectLayer(2, editMask: false)
        controller.newLayer(nil)
        model.foreground = .black
        model.background = .white
        drag(.gradient, from: CGPoint(x: 0, y: 200), to: CGPoint(x: 640, y: 200), modifiers: .shift)
        check(pixel(50, 50) != .white && pixel(150, 140) != red, "a gradient layer covers the picture")
        controller.toggleClippingMask(nil)
        let inside = pixel(350, 250)
        check(model.document.layers[3].clipped && lastStep() == "Create Clipping Mask", "Create Clipping Mask clips the layer to the one below")
        check(pixel(50, 50) == .white && pixel(150, 140) == red && pixel(302, 215) == .white, "the clipped layer shows only inside the layer below")
        check(inside.r == inside.g && inside.g == inside.b && inside.r > 100 && inside.r < 180, "inside, the clipped layer's pixels show (\(inside.r))")
        let clipItem = NSMenuItem(title: "", action: #selector(EditorWindowController.toggleClippingMask(_:)), keyEquivalent: "")
        check(controller.validateMenuItem(clipItem) && clipItem.title == "Release Clipping Mask", "the menu offers to release it")
        controller.addAdjustmentLayer(.invert, interactive: false)
        controller.toggleClippingMask(nil)
        let inverted = pixel(350, 250)
        check(model.document.layers[4].clipped && abs(Int(inverted.r) - (255 - Int(inside.r))) <= 1 && pixel(50, 50) == .white && pixel(150, 140) == red,
              "an adjustment layer can be clipped too, and then only recolours that layer (\(inside.r) → \(inverted.r))")
        let stepsBefore = steps()
        model.selectLayer(0, editMask: false)
        controller.toggleClippingMask(nil)
        check(steps() == stepsBefore && !model.document.layers[0].clipped, "the bottom layer has nothing to clip to")
        model.selectLayer(4, editMask: false)
        controller.toggleClippingMask(nil)
        check(!model.document.layers[4].clipped && pixel(50, 50) == .black && lastStep() == "Release Clipping Mask",
              "releasing lets the adjustment affect everything again")
        controller.performUndo(nil)
        check(model.document.layers[4].clipped && pixel(50, 50) == .white, "undo clips it again")
        let clippedPicture = model.document.flattenedBitmap()
        do {
            let native = dir.appendingPathComponent("clip.pfun")
            try ImageCodec.save(model.document, to: native)
            let loaded = try ImageCodec.loadDocument(from: native)
            check(loaded.layers.count == 5 && loaded.layers[3].clipped && loaded.layers[4].clipped && loaded.flattenedBitmap() == clippedPicture,
                  "native format keeps clipping masks")
            // Background, gradient and the active layer fill the canvas; the two small layers do not.
            check(loaded.layers[1].isPacked && loaded.layers[2].isPacked && loaded.pixelBytes < fullLayer * 3 + fullLayer / 2,
                  "documents are packed when opened (\(loaded.pixelBytes) of \(fullLayer * 5) bytes)")
            let psd = dir.appendingPathComponent("clip.psd")
            try ImageCodec.export(model.document, to: psd, format: .psd)
            let psdDifference = difference(try ImageCodec.loadDocument(from: psd).flattenedBitmap(), clippedPicture)
            check(psdDifference <= 3, "PSD export reproduces the clipped picture (max difference \(psdDifference))")
        } catch {
            check(false, "clipping file round trips threw \(error)")
        }

        // Outlined vector shapes.
        model.options.shapeAsLayer = true
        model.options.shapeFilled = false
        model.options.strokeWidth = 6
        model.options.opacity = 1
        let green = RGBA(r: 0, g: 160, b: 60)
        model.foreground = green
        drag(.shapeRect, from: CGPoint(x: 450, y: 40), to: CGPoint(x: 600, y: 140))
        let shapeIndex = model.document.activeIndex
        check(model.document.activeLayer.shape?.stroke == green && model.document.activeLayer.shape?.fill.a == 0
              && model.document.activeLayer.shape?.strokeWidth == 6, "an unfilled vector shape is an outline")
        check(pixel(450, 90) == green && pixel(525, 40) == green && pixel(525, 90) == .white, "the outline is drawn and the inside is empty")
        controller.setShapeFill(red)
        check(pixel(525, 90) == red && pixel(450, 90) == green && lastStep() == "Shape Fill", "a shape's fill can be changed afterwards")
        controller.setShapeStroke(nil, width: 0)
        check(pixel(447, 90) == .white && pixel(452, 90) == red && model.document.activeLayer.shape?.stroke == nil, "and its outline removed")
        controller.setShapeStroke(.black, width: 4)
        check(pixel(450, 90) == .black && pixel(525, 90) == red && lastStep() == "Shape Stroke", "or set to another colour and width")
        var strokeDocument = Document(width: 100, height: 100)
        if let shape = model.document.activeLayer.shape { strokeDocument.addShapeLayer(shape.transformed(by: Affine.translation(-440, -30))) }
        let strokeSVG = ImageCodec.svgData(strokeDocument).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(strokeSVG.contains("stroke=\"#000000\"") && strokeSVG.contains("stroke-width=\"4.00\"") && strokeSVG.contains("fill=\"#ff0000\""),
              "SVG export writes the outline")

        // Editing a path after it is drawn.
        controller.selectTool(.pathEdit)
        var before = steps()
        canvas.toolDown(at: CGPoint(x: 600, y: 40))
        canvas.toolDragged(to: CGPoint(x: 615, y: 30))
        canvas.toolDragged(to: CGPoint(x: 630, y: 20))
        canvas.toolUp(at: CGPoint(x: 630, y: 20))
        var anchors = model.document.activeLayer.shape?.anchors ?? []
        check(anchors.count == 4 && anchors[1].x == 630 && anchors[1].y == 20 && canvas.selectedAnchor == 1, "dragging an anchor moves it")
        check(pixel(615, 35) == red && steps() == before + 1 && lastStep() == "Edit Path", "the shape is redrawn, as one undo step")
        before = steps()
        canvas.toolDown(at: CGPoint(x: 525, y: 140))
        canvas.toolDragged(to: CGPoint(x: 525, y: 170))
        canvas.toolUp(at: CGPoint(x: 525, y: 170))
        anchors = model.document.activeLayer.shape?.anchors ?? []
        check(anchors.count == 5 && pixel(525, 160) == red && steps() == before + 1, "clicking the outline adds an anchor that can be dragged")
        let addedIndex = canvas.selectedAnchor ?? -1
        canvas.toolDown(at: CGPoint(x: 525, y: 170), modifiers: .option)
        canvas.toolUp(at: CGPoint(x: 525, y: 170), modifiers: .option)
        anchors = model.document.activeLayer.shape?.anchors ?? []
        let smooth = anchors.indices.contains(addedIndex) ? anchors[addedIndex] : PathAnchor(x: 0, y: 0)
        check(smooth.outX != smooth.x && lastStep() == "Convert Anchor", "Option-click turns a corner into a curve")
        canvas.toolDown(at: CGPoint(x: smooth.outX, y: smooth.outY))
        canvas.toolDragged(to: CGPoint(x: smooth.outX - 10, y: smooth.outY + 25))
        canvas.toolUp(at: CGPoint(x: smooth.outX - 10, y: smooth.outY + 25))
        anchors = model.document.activeLayer.shape?.anchors ?? []
        if anchors.indices.contains(addedIndex) {
            let bent = anchors[addedIndex]
            check(bent.outY == smooth.outY + 25 && bent.inY == 2 * bent.y - bent.outY && lastStep() == "Edit Path",
                  "dragging a curve handle bends the path, with the opposite handle mirrored")
        } else {
            check(false, "the added anchor is still there")
        }
        controller.window?.displayIfNeeded()
        screenshot(controller.window?.contentView, name: "shot6", directory: screenshotDirectory)
        check(canvas.deleteSelectedAnchor() && model.document.activeLayer.shape?.anchors.count == 4 && lastStep() == "Delete Anchor",
              "Delete removes the selected anchor")
        check(model.document.layers[shapeIndex].shape != nil && model.document.layers[shapeIndex].shape?.stroke == .black,
              "the layer is still a vector shape with its outline")
        controller.selectTool(.brush)
        check(canvas.selectedAnchor == nil, "leaving the tool clears the anchor selection")

        // Pen pressure.
        controller.newLayer(nil)
        model.foreground = .black
        model.options.brushSize = 40
        model.options.hardness = 1
        model.options.opacity = 1
        model.options.pressureSize = true
        model.options.pressureOpacity = false
        func thickness(atX x: Int, around y: Int) -> Int {
            let bitmap = model.document.activeLayer.bitmap
            return ((y - 30)..<(y + 30)).filter { $0 >= 0 && $0 < 420 && bitmap[x, $0].a >= 128 }.count
        }
        drag(.brush, from: CGPoint(x: 50, y: 345), to: CGPoint(x: 250, y: 345), pressure: 0.2)
        let thin = thickness(atX: 150, around: 345)
        drag(.brush, from: CGPoint(x: 50, y: 390), to: CGPoint(x: 250, y: 390), pressure: 1)
        let thick = thickness(atX: 150, around: 390)
        check(abs(thin - 8) <= 2 && abs(thick - 40) <= 2, "pen pressure sets the brush size (\(thin) px at 20%, \(thick) px at full pressure)")
        model.options.pressureSize = false
        model.options.pressureOpacity = true
        drag(.brush, from: CGPoint(x: 50, y: 290), to: CGPoint(x: 250, y: 290), pressure: 0.3)
        let faint = Int(model.document.activeLayer.bitmap[150, 290].a)
        check(abs(faint - 77) <= 3 && thickness(atX: 150, around: 290) == 0, "or how strongly it paints (alpha \(faint) at 30%)")
        model.options.pressureSize = true
        model.options.pressureOpacity = false
        drag(.brush, from: CGPoint(x: 300, y: 390), to: CGPoint(x: 400, y: 390))
        check(abs(thickness(atX: 350, around: 390) - 40) <= 2, "a mouse always paints at full size")

        // Crash recovery.
        check(controller.autosaveTimer?.isValid == true, "autosave runs on a timer")
        check(controller.autosave(wait: true) && FileManager.default.fileExists(atPath: Recovery.documentURL(controller.recoveryID).path),
              "unsaved changes are written to a recovery copy")
        check(!controller.autosave(wait: true), "nothing is rewritten when nothing changed")
        drag(.brush, from: CGPoint(x: 450, y: 390), to: CGPoint(x: 500, y: 390))
        check(controller.autosave(wait: true), "a new change is picked up")
        let pending = Recovery.pending()
        check(pending.count == 1 && pending.first?.info.title == "Studio", "the recovery copy is found at the next launch")
        let recovered = appDelegate.restore(pending)
        if let back = recovered.first {
            check(back.model.document.flattenedBitmap() == model.document.flattenedBitmap()
                  && back.model.document.layers.count == model.document.layers.count, "a recovered document has every layer and pixel")
            check(back.model.document.layers[shapeIndex].shape != nil && back.model.document.layers[3].clipped,
                  "and stays editable (shapes, clipping)")
            check(back.model.isDirty && back.model.title == "Studio" && back.model.history.entries.first?.name == "Recovered",
                  "it opens as an unsaved document")
            back.window?.close()
            Recovery.queue.sync {}
            check(Recovery.pending().isEmpty, "closing it on purpose discards the recovery copy")
        } else {
            check(false, "the recovery copy opens")
        }
        drag(.brush, from: CGPoint(x: 520, y: 390), to: CGPoint(x: 560, y: 390))
        controller.autosave(wait: true)
        check(Recovery.pending().count == 1, "editing continues to be protected")
        let saved = dir.appendingPathComponent("studio.pfun")
        model.fileURL = saved
        controller.saveDocument(nil)
        Recovery.queue.sync {}
        check(!model.isDirty && FileManager.default.fileExists(atPath: saved.path) && Recovery.pending().isEmpty,
              "saving removes the recovery copy")
        let reopened = try? ImageCodec.loadDocument(from: saved)
        check(reopened?.layers == model.document.layers && reopened?.activeIndex == model.document.activeIndex,
              "the saved file reopens with identical layers")

        // Quick selection and Refine Edge, on a photo-like subject: a noisy red disc on a noisy blue background.
        var subject = Bitmap(width: 300, height: 300)
        var seed: UInt32 = 2024
        for y in 0..<300 {
            for x in 0..<300 {
                seed = seed &* 1664525 &+ 1013904223
                let n = Int(seed >> 24) % 21 - 10
                let onDisc = hypot(Double(x) + 0.5 - 150, Double(y) + 0.5 - 150) <= 90
                subject[x, y] = onDisc ? RGBA(r: UInt8(215 + n), g: UInt8(40 + n), b: UInt8(40 + n))
                    : RGBA(r: UInt8(40 + n), g: UInt8(60 + n), b: UInt8(200 + n))
            }
        }
        let photo = appDelegate.show(Document(bitmap: subject), title: "Subject", url: nil)
        let photoModel = photo.model, photoCanvas = photo.canvas
        photo.zoomActual(nil)
        func selectionErrors() -> Int {
            guard let selection = photoModel.document.selection else { return 300 * 300 }
            var wrong = 0
            for y in 0..<300 {
                for x in 0..<300 {
                    let onDisc = hypot(Double(x) + 0.5 - 150, Double(y) + 0.5 - 150) <= 90
                    if (selection[x, y] >= 128) != onDisc { wrong += 1 }
                }
            }
            return wrong
        }
        photoModel.options.brushSize = 12
        photoModel.options.tolerance = 24
        photo.selectTool(.quickSelect)
        photoCanvas.toolDown(at: CGPoint(x: 140, y: 150))
        photoCanvas.toolDragged(to: CGPoint(x: 150, y: 150))
        check(photoModel.document.selection?[150, 150] == 255, "quick selection shows while dragging")
        photoCanvas.toolDragged(to: CGPoint(x: 160, y: 150))
        photoCanvas.toolUp(at: CGPoint(x: 160, y: 150))
        check(selectionErrors() == 0 && photoModel.history.entries.last?.name == "Quick Selection" && photoModel.history.entries.count == 2,
              "a short drag over the subject selects exactly the subject (\(selectionErrors()) wrong pixels)")
        photoCanvas.toolDown(at: CGPoint(x: 150, y: 150), modifiers: .option)
        photoCanvas.toolUp(at: CGPoint(x: 150, y: 150), modifiers: .option)
        check(photoModel.document.effectiveSelection == nil, "Option-drag subtracts")
        photo.performUndo(nil)
        check(selectionErrors() == 0, "undo brings the selection back")

        photo.selectTool(.marqueeRect)
        photoCanvas.toolDown(at: CGPoint(x: 70, y: 70))
        photoCanvas.toolDragged(to: CGPoint(x: 230, y: 230))
        photoCanvas.toolUp(at: CGPoint(x: 230, y: 230))
        let rough = selectionErrors()
        photo.refineSelection(EdgeRefinement(edgeRadius: 14))
        let refined = selectionErrors()
        check(rough > 2000 && refined < rough / 8 && photoModel.history.entries.last?.name == "Refine Edge",
              "Refine Edge pulls a rough selection onto the subject's edge (\(rough) → \(refined) wrong pixels)")
        photo.refineSelection(EdgeRefinement(feather: 4))
        let soft = photoModel.document.selection?.data.filter { $0 > 40 && $0 < 215 }.count ?? 0
        check(soft > 500, "Refine Edge can feather (\(soft) partly selected pixels)")
        let refineItem = NSMenuItem(title: "", action: #selector(EditorWindowController.refineEdge(_:)), keyEquivalent: "")
        check(photo.validateMenuItem(refineItem), "Refine Edge is available with a selection")
        photo.window?.close()

        // Closing a window on purpose leaves nothing to recover.
        drag(.brush, from: CGPoint(x: 580, y: 390), to: CGPoint(x: 600, y: 390))
        controller.autosave(wait: true)
        check(Recovery.pending().count == 1, "a recovery copy exists before closing")
        controller.window?.close()
        Recovery.queue.sync {}
        check(Recovery.pending().isEmpty, "closing the document removes its recovery copy")
        Recovery.directoryOverride = nil
        return failures
    }
}
