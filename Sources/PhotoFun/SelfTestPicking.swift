import AppKit
import PhotoFunCore

extension SelfTest {
    /// Click-to-select with the move tool, the colour picker, deleting layers from the keyboard
    /// and the Photoshop-style shortcuts.
    static func runPickingFeatures(appDelegate: AppDelegate, screenshotDirectory: URL?) -> Int32 {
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
        let controller = appDelegate.show(Document(width: 640, height: 420), title: "Picking", url: nil)
        let model = controller.model, canvas = controller.canvas
        model.options.snap = false
        func lastStep() -> String { model.history.entries.last?.name ?? "" }
        func index(named name: String) -> Int { model.document.layers.firstIndex { $0.name == name } ?? -1 }
        func addBox(_ name: String, _ color: RGBA, _ rect: IntRect) {
            var bitmap = Bitmap(width: 640, height: 420)
            bitmap.fill(color, mask: Mask.rect(width: 640, height: 420, rect: rect))
            model.perform("Add \(name)") { d in
                d.activeIndex = d.layers.count - 1
                _ = d.addLayer(name: name, bitmap: bitmap)
            }
        }
        func click(_ x: CGFloat, _ y: CGFloat, modifiers: NSEvent.ModifierFlags = []) {
            canvas.toolDown(at: CGPoint(x: x, y: y), modifiers: modifiers)
            canvas.toolUp(at: CGPoint(x: x, y: y), modifiers: modifiers)
        }
        func key(_ characters: String, code: UInt16, on view: NSView, modifiers: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                               windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else { return }
            view.keyDown(with: event)
        }

        addBox("Red box", red, IntRect(x: 60, y: 60, width: 100, height: 100))
        addBox("Blue box", blue, IntRect(x: 300, y: 60, width: 100, height: 100))
        model.foreground = .black
        controller.addText("Hello", size: 48, at: CGPoint(x: 250, y: 250))
        let textName = model.document.activeLayer.name
        let textBox = model.document.contentBounds(at: model.document.activeIndex) ?? .zero

        // Clicking with the move tool selects what is under the pointer.
        controller.selectTool(.move)
        check(model.options.autoSelect, "Auto-Select is on by default")
        click(100, 100)
        check(model.document.activeIndex == index(named: "Red box"), "clicking a shape with the move tool selects its layer")
        check(controller.layersPanel.rows.first { $0 == model.document.activeIndex } != nil, "the layers panel follows the click")
        click(350, 100)
        check(model.document.activeIndex == index(named: "Blue box"), "clicking another element selects that one")
        click(CGFloat(textBox.x + textBox.width / 2), CGFloat(textBox.y + textBox.height / 2))
        check(model.document.activeLayer.text != nil && model.document.activeLayer.name == textName, "clicking text selects the text layer")
        let steps = model.history.entries.count
        click(600, 400)
        check(model.document.activeIndex == 0, "clicking the empty canvas selects the background")
        check(model.history.entries.count == steps, "selecting by clicking adds no undo steps")

        // Click and drag in one go moves the element that was clicked.
        canvas.toolDown(at: CGPoint(x: 100, y: 100))
        canvas.toolDragged(to: CGPoint(x: 130, y: 120))
        canvas.toolUp(at: CGPoint(x: 130, y: 120))
        let movedBox = model.document.contentBounds(at: index(named: "Red box")) ?? .zero
        check(model.document.activeIndex == index(named: "Red box") && movedBox.x == 90 && movedBox.y == 80 && lastStep() == "Move",
              "dragging an element selects and moves it in one go (now at \(movedBox.x), \(movedBox.y))")
        let blueBox = model.document.contentBounds(at: index(named: "Blue box")) ?? .zero
        check(blueBox.x == 300 && blueBox.y == 60, "the other layers stay where they were")

        // Command reverses Auto-Select for one click.
        click(350, 100, modifiers: .command)
        check(model.document.activeIndex == index(named: "Red box"), "Command-click keeps the current layer when Auto-Select is on")
        model.options.autoSelect = false
        click(350, 100)
        check(model.document.activeIndex == index(named: "Red box"), "with Auto-Select off a click keeps the current layer")
        click(350, 100, modifiers: .command)
        check(model.document.activeIndex == index(named: "Blue box"), "with Auto-Select off Command-click selects the layer")
        model.options.autoSelect = true

        // A click inside a selection keeps the layer, so the selected pixels can be dragged.
        model.performOverlay("Select") { $0.selection = Mask.rect(width: 640, height: 420, rect: IntRect(x: 80, y: 70, width: 60, height: 60)) }
        click(100, 100)
        check(model.document.activeIndex == index(named: "Blue box"), "clicking inside a selection keeps the current layer")
        controller.deselect(nil)

        // Reselect and loading a layer's outline as a selection.
        check(model.document.selection == nil && model.lastSelection != nil, "Deselect remembers the selection")
        controller.reselect(nil)
        check(model.document.selection?.bounds() == IntRect(x: 80, y: 70, width: 60, height: 60) && lastStep() == "Reselect",
              "Reselect brings the selection back")
        controller.loadSelection(fromLayer: index(named: "Blue box"))
        check(model.document.selection?.bounds() == IntRect(x: 300, y: 60, width: 100, height: 100), "a layer's contents load as a selection")

        // Delete: pixels when there is a selection, the layer when there is not.
        var asked = 0
        controller.confirmDeleteOverride = { _ in asked += 1; return false }
        controller.window?.makeFirstResponder(canvas)
        var layerCount = model.document.layers.count
        key("\u{7F}", code: 51, on: canvas)
        check(model.document.layers.count == layerCount && asked == 0 && lastStep() == "Clear"
                && model.document.contentBounds(at: index(named: "Blue box")) == nil,
              "Delete with a selection clears the selected pixels")
        controller.performUndo(nil)
        controller.deselect(nil)
        key("\u{7F}", code: 51, on: canvas)
        check(asked == 1 && model.document.layers.count == layerCount, "Delete without a selection asks before deleting the layer")
        controller.confirmDeleteOverride = { _ in asked += 1; return true }
        key("\u{7F}", code: 51, on: canvas)
        check(asked == 2 && model.document.layers.count == layerCount - 1 && index(named: "Blue box") == -1 && lastStep() == "Delete Layer",
              "confirming deletes the selected layer")
        controller.performUndo(nil)
        check(index(named: "Blue box") >= 0, "Undo brings the deleted layer back")
        model.setActiveLayer(index(named: "Red box"))
        layerCount = model.document.layers.count
        key("\u{7F}", code: 51, on: controller.layersPanel.table)
        check(model.document.layers.count == layerCount - 1 && index(named: "Red box") == -1,
              "Delete in the layers panel deletes the selected layer")
        controller.performUndo(nil)
        let deleteItem = NSMenuItem(title: "", action: #selector(EditorWindowController.requestDeleteLayer(_:)), keyEquivalent: "")
        check(controller.validateMenuItem(deleteItem), "Delete Layer is available in the menu")
        controller.requestDeleteLayer(nil)
        check(model.document.layers.count == layerCount - 1, "the panel's delete button deletes the layer")
        controller.performUndo(nil)
        controller.confirmDeleteOverride = nil

        // Tool keys follow Photoshop, with Shift cycling through tools that share a key.
        check(Tool.allCases.allSatisfy { Tool.group(forKey: $0.key).contains($0) }, "every tool has a shortcut key")
        let expected: [(String, Tool)] = [("v", .move), ("m", .marqueeRect), ("l", .lasso), ("w", .quickSelect), ("c", .crop),
                                          ("i", .eyedropper), ("j", .heal), ("b", .brush), ("s", .clone), ("e", .eraser),
                                          ("g", .gradient), ("o", .dodge), ("p", .pen), ("t", .text), ("a", .pathEdit),
                                          ("u", .shapeRect), ("h", .hand), ("z", .zoom)]
        check(expected.allSatisfy { Tool.group(forKey: $0.0).first == $0.1 }, "tool keys match Photoshop's")
        controller.selectTool(.move)
        key("m", code: 46, on: canvas)
        check(model.tool == .marqueeRect, "M selects the marquee")
        key("M", code: 46, on: canvas, modifiers: .shift)
        check(model.tool == .marqueeEllipse, "Shift-M switches to the elliptical marquee")
        key("M", code: 46, on: canvas, modifiers: .shift)
        check(model.tool == .marqueeRect, "Shift-M again cycles back")
        key("M", code: 46, on: canvas, modifiers: .shift)
        key("v", code: 9, on: canvas)
        key("m", code: 46, on: canvas)
        check(model.tool == .marqueeEllipse, "a key returns to the tool last used from its group")
        key("b", code: 11, on: canvas)
        check(model.tool == .brush, "B selects the brush")

        // Number keys, brush hardness, panels.
        key("5", code: 23, on: canvas)
        check(abs(model.options.opacity - 0.5) < 0.001, "5 sets the brush opacity to 50%")
        key("0", code: 29, on: canvas)
        check(model.options.opacity == 1, "0 sets it back to 100%")
        model.options.hardness = 0.5
        key("}", code: 30, on: canvas, modifiers: .shift)
        check(abs(model.options.hardness - 0.75) < 0.001, "Shift-] makes the brush harder")
        key("{", code: 33, on: canvas, modifiers: .shift)
        check(abs(model.options.hardness - 0.5) < 0.001, "Shift-[ makes it softer")
        key("v", code: 9, on: canvas)
        model.setActiveLayer(index(named: "Blue box"))
        key("3", code: 20, on: canvas)
        check(abs(model.document.activeLayer.opacity - 0.3) < 0.001 && lastStep() == "Layer Opacity",
              "with the move tool, 3 sets the layer opacity to 30%")
        controller.performUndo(nil)
        key("\t", code: 48, on: canvas)
        check(controller.panelsHidden, "Tab hides the panels")
        key("\t", code: 48, on: canvas)
        check(!controller.panelsHidden, "Tab shows them again")

        // Layer stepping and merge visible.
        model.setActiveLayer(index(named: "Red box"))
        controller.selectLayerAbove(nil)
        check(model.document.activeIndex == index(named: "Red box") + 1, "Option-] selects the layer above")
        controller.selectLayerBelow(nil)
        check(model.document.activeIndex == index(named: "Red box"), "Option-[ selects the layer below")

        // Menu shortcuts.
        func menuItem(_ title: String, in menu: NSMenu? = NSApp.mainMenu) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.title == title { return item }
                if let found = menuItem(title, in: item.submenu) { return found }
            }
            return nil
        }
        func shortcut(_ title: String) -> String {
            guard let item = menuItem(title) else { return "missing" }
            var out = ""
            if item.keyEquivalentModifierMask.contains(.control) { out += "ctrl-" }
            if item.keyEquivalentModifierMask.contains(.option) { out += "opt-" }
            if item.keyEquivalentModifierMask.contains(.shift) { out += "shift-" }
            if item.keyEquivalentModifierMask.contains(.command) { out += "cmd-" }
            return out + item.keyEquivalent
        }
        let shortcuts = [("Curves…", "cmd-m"), ("Levels…", "cmd-l"), ("Minimize", "ctrl-cmd-m"), ("Export…", "opt-shift-cmd-w"),
                         ("Merge Visible", "shift-cmd-e"), ("Stamp Visible to New Layer", "opt-shift-cmd-e"),
                         ("Reselect", "shift-cmd-d"), ("Select Layer Above", "opt-]"), ("Select Layer Below", "opt-[")]
        for (title, wanted) in shortcuts {
            check(shortcut(title) == wanted, "\(title) is \(wanted) (found \(shortcut(title)))")
        }

