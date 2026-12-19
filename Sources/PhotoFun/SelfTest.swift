import AppKit
import PhotoFunCore

/// Headless smoke test: builds the real window and drives every tool and command through the
/// same code paths the UI uses. Run with `PhotoFun --selftest`; exits non-zero on failure.
enum SelfTest {
    static func run(appDelegate: AppDelegate) -> Int32 {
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

        print(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED (\(failures) failures)")
        return failures == 0 ? 0 : 1
    }
}
