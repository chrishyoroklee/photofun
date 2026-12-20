import AppKit
import UniformTypeIdentifiers
import PhotoFunCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var controllers = [EditorWindowController]()
    private var untitledCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        offerRecovery()
        if controllers.isEmpty {
            show(Document(width: 1280, height: 720, background: .white), title: nextUntitledName(), url: nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A normal quit: nothing needs recovering next time.
    func applicationWillTerminate(_ notification: Notification) {
        for controller in controllers { controller.stopAutosave() }
        Recovery.queue.sync {}
    }

    /// Offers back documents that were being edited when the app last stopped without quitting normally.
    private func offerRecovery() {
        let entries = Recovery.queue.sync { Recovery.pending() }
        guard !entries.isEmpty else { return }
        let alert = NSAlert()
        if entries.count == 1 {
            alert.messageText = "PhotoFun did not quit normally. Recover “\(entries[0].info.title)”?"
        } else {
            alert.messageText = "PhotoFun did not quit normally. Recover \(entries.count) unsaved documents?"
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        alert.informativeText = "They were saved automatically, most recently \(formatter.string(from: entries[entries.count - 1].info.saved))."
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Discard")
        if alert.runModal() == .alertFirstButtonReturn {
            restore(entries)
        } else {
            Recovery.queue.sync { for entry in entries { Recovery.remove(id: entry.id) } }
        }
    }

    /// Opens recovery copies as unsaved documents. Each keeps its recovery copy until it is saved or closed.
    @discardableResult
    func restore(_ entries: [Recovery.Entry]) -> [EditorWindowController] {
        var opened = [EditorWindowController]()
        for entry in entries {
            guard let document = try? ImageCodec.loadDocument(from: entry.documentURL) else {
                Recovery.queue.sync { Recovery.remove(id: entry.id) }
                continue
            }
            // Only a native document is saved back to where it came from; anything else asks for a name.
            let original = entry.info.originalPath.map { URL(fileURLWithPath: $0) }
            let url = original?.pathExtension.lowercased() == DocumentFile.fileExtension ? original : nil
            let controller = show(document, title: entry.info.title, url: url, historyName: "Recovered")
            controller.recoveryID = entry.id
            controller.model.markUnsaved()
            controller.autosavedChange = controller.model.changeCount
            opened.append(controller)
        }
        return opened
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controllers.isEmpty { newDocument(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in controllers {
            guard let window = controller.window else { continue }
            if controller.model.isDirty {
                window.makeKeyAndOrderFront(nil)
                if !controller.windowShouldClose(window) { return .terminateCancel }
            }
        }
        return .terminateNow
    }

    // MARK: Documents

    private func nextUntitledName() -> String {
        untitledCount += 1
        return untitledCount == 1 ? "Untitled" : "Untitled \(untitledCount)"
    }

    @discardableResult
    func show(_ document: Document, title: String, url: URL?, historyName: String = "New") -> EditorWindowController {
        let model = EditorModel(document: document, title: title, historyName: historyName)
        model.fileURL = url
        let controller = EditorWindowController(model: model)
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
        }
        if let previous = controllers.last?.window, let window = controller.window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX, y: previous.frame.maxY)))
        }
        controllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    func open(_ url: URL) {
        do {
            let document: Document
            // A RAW file this macOS cannot develop falls through to the ordinary loader (embedded preview, or an error).
            if ImageCodec.isRAW(url) && ImageCodec.canDevelopRAW(url) {
                // Camera RAW files are developed first; the dialog chooses exposure and white balance.
                guard let settings = RawDialog(url: url).run() else { return }
                guard let bitmap = ImageCodec.developRAW(url, settings: settings) else {
                    throw CodecError.unreadable(url.lastPathComponent)
                }
                document = Document(bitmap: bitmap)
            } else {
                document = try ImageCodec.loadDocument(from: url)
            }
            let isNative = url.pathExtension.lowercased() == DocumentFile.fileExtension
            let controller = show(document, title: url.lastPathComponent, url: isNative ? url : nil, historyName: "Open")
            // Keep the photo's metadata (camera, date, GPS…) so exports can carry it.
            if !isNative { controller.model.imageProperties = ImageCodec.imageProperties(of: url) }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc func newDocument(_ sender: Any?) {
        let popup = NSPopUpButton(frame: NSRect(x: 118, y: 0, width: 180, height: 26), pullsDown: false)
        popup.addItems(withTitles: ["White", "Transparent", "Black"])
        let label = makeLabel("Background:", size: NSFont.systemFontSize)
        label.alignment = .right
        label.frame = NSRect(x: 0, y: 4, width: 110, height: 20)
        let extra = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        extra.addSubview(label)
        extra.addSubview(popup)
        guard let input = Prompt.fields(title: "New Document", fields: [("Width (px):", "1280"), ("Height (px):", "720")],
                                        accessory: extra, okTitle: "Create") else { return }
        guard let w = Int(input[0]), let h = Int(input[1]), w > 0, h > 0, w <= 20000, h <= 20000 else {
            Prompt.message("Invalid size", "Width and height must be between 1 and 20000 pixels.")
            return
        }
        let background: RGBA? = popup.indexOfSelectedItem == 1 ? nil : (popup.indexOfSelectedItem == 2 ? .black : .white)
        show(Document(width: w, height: h, background: background), title: nextUntitledName(), url: nil)
    }

    @objc func newFromClipboard(_ sender: Any?) {
        guard let image = NSImage(pasteboard: NSPasteboard.general), let bitmap = ImageCodec.bitmap(from: image) else {
            NSSound.beep()
            return
        }
        show(Document(bitmap: bitmap, layerName: "Layer 1"), title: nextUntitledName(), url: nil)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, ImageCodec.documentType]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }

    // MARK: Menus

    /// Minimize has its own action because Command-M belongs to Curves here.
    @objc func minimizeFrontWindow(_ sender: Any?) {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.miniaturize(nil)
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command],
                      tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }

    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    func buildMenus() {
        typealias C = EditorWindowController
        let sep = { NSMenuItem.separator() }
        let main = NSMenu()
        let appName = "PhotoFun"

        let servicesMenu = NSMenu(title: "Services")
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu

        main.addItem(menu(appName, [
            item("About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            sep(),
            services,
            sep(),
            item("Hide \(appName)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            sep(),
            item("Quit \(appName)", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(menu("File", [
            item("New…", #selector(newDocument(_:)), "n"),
            item("New from Clipboard", #selector(newFromClipboard(_:)), "n", [.command, .option]),
            item("Open…", #selector(openDocument(_:)), "o"),
            item("Place…", #selector(C.placeImage(_:)), "p", [.command, .shift]),
            sep(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save", #selector(C.saveDocument(_:)), "s"),
            item("Save As…", #selector(C.saveDocumentAs(_:)), "s", [.command, .shift]),
            item("Export…", #selector(C.exportDocument(_:)), "w", [.command, .option, .shift]),
        ]))

        main.addItem(menu("Edit", [
            item("Undo", #selector(C.performUndo(_:)), "z"),
            item("Redo", #selector(C.performRedo(_:)), "z", [.command, .shift]),
            sep(),
            item("Cut", #selector(C.cut(_:)), "x"),
            item("Copy", #selector(C.copy(_:)), "c"),
            item("Copy Merged", #selector(C.copyMerged(_:)), "c", [.command, .shift]),
            item("Paste", #selector(C.paste(_:)), "v"),
            item("Clear", #selector(C.clearSelection(_:))),
            sep(),
            item("Fill with Foreground Color", #selector(C.fillForeground(_:)), "\u{8}", [.option]),
            item("Fill with Background Color", #selector(C.fillBackground(_:)), "\u{8}", [.command]),
            item("Stroke Selection…", #selector(C.strokeSelection(_:))),
            item("Content-Aware Fill", #selector(C.contentAwareFill(_:)), "\u{8}", [.shift]),
            sep(),
            item("Free Transform", #selector(C.freeTransform(_:)), "t"),
            item("Transform Numeric…", #selector(C.transformLayer(_:)), "t", [.command, .option]),
        ]))

        let adjustments = Operations.adjustments.enumerated().map {
            item($0.element.menuTitle, #selector(C.runAdjustment(_:)), tag: $0.offset)
        }
        if let curves = adjustments.first(where: { $0.title.hasPrefix("Curves") }) { curves.keyEquivalent = "m" }
        if let balance = adjustments.first(where: { $0.title.hasPrefix("Color Balance") || $0.title.hasPrefix("Colour Balance") }) {
            balance.keyEquivalent = "b"
        }
        if let levels = adjustments.first(where: { $0.title.hasPrefix("Levels") }) { levels.keyEquivalent = "l" }
        if let hue = adjustments.first(where: { $0.title.hasPrefix("Hue") }) { hue.keyEquivalent = "u" }
        if let invert = adjustments.first(where: { $0.title == "Invert" }) { invert.keyEquivalent = "i" }
        main.addItem(menu("Image", [
            menu("Adjustments", adjustments),
            sep(),
            item("Image Size…", #selector(C.imageSize(_:)), "i", [.command, .option]),
            item("Canvas Size…", #selector(C.canvasSize(_:)), "c", [.command, .option]),
            item("Crop to Selection", #selector(C.cropToSelection(_:))),
            sep(),
            item("Rotate 90° Clockwise", #selector(C.rotateCanvasCW(_:))),
            item("Rotate 90° Counterclockwise", #selector(C.rotateCanvasCCW(_:))),
            item("Rotate 180°", #selector(C.rotateCanvas180(_:))),
            item("Flip Canvas Horizontal", #selector(C.flipCanvasHorizontal(_:))),
            item("Flip Canvas Vertical", #selector(C.flipCanvasVertical(_:))),
        ]))

        main.addItem(menu("Layer", [
            item("New Layer", #selector(C.newLayer(_:)), "n", [.command, .shift]),
            item("Duplicate Layer", #selector(C.duplicateLayer(_:)), "j"),
            item("Delete Layer…", #selector(C.requestDeleteLayer(_:))),
            sep(),
            item("New Group", #selector(C.newGroup(_:))),
            item("Group Layer", #selector(C.groupLayers(_:)), "g"),
            item("Ungroup", #selector(C.ungroupLayers(_:)), "g", [.command, .shift]),
            item("Create Clipping Mask", #selector(C.toggleClippingMask(_:)), "g", [.command, .option]),
            sep(),
            menu("New Adjustment Layer", Operations.adjustments.enumerated().map {
                item($0.element.menuTitle, #selector(C.newAdjustmentLayer(_:)), tag: $0.offset)
            }),
            item("Edit Adjustment…", #selector(C.editAdjustment(_:))),
            menu("Layer Mask", [
                item("Reveal All", #selector(C.addLayerMask(_:))),
                item("From Selection", #selector(C.addLayerMaskFromSelection(_:))),
                sep(),
                item("Paint on Mask", #selector(C.toggleEditMask(_:)), "\\"),
                item("Disable Mask", #selector(C.toggleLayerMask(_:))),
                item("Apply Mask", #selector(C.applyLayerMask(_:))),
                item("Delete Mask", #selector(C.deleteLayerMask(_:))),
            ]),
            item("Layer Style…", #selector(C.layerStyle(_:))),
            item("Edit Text…", #selector(C.editText(_:))),
            item("Rasterize Layer", #selector(C.rasterizeLayer(_:))),
            sep(),
            item("Move Layer Up", #selector(C.moveLayerUp(_:)), "]"),
            item("Move Layer Down", #selector(C.moveLayerDown(_:)), "["),
            item("Select Layer Above", #selector(C.selectLayerAbove(_:)), "]", [.option]),
            item("Select Layer Below", #selector(C.selectLayerBelow(_:)), "[", [.option]),
            menu("Align", C.alignEdges.enumerated().map { item($0.element.title, #selector(C.alignLayer(_:)), tag: $0.offset) }),
            menu("Distribute", [
                item("Horizontally", #selector(C.distributeLayers(_:)), tag: 0),
                item("Vertically", #selector(C.distributeLayers(_:)), tag: 1),
            ]),
            sep(),
            item("Flip Layer Horizontal", #selector(C.flipLayerHorizontal(_:))),
            item("Flip Layer Vertical", #selector(C.flipLayerVertical(_:))),
            sep(),
            item("Merge Down", #selector(C.mergeDown(_:)), "e"),
            item("Merge Visible", #selector(C.mergeVisibleLayers(_:)), "e", [.command, .shift]),
            item("Stamp Visible to New Layer", #selector(C.mergeVisible(_:)), "e", [.command, .option, .shift]),
            item("Flatten Image", #selector(C.flattenImage(_:))),
        ]))

        main.addItem(menu("Select", [
            item("All", #selector(NSResponder.selectAll(_:)), "a"),
            item("Deselect", #selector(C.deselect(_:)), "d"),
            item("Reselect", #selector(C.reselect(_:)), "d", [.command, .shift]),
            item("Inverse", #selector(C.invertSelection(_:)), "i", [.command, .shift]),
            sep(),
            item("Feather…", #selector(C.featherSelection(_:))),
            item("Expand…", #selector(C.expandSelection(_:))),
            item("Contract…", #selector(C.contractSelection(_:))),
            item("Refine Edge…", #selector(C.refineEdge(_:)), "r", [.command, .option]),
            sep(),
            item("From Pen Path", #selector(C.pathToSelection(_:))),
        ]))

        main.addItem(menu("Filter", Operations.filters.enumerated().map {
            item($0.element.menuTitle, #selector(C.runFilter(_:)), tag: $0.offset)
        }))

        main.addItem(menu("View", [
            item("Zoom In", #selector(C.zoomIn(_:)), "="),
            item("Zoom Out", #selector(C.zoomOut(_:)), "-"),
            item("Fit on Screen", #selector(C.zoomToFit(_:)), "0"),
            item("Actual Pixels", #selector(C.zoomActual(_:)), "1"),
            sep(),
            item("Rulers", #selector(C.toggleRulers(_:)), "r"),
            item("Guides", #selector(C.toggleGuides(_:)), ";"),
            item("Snap", #selector(C.toggleSnap(_:)), ";", [.command, .shift]),
            item("New Guide…", #selector(C.newGuide(_:))),
            item("Clear Guides", #selector(C.clearGuides(_:))),
            sep(),
            item("Hide Panels", #selector(C.togglePanels(_:))),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        let windowMenuItem = menu("Window", [
            item("Minimize", #selector(AppDelegate.minimizeFrontWindow(_:)), "m", [.command, .control]),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            sep(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        main.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenuItem.submenu
        NSApp.mainMenu = main
    }
}