        // Colour swatches.
        let swatches = controller.colorSwatches
        model.foreground = red
        model.background = blue
        check(swatches.foreground == red && swatches.background == blue, "the swatches show the foreground and background colours")
        swatches.click(at: NSPoint(x: swatches.swapRect.midX, y: swatches.swapRect.midY))
        check(model.foreground == blue && model.background == red, "the swap arrows exchange the colours")
        swatches.click(at: NSPoint(x: swatches.resetRect.midX, y: swatches.resetRect.midY))
        check(model.foreground == .black && model.background == .white, "the small squares reset to black and white")
        var picked: Bool?
        let pick = swatches.onPick
        swatches.onPick = { picked = $0 }
        swatches.click(at: NSPoint(x: 10, y: 10))
        check(picked == false, "clicking the front square picks the foreground colour")
        swatches.click(at: NSPoint(x: 55, y: 55))
        check(picked == true, "clicking the back square picks the background colour")
        swatches.onPick = pick
        controller.window?.layoutIfNeeded()
        check(swatches.superview != nil && swatches.frame.width >= 60, "the swatches sit in the tool column")

        // Colour picker.
        let picker = ColorPickerDialog(initial: red)
        let pickerView = picker.view
        check(picker.text(for: .hex) == "FF0000" && picker.text(for: .saturation) == "100", "the picker opens on the current colour")
        check(picker.setHex("#FF8800") && picker.color == RGBA(r: 255, g: 136, b: 0), "a hex code sets the colour")
        check(picker.text(for: .hue) == "32" && picker.text(for: .red) == "255" && picker.text(for: .green) == "136",
              "the other fields follow the hex code")
        check(picker.apply("120", to: .hue) && picker.color == RGBA(r: 0, g: 255, b: 0) && picker.text(for: .hex) == "00FF00",
              "typing a hue updates the colour and its hex code")
        check(picker.apply("128", to: .red) && picker.color == RGBA(r: 128, g: 255, b: 0), "typing an RGB value updates the colour")
        check(!picker.apply("300", to: .red) && !picker.apply("zz", to: .hex) && picker.color == RGBA(r: 128, g: 255, b: 0),
              "values that make no sense are ignored")
        check(picker.apply("abc", to: .hex) && picker.color == RGBA(r: 170, g: 187, b: 204), "three-digit hex codes work")
        picker.setHex("00FF00")
        picker.setHex("808080")
        check(picker.text(for: .hue) == "120" && picker.text(for: .saturation) == "0", "grey keeps the hue it came from")
        picker.setHex("#3A7BD5")
        let fieldTexts = pickerView.subviews.flatMap { $0.subviews }.compactMap { ($0 as? NSTextField)?.stringValue }
        check(fieldTexts.contains("3A7BD5") && fieldTexts.contains("58"), "the fields on screen show the colour")

        // Screenshots: the window with a clicked layer outlined, and the colour picker.
        model.foreground = RGBA(r: 58, g: 123, b: 213)
        model.background = RGBA(r: 255, g: 136, b: 0)
        controller.selectTool(.move)
        click(350, 100)
        controller.window?.displayIfNeeded()
        screenshot(controller.window?.contentView, name: "shot7", directory: screenshotDirectory)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: pickerView.frame.width + 40, height: pickerView.frame.height + 40),
                            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        pickerView.setFrameOrigin(NSPoint(x: 20, y: 20))
        host.contentView?.addSubview(pickerView)
        host.orderFront(nil)
        screenshot(host.contentView, name: "shot8", directory: screenshotDirectory)
        host.close()

        // Merge visible keeps hidden layers.
        let hiddenIndex = index(named: "Red box")
        model.perform("Hide") { $0.layers[hiddenIndex].visible = false }
        let before = model.document.flattenedBitmap()
        controller.mergeVisibleLayers(nil)
        check(model.document.layers.count == 2 && index(named: "Red box") >= 0 && lastStep() == "Merge Visible"
                && model.document.flattenedBitmap() == before,
              "Merge Visible merges what is shown and keeps hidden layers")

        controller.window?.close()
        return failures
    }
}
