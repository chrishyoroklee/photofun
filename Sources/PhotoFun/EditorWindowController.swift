import AppKit
import UniformTypeIdentifiers
import PhotoFunCore

/// What was last copied inside the app, so "paste" can put it back where it came from.
enum InternalClipboard {
    static var changeCount = -1
    static var origin: (x: Int, y: Int)?
}

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let model: EditorModel
    let canvas: CanvasView
    var onClose: ((EditorWindowController) -> Void)?

    let scrollView = NSScrollView()
    private(set) var horizontalRuler: RulerView!
    private(set) var verticalRuler: RulerView!
    private var rulerConstraints = [NSLayoutConstraint]()
    private(set) var rulersVisible = true
    private let optionsBar = NSStackView()
    private var toolButtons = [Tool: NSButton]()
    private let statusLabel = makeLabel("")
    private let infoLabel = makeLabel("")
    let colorSwatches = ColorSwatchesView()
    private var sidePanel: NSView!
    private var sideWidth: NSLayoutConstraint!
    private(set) var panelsHidden = false
    let layersPanel: LayersPanel
    private let historyPanel: HistoryPanel
    private var statusMessage: String?
    private var didInitialFit = false
    /// Names this document's crash-recovery copy.
    var recoveryID = UUID().uuidString
    /// The model's change count when the recovery copy was last written.
    var autosavedChange = 0
    var autosaveTimer: Timer?

    init(model: EditorModel) {
        self.model = model
        self.canvas = CanvasView(model: model)
        self.layersPanel = LayersPanel(model: model)
        self.historyPanel = HistoryPanel(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 700)
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        canvas.controller = self
        layersPanel.controller = self
        buildInterface()

        model.onCanvasChanged = { [weak self] rect in
            self?.canvas.canvasChanged(rect)
            if rect == nil {
                self?.updateStatus(cursor: nil)
                self?.refreshRulers()
            }
        }
        model.onOverlayChanged = { [weak self] in self?.canvas.overlayChanged() }
        model.onStateChanged = { [weak self] in self?.stateChanged() }
        model.onColorsChanged = { [weak self] in self?.colorsChanged() }
        stateChanged()
        colorsChanged()
        selectTool(model.tool)
        window.center()
        startAutosave()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Interface construction

    private func buildInterface() {
        guard let content = window?.contentView else { return }

        // Tool palette.
        let palette = NSStackView()
        palette.orientation = .vertical
        palette.spacing = 2
        palette.alignment = .leading
        palette.edgeInsets = NSEdgeInsets(top: 6, left: 5, bottom: 6, right: 5)
        var paletteRow: NSStackView?
        for tool in Tool.allCases {
            let button = NSButton(title: "", target: self, action: #selector(toolButtonClicked(_:)))
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .regularSquare
            button.tag = tool.rawValue
            button.toolTip = tool.shortcutHint
            if let image = NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.title) {
                button.image = image
                button.imagePosition = .imageOnly
            } else {
                button.title = String(tool.title.prefix(2))
            }
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            // Two tools per row.
            if let row = paletteRow, row.arrangedSubviews.count < 2 {
                row.addArrangedSubview(button)
            } else {
                let row = NSStackView(views: [button])
                row.orientation = .horizontal
                row.spacing = 2
                palette.addArrangedSubview(row)
                paletteRow = row
            }
            toolButtons[tool] = button
        }

        // Options bar.
        optionsBar.orientation = .horizontal
        optionsBar.spacing = 8
        optionsBar.alignment = .centerY
        optionsBar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)

        // Canvas.
        let clip = CenteringClipView()
        clip.drawsBackground = true
        clip.backgroundColor = NSColor(white: 0.22, alpha: 1)
        scrollView.contentView = clip
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(white: 0.22, alpha: 1)
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        horizontalRuler = RulerView(vertical: false, canvas: canvas, controller: self)
        verticalRuler = RulerView(vertical: true, canvas: canvas, controller: self)

        // Foreground and background colours sit under the tools.
        colorSwatches.onPick = { [weak self] background in self?.pickColor(background: background) }
        colorSwatches.onSwap = { [weak self] in self?.model.swapColors() }
        colorSwatches.onReset = { [weak self] in self?.model.resetColors() }
        colorSwatches.widthAnchor.constraint(equalToConstant: ColorSwatchesView.side).isActive = true
        colorSwatches.heightAnchor.constraint(equalToConstant: ColorSwatchesView.side).isActive = true
        palette.setCustomSpacing(10, after: palette.arrangedSubviews.last ?? palette)
        palette.addArrangedSubview(colorSwatches)

        // Side panel: layers, history.
        let side = NSStackView(views: [layersPanel, historyPanel])
        sidePanel = side
        side.orientation = .vertical
        side.alignment = .leading
        side.distribution = .fill
        side.spacing = 10
        side.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        // Status bar.
        infoLabel.alignment = .right
        let status = NSStackView(views: [statusLabel, infoLabel])
        status.distribution = .fill
        status.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [palette, optionsBar, scrollView, side, status, horizontalRuler, verticalRuler] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            optionsBar.topAnchor.constraint(equalTo: content.topAnchor),
            optionsBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            optionsBar.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor),
            optionsBar.heightAnchor.constraint(equalToConstant: 36),

            palette.topAnchor.constraint(equalTo: optionsBar.bottomAnchor),
            palette.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            palette.widthAnchor.constraint(equalToConstant: 84),

            status.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 24),

            side.topAnchor.constraint(equalTo: optionsBar.bottomAnchor),
            side.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            side.bottomAnchor.constraint(equalTo: status.topAnchor),

            horizontalRuler.topAnchor.constraint(equalTo: optionsBar.bottomAnchor),
            horizontalRuler.leadingAnchor.constraint(equalTo: palette.trailingAnchor),
            horizontalRuler.trailingAnchor.constraint(equalTo: side.leadingAnchor),
            verticalRuler.topAnchor.constraint(equalTo: horizontalRuler.bottomAnchor),
            verticalRuler.leadingAnchor.constraint(equalTo: palette.trailingAnchor),
            verticalRuler.bottomAnchor.constraint(equalTo: status.topAnchor),

            scrollView.topAnchor.constraint(equalTo: horizontalRuler.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: verticalRuler.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: side.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: status.topAnchor),

            layersPanel.widthAnchor.constraint(equalToConstant: 240),
            historyPanel.widthAnchor.constraint(equalToConstant: 240),
            historyPanel.heightAnchor.constraint(equalToConstant: 190),
        ])
        sideWidth = side.widthAnchor.constraint(equalToConstant: 260)
        sideWidth.isActive = true
        rulerConstraints = [
            horizontalRuler.heightAnchor.constraint(equalToConstant: RulerView.horizontalThickness),
            verticalRuler.widthAnchor.constraint(equalToConstant: RulerView.verticalThickness),
        ]
        NSLayoutConstraint.activate(rulerConstraints)
    }

    @objc private func clipBoundsChanged(_ note: Notification) { refreshRulers() }

    func refreshRulers() {
        horizontalRuler?.needsDisplay = true
        verticalRuler?.needsDisplay = true
    }

    func setRulersVisible(_ visible: Bool) {
        rulersVisible = visible
        rulerConstraints[0].constant = visible ? RulerView.horizontalThickness : 0
        rulerConstraints[1].constant = visible ? RulerView.verticalThickness : 0
        horizontalRuler.isHidden = !visible
        verticalRuler.isHidden = !visible
        window?.layoutIfNeeded()
        refreshRulers()
    }

    private func addOption(_ view: NSView) { optionsBar.addArrangedSubview(view) }

    private func addSliderOption(_ title: String, min: Double, max: Double, value: Double, suffix: String = "",
                                 set: @escaping (Double) -> Void) {
        let valueLabel = makeLabel("\(Int(value.rounded()))\(suffix)")
        valueLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let slider = ClosureSlider(min: min, max: max, value: value) { [weak self] v in
            set(v)
            valueLabel.stringValue = "\(Int(v.rounded()))\(suffix)"
            self?.canvas.needsDisplay = true
        }
        slider.widthAnchor.constraint(equalToConstant: 110).isActive = true
        addOption(makeLabel(title + ":"))
        addOption(slider)
        addOption(valueLabel)
    }

    private func addCheckboxOption(_ title: String, checked: Bool, set: @escaping (Bool) -> Void) {
        let box = ClosureButton(checkboxTitle: title, checked: checked) {}
        box.onClick = { [unowned box] in set(box.state == .on) }
        addOption(box)
    }

    private func rebuildOptionsBar() {
        for view in optionsBar.arrangedSubviews {
            optionsBar.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let tool = model.tool
        let model = self.model
        let name = makeLabel(tool.title, size: NSFont.systemFontSize)
        name.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        addOption(name)

        func size() { addSliderOption("Size", min: 1, max: 400, value: model.options.brushSize, suffix: " px") { model.options.brushSize = $0 } }
        func hardness() { addSliderOption("Hardness", min: 0, max: 100, value: model.options.hardness * 100, suffix: "%") { model.options.hardness = $0 / 100 } }
        func opacity() { addSliderOption("Opacity", min: 1, max: 100, value: model.options.opacity * 100, suffix: "%") { model.options.opacity = $0 / 100 } }
        func tolerance() { addSliderOption("Tolerance", min: 0, max: 255, value: model.options.tolerance) { model.options.tolerance = $0 } }
        func feather() { addSliderOption("Feather", min: 0, max: 100, value: model.options.feather, suffix: " px") { model.options.feather = $0 } }
        func fillOptions() {
            addCheckboxOption("Contiguous", checked: model.options.contiguous) { model.options.contiguous = $0 }
            addCheckboxOption("Sample All Layers", checked: model.options.sampleAllLayers) { model.options.sampleAllLayers = $0 }
        }

        func pressure() {
            addCheckboxOption("Pressure: Size", checked: model.options.pressureSize) { model.options.pressureSize = $0 }
            addCheckboxOption("Opacity", checked: model.options.pressureOpacity) { model.options.pressureOpacity = $0 }
        }

        switch tool {
        case .brush, .eraser:
            size(); hardness(); opacity(); pressure()
        case .quickSelect:
            size(); tolerance()
            addCheckboxOption("Sample All Layers", checked: model.options.sampleAllLayers) { model.options.sampleAllLayers = $0 }
            addOption(makeLabel("Drag over the subject · Option subtracts", color: .secondaryLabelColor))
        case .pathEdit:
            addOption(ClosureButton(title: "Fill") { [weak self] in self?.setShapeFill(model.foreground) })
            addOption(ClosureButton(title: "No Fill") { [weak self] in self?.setShapeFill(nil) })
            addOption(ClosureButton(title: "Stroke") { [weak self] in self?.setShapeStroke(model.foreground, width: model.options.strokeWidth) })
            addOption(ClosureButton(title: "No Stroke") { [weak self] in self?.setShapeStroke(nil, width: 0) })
            addSliderOption("Width", min: 1, max: 100, value: model.options.strokeWidth, suffix: " px") { model.options.strokeWidth = $0 }
            addOption(makeLabel("Drag points · click the outline to add · Option-click converts · Delete removes", color: .secondaryLabelColor))
        case .heal:
            size(); hardness()
            addOption(makeLabel("Paint over a blemish · Option-click chooses where to copy texture from", color: .secondaryLabelColor))
        case .dodge, .burn:
            size(); hardness()
            addSliderOption("Exposure", min: 1, max: 100, value: model.options.exposure * 100, suffix: "%") { model.options.exposure = $0 / 100 }
        case .pen:
            addOption(makeLabel("Click adds corners, drag adds curves · Return fills the shape · Esc cancels", color: .secondaryLabelColor))
            addOption(ClosureButton(title: "Make Selection") { [weak self] in self?.canvas.penPathToSelection() })
        case .clone:
            size(); hardness(); opacity()
            addOption(makeLabel("Option-click sets the source", color: .secondaryLabelColor))
        case .pencil:
            size(); opacity()
        case .marqueeRect, .marqueeEllipse, .lasso:
            feather()
            addOption(makeLabel("Shift adds · Option subtracts", color: .secondaryLabelColor))
        case .wand:
            tolerance(); fillOptions(); feather()
        case .bucket:
            tolerance(); fillOptions(); opacity()
        case .gradient:
            addOption(ClosurePopUp(items: ["Linear", "Radial"], selected: model.options.gradientShape == .linear ? 0 : 1) {
                model.options.gradientShape = $0 == 0 ? .linear : .radial
            })
            addCheckboxOption("Foreground to Transparent", checked: model.options.gradientToTransparent) {
                model.options.gradientToTransparent = $0
            }
            opacity()
        case .shapeRect, .shapeEllipse:
            addCheckboxOption("Vector Layer", checked: model.options.shapeAsLayer) { model.options.shapeAsLayer = $0 }
            addCheckboxOption("Fill", checked: model.options.shapeFilled) { model.options.shapeFilled = $0 }
            addSliderOption("Stroke", min: 1, max: 100, value: model.options.strokeWidth, suffix: " px") { model.options.strokeWidth = $0 }
            opacity()
        case .shapeLine:
            addSliderOption("Width", min: 1, max: 100, value: model.options.strokeWidth, suffix: " px") { model.options.strokeWidth = $0 }
            opacity()
        case .text:
            addSliderOption("Size", min: 6, max: 400, value: model.options.fontSize, suffix: " pt") { model.options.fontSize = $0 }
            addOption(makeLabel("Click on the canvas to add text", color: .secondaryLabelColor))
        case .move:
            addCheckboxOption("Auto-Select", checked: model.options.autoSelect) { model.options.autoSelect = $0 }
            addCheckboxOption("Snap", checked: model.options.snap) { model.options.snap = $0 }
            addOption(makeLabel("Click picks the layer under the pointer · drag moves it · double-click text to edit · Command-drag moves the current layer",
                                color: .secondaryLabelColor))
        case .crop:
            addOption(makeLabel("Drag a rectangle, then press Return", color: .secondaryLabelColor))
        case .eyedropper:
            addOption(makeLabel("Click picks the foreground · Option-click the background", color: .secondaryLabelColor))
        case .hand:
            addOption(makeLabel("Drag to scroll", color: .secondaryLabelColor))
        case .zoom:
            addOption(makeLabel("Click zooms in · Option-click zooms out", color: .secondaryLabelColor))
        }
    }

    // MARK: State updates

    private func stateChanged() {
        window?.title = model.title
        window?.isDocumentEdited = model.isDirty
        layersPanel.reload()
        historyPanel.reload()
        updateStatus(cursor: nil)
        // The move tool outlines the active layer, which may just have changed.
        if model.tool == .move { canvas.needsDisplay = true }
    }

    private func colorsChanged() {
        colorSwatches.foreground = model.foreground
        colorSwatches.background = model.background
    }

    func showStatusMessage(_ message: String) {
        statusMessage = message
        statusLabel.stringValue = message
    }

    func updateStatus(cursor: CGPoint?) {
        let doc = model.document
        infoLabel.stringValue = "\(doc.width) × \(doc.height) px   \(Int((canvas.zoom * 100).rounded()))%"
        if let p = cursor {
            statusMessage = nil
            statusLabel.stringValue = "x \(Int(floor(p.x)))  y \(Int(floor(p.y)))"
        } else if statusMessage == nil {
            statusLabel.stringValue = model.tool.title
        }
    }

    func selectTool(_ tool: Tool) {
        model.tool = tool
        for (t, button) in toolButtons { button.state = t == tool ? .on : .off }
        rebuildOptionsBar()
        canvas.toolChanged()
        statusMessage = nil
        updateStatus(cursor: nil)
    }

    func adjustBrushSize(by direction: Int) {
        let size = model.options.brushSize
        let step = size < 10 ? 1.0 : (size < 50 ? 5.0 : 10.0)
        model.options.brushSize = max(1, min(400, size + Double(direction) * step))
        rebuildOptionsBar()
        canvas.needsDisplay = true
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        if let tool = Tool(rawValue: sender.tag) { selectTool(tool) }
        window?.makeFirstResponder(canvas)
    }

    /// Opens the colour picker for the foreground or background colour.
    func pickColor(background: Bool) {
        let dialog = ColorPickerDialog(initial: background ? model.background : model.foreground)
        guard let picked = dialog.run(title: background ? "Background Colour" : "Foreground Colour") else { return }
        if background { model.background = picked } else { model.foreground = picked }
        window?.makeFirstResponder(canvas)
    }

    /// Tab: hides or shows the layers and history panels.
    @objc func togglePanels(_ sender: Any?) {
        panelsHidden.toggle()
        sidePanel.isHidden = panelsHidden
        sideWidth.constant = panelsHidden ? 0 : 260
        window?.layoutIfNeeded()
        refreshRulers()
    }

    /// Number keys: the tool's opacity when it has one, otherwise the layer's.
    func setOpacityFromKey(_ fraction: Double) {
        if model.tool.hasOpacityOption {
            model.options.opacity = fraction
            rebuildOptionsBar()
        } else {
            let doc = model.document
            guard doc.activeLayer.opacity != fraction else { return }
            model.perform("Layer Opacity") { $0.layers[$0.activeIndex].opacity = fraction }
        }
    }

    func adjustBrushHardness(by direction: Int) {
        model.options.hardness = max(0, min(1, model.options.hardness + Double(direction) * 0.25))
        rebuildOptionsBar()
    }

    // MARK: Zoom

    func setZoom(_ newZoom: CGFloat, anchor: CGPoint? = nil) {
        let clip = scrollView.contentView
        let old = canvas.zoom
        let visible = clip.bounds
        let anchorDoc = anchor ?? CGPoint(x: visible.midX / old, y: visible.midY / old)
        let offset = CGPoint(x: anchorDoc.x * old - visible.minX, y: anchorDoc.y * old - visible.minY)
        canvas.setZoom(newZoom)
        let z = canvas.zoom
        let target = NSRect(origin: NSPoint(x: anchorDoc.x * z - offset.x, y: anchorDoc.y * z - offset.y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scrollView.reflectScrolledClipView(clip)
        updateStatus(cursor: nil)
        refreshRulers()
    }

    @objc func zoomIn(_ sender: Any?) { setZoom(canvas.zoom * 1.5) }
    @objc func zoomOut(_ sender: Any?) { setZoom(canvas.zoom / 1.5) }
    @objc func zoomActual(_ sender: Any?) { setZoom(1) }

    @objc func zoomToFit(_ sender: Any?) {
        let available = scrollView.contentSize
        let doc = model.document
        guard available.width > 20, available.height > 20 else { return }
        let fit = min((available.width - 40) / CGFloat(doc.width), (available.height - 40) / CGFloat(doc.height))
        setZoom(min(fit, 8))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !didInitialFit {
            didInitialFit = true
            window?.layoutIfNeeded()
            let doc = model.document
            let available = scrollView.contentSize
            if CGFloat(doc.width) > available.width - 40 || CGFloat(doc.height) > available.height - 40 {
                zoomToFit(nil)
            }
            window?.makeFirstResponder(canvas)
        }
    }

    // MARK: Closing and saving

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(model.title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(forceDialog: false)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopAutosave()
        onClose?(self)
    }

    @discardableResult
    private func save(forceDialog: Bool) -> Bool {
        var url = model.fileURL
        if forceDialog || url == nil || url?.pathExtension.lowercased() != DocumentFile.fileExtension {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [ImageCodec.documentType]
            panel.nameFieldStringValue = (model.title as NSString).deletingPathExtension + "." + DocumentFile.fileExtension
            panel.message = "Layered PhotoFun document. Use Export for PNG, JPEG, TIFF or Photoshop (PSD)."
            guard panel.runModal() == .OK, let chosen = panel.url else { return false }
            url = chosen
        }
        guard let target = url else { return false }
        do {
            try ImageCodec.save(model.document, to: target)
            model.markSaved(url: target)
            discardRecoveryCopy()
            NSDocumentController.shared.noteNewRecentDocumentURL(target)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    @objc func saveDocument(_ sender: Any?) { save(forceDialog: false) }
    @objc func saveDocumentAs(_ sender: Any?) { save(forceDialog: true) }

    @objc func exportDocument(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [ExportFormat.png.utType]
        panel.nameFieldStringValue = (model.title as NSString).deletingPathExtension
        let popup = ClosurePopUp(items: ExportFormat.allCases.map { $0.title }, selected: 0) { [weak panel] index in
            if let format = ExportFormat(rawValue: index) { panel?.allowedContentTypes = [format.utType] }
        }
        popup.controlSize = .regular
        let quality = NSSlider(value: 92, minValue: 10, maxValue: 100, target: nil, action: nil)
        quality.widthAnchor.constraint(equalToConstant: 100).isActive = true
        let dpi = NSTextField(string: "300")
        dpi.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let row = NSStackView(views: [makeLabel("Format:", size: NSFont.systemFontSize), popup,
                                      makeLabel("JPEG quality:", size: NSFont.systemFontSize), quality,
                                      makeLabel("Print dpi:", size: NSFont.systemFontSize), dpi])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        row.frame = NSRect(x: 0, y: 0, width: 640, height: 40)
        panel.accessoryView = row
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = ExportFormat(rawValue: popup.indexOfSelectedItem) ?? ExportFormat(pathExtension: url.pathExtension) ?? .png
        export(to: url, format: format, quality: quality.doubleValue / 100, dpi: Double(dpi.stringValue) ?? 300)
    }

    /// Writes the document in the given format, carrying the source photo's metadata along.
    @discardableResult
    func export(to url: URL, format: ExportFormat, quality: Double = 0.92, dpi: Double = 300) -> Bool {
        do {
            try ImageCodec.export(model.document, to: url, format: format, quality: quality,
                                  properties: model.imageProperties, dpi: max(1, dpi))
            showStatusMessage("Exported \(url.lastPathComponent)")
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    // MARK: Menu validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let doc = model.document
        switch item.action {
        case #selector(performUndo(_:)):
            item.title = model.history.undoName.map { "Undo \($0)" } ?? "Undo"
            return model.history.canUndo
        case #selector(performRedo(_:)):
            item.title = model.history.redoName.map { "Redo \($0)" } ?? "Redo"
            return model.history.canRedo
        case #selector(deselect(_:)), #selector(invertSelection(_:)), #selector(featherSelection(_:)),
             #selector(expandSelection(_:)), #selector(contractSelection(_:)), #selector(cropToSelection(_:)),
             #selector(strokeSelection(_:)):
            return doc.effectiveSelection != nil
        case #selector(deleteLayer(_:)), #selector(requestDeleteLayer(_:)):
            return canDeleteActiveLayer
        case #selector(reselect(_:)):
            return model.lastSelection != nil && doc.selection == nil
        case #selector(togglePanels(_:)):
            item.title = panelsHidden ? "Show Panels" : "Hide Panels"
            return true
        case #selector(mergeDown(_:)):
            item.title = doc.activeLayer.isGroup ? "Merge Group" : "Merge Down"
            return canMergeDown
        case #selector(moveLayerDown(_:)):
            var copy = doc
            return copy.moveLayerDown(at: doc.activeIndex) != nil
        case #selector(moveLayerUp(_:)):
            var copy = doc
            return copy.moveLayerUp(at: doc.activeIndex) != nil
        case #selector(ungroupLayers(_:)):
            return doc.activeLayer.isGroup
        case #selector(toggleClippingMask(_:)):
            item.title = doc.activeLayer.clipped ? "Release Clipping Mask" : "Create Clipping Mask"
            return doc.activeLayer.clipped || doc.canClip(at: doc.activeIndex)
        case #selector(refineEdge(_:)):
            return doc.effectiveSelection != nil
        case #selector(distributeLayers(_:)):
            return doc.siblings(of: doc.activeIndex).filter { doc.contentBounds(at: $0) != nil }.count >= 3
        case #selector(contentAwareFill(_:)):
            return doc.effectiveSelection != nil
        case #selector(toggleRulers(_:)):
            item.state = rulersVisible ? .on : .off
            return true
        case #selector(toggleGuides(_:)):
            item.state = model.options.showGuides ? .on : .off
            return true
        case #selector(toggleSnap(_:)):
            item.state = model.options.snap ? .on : .off
            return true
        case #selector(clearGuides(_:)):
            return !doc.guides.isEmpty
        case #selector(pathToSelection(_:)):
            return canvas.penAnchors.count >= 2
        case #selector(paste(_:)):
            return NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
        case #selector(addLayerMaskFromSelection(_:)):
            return doc.effectiveSelection != nil
        case #selector(deleteLayerMask(_:)):
            return doc.activeLayer.mask != nil
        case #selector(applyLayerMask(_:)):
            return doc.activeLayer.mask != nil && !doc.activeLayer.isAdjustment
        case #selector(toggleLayerMask(_:)):
            item.title = doc.activeLayer.maskEnabled ? "Disable Mask" : "Enable Mask"
            return doc.activeLayer.mask != nil
        case #selector(toggleEditMask(_:)):
            item.state = model.isEditingMask ? .on : .off
            return doc.activeLayer.mask != nil
        case #selector(editAdjustment(_:)):
            return doc.activeLayer.adjustment.map { $0.kind == .curves || !Operations.params(for: $0.kind).isEmpty } ?? false
        case #selector(editText(_:)):
            return doc.activeLayer.text != nil
        case #selector(layerStyle(_:)), #selector(rasterizeLayer(_:)),
             #selector(flipLayerHorizontal(_:)), #selector(flipLayerVertical(_:)):
            return !doc.activeLayer.isAdjustment && !doc.activeLayer.isGroup
        case #selector(freeTransform(_:)), #selector(transformLayer(_:)), #selector(alignLayer(_:)):
            return !doc.activeLayer.isAdjustment
        default:
            return true
        }
    }

    // MARK: Edit

    @objc func performUndo(_ sender: Any?) { canvas.cancelInteraction(); model.undo() }
    @objc func performRedo(_ sender: Any?) { canvas.cancelInteraction(); model.redo() }

    func requirePaintableLayer() -> Bool {
        if model.canPaintOnActiveLayer { return true }
        NSSound.beep()
        showStatusMessage(model.paintBlockedReason ?? "")
        return false
    }

    /// Merge Down works on two plain layers in the same group; on a group it merges the group.
    var canMergeDown: Bool {
        let doc = model.document
        let i = doc.activeIndex
        if doc.activeLayer.isGroup { return true }
        guard i > 0 else { return false }
        let lower = doc.layers[i - 1]
        return !lower.isGroup && !lower.isAdjustment && lower.parentID == doc.layers[i].parentID
    }

    @discardableResult
    private func copyToPasteboard(merged: Bool) -> Bool {
        guard let copied = model.document.copySelection(merged: merged),
              let png = ImageCodec.encode(copied.bitmap, format: .png) else {
            NSSound.beep()
            return false
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        InternalClipboard.changeCount = pasteboard.changeCount
        InternalClipboard.origin = (copied.x, copied.y)
        return true
    }

    @objc func copy(_ sender: Any?) { copyToPasteboard(merged: false) }
    @objc func copyMerged(_ sender: Any?) { copyToPasteboard(merged: true) }

    @objc func cut(_ sender: Any?) {
        guard requirePaintableLayer(), copyToPasteboard(merged: false) else { return }
        model.perform("Cut") { $0.clearSelection() }
    }

    @objc func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        guard let image = NSImage(pasteboard: pasteboard), let bitmap = ImageCodec.bitmap(from: image) else {
            NSSound.beep()
            return
        }
        pasteBitmap(bitmap, inPlace: pasteboard.changeCount == InternalClipboard.changeCount)
    }

    func pasteBitmap(_ bitmap: Bitmap, inPlace: Bool) {
        let origin = inPlace ? InternalClipboard.origin : nil
        let doc = model.document
        // Only reuse the original position if the pixels still land on the canvas.
        let fits = origin.map { !IntRect(x: $0.x, y: $0.y, width: bitmap.width, height: bitmap.height).intersection(doc.bounds).isEmpty } ?? false
        model.perform("Paste") { d in
            d.selection = nil
            d.paste(bitmap, atX: fits ? origin?.x : nil, y: fits ? origin?.y : nil)
        }
    }

    @objc func clearSelection(_ sender: Any?) {
        guard requirePaintableLayer() else { return }
        if model.isEditingMask {
            // Clearing a mask hides: fill it with black.
            model.performOnTarget("Clear") { $0.fill(.black) }
        } else {
            model.perform("Clear") { $0.clearSelection() }
        }
    }

    private func fill(with color: RGBA, name: String) {
        guard requirePaintableLayer() else { return }
        let paint = model.paintColor(color)
        if model.isEditingMask {
            model.performOnTarget(name) { $0.fill(paint) }
        } else {
            model.perform(name) { d in
                let selection = d.effectiveSelection
                d.layers[d.activeIndex].bitmap.fill(paint, mask: selection, opacity: 1)
            }
        }
    }

    @objc func fillForeground(_ sender: Any?) { fill(with: model.foreground, name: "Fill") }
    @objc func fillBackground(_ sender: Any?) { fill(with: model.background, name: "Fill") }

    @objc func strokeSelection(_ sender: Any?) {
        guard requirePaintableLayer(), model.document.effectiveSelection != nil,
              let input = Prompt.fields(title: "Stroke Selection", fields: [("Width (px):", "3")]),
              let width = Int(input[0]), width > 0 else { return }
        strokeSelection(width: width)
    }

    func strokeSelection(width: Int) {
        guard let selection = model.document.effectiveSelection else { return }
        let ring = selection.combined(with: selection.expanded(by: -width), mode: .subtract)
        let color = model.paintColor(model.foreground)
        model.performOnTarget("Stroke") { $0.fill(color, mask: ring, opacity: 1) }
    }

    @objc func transformLayer(_ sender: Any?) {
        guard model.moveBlockedReason == nil,
              let input = Prompt.fields(title: "Transform", message: "Scales and rotates the layer, or the selected pixels.",
                                        fields: [("Width (%):", "100"), ("Height (%):", "100"), ("Rotate (°):", "0")]),
              let sx = Double(input[0]), let sy = Double(input[1]), let angle = Double(input[2]), sx > 0, sy > 0 else { return }
        transformLayer(scaleX: sx / 100, scaleY: sy / 100, degrees: angle)
    }

    func transformLayer(scaleX: Double, scaleY: Double, degrees: Double) {
        guard model.moveBlockedReason == nil else { NSSound.beep(); return }
        model.perform("Transform") { d in
            let index = d.activeIndex
            if let selection = d.effectiveSelection, !d.layers[index].isGroup {
                let layer = d.layers[index].bitmap
                let floating = layer.masked(by: selection)
                guard let box = floating.contentBounds() else { return }
                let px = Double(box.x) + Double(box.width) / 2, py = Double(box.y) + Double(box.height) / 2
                var hole = layer
                hole.clear(mask: selection)
                hole.draw(floating.transformed(scaleX: scaleX, scaleY: scaleY, degrees: degrees, pivotX: px, pivotY: py), atX: 0, y: 0)
                d.layers[index].bitmap = hole
                d.selection = nil
            } else {
                // Whole layers (and groups) go through the document so shapes and placed images stay sharp.
                guard let box = d.contentBounds(at: index) else { return }
                let affine = Affine.scaleRotate(scaleX: scaleX, scaleY: scaleY, degrees: degrees,
                                                pivotX: Double(box.x) + Double(box.width) / 2,
                                                pivotY: Double(box.y) + Double(box.height) / 2)
                for i in d.blockRange(at: index) { d.transformLayer(at: i, by: affine) }
            }
        }
    }

    // MARK: Select

    override func selectAll(_ sender: Any?) {
        model.performOverlay("Select All") { $0.selection = Mask(width: $0.width, height: $0.height, fill: 255) }
    }

    @objc func deselect(_ sender: Any?) {
        guard let current = model.document.selection else { return }
        model.lastSelection = current
        model.performOverlay("Deselect") { $0.selection = nil }
    }

    /// Brings back the selection that was last removed with Deselect.
    @objc func reselect(_ sender: Any?) {
        let doc = model.document
        guard let last = model.lastSelection, last.width == doc.width, last.height == doc.height else { NSSound.beep(); return }
        model.performOverlay("Reselect") { $0.selection = last }
    }

    /// Selects everything that is not transparent on a layer (Command-click its thumbnail).
    func loadSelection(fromLayer index: Int) {
        let doc = model.document
        guard doc.layers.indices.contains(index), !doc.layers[index].isGroup, !doc.layers[index].isAdjustment else { NSSound.beep(); return }
        let mask = Mask(alphaOf: doc.layers[index].bitmap)
        model.performOverlay("Load Selection") { $0.selection = mask.isEmpty ? nil : mask }
    }

    @objc func selectLayerAbove(_ sender: Any?) {
        let doc = model.document
        if doc.activeIndex + 1 < doc.layers.count { model.setActiveLayer(doc.activeIndex + 1) }
    }

    @objc func selectLayerBelow(_ sender: Any?) {
        let doc = model.document
        if doc.activeIndex > 0 { model.setActiveLayer(doc.activeIndex - 1) }
    }

    @objc func invertSelection(_ sender: Any?) {
        model.performOverlay("Inverse") { d in
            let inverted = (d.selection ?? Mask(width: d.width, height: d.height)).inverted()
            d.selection = inverted.isEmpty ? nil : inverted
        }
    }

    private func modifySelection(_ name: String, prompt: String, defaultValue: String, _ transform: @escaping (Mask, Double) -> Mask) {
        guard model.document.effectiveSelection != nil,
              let input = Prompt.fields(title: name, fields: [(prompt, defaultValue)]),
              let amount = Double(input[0]), amount > 0 else { return }
        model.performOverlay(name) { d in
            guard let selection = d.selection else { return }
            let result = transform(selection, amount)
            d.selection = result.isEmpty ? nil : result
        }
    }

    @objc func featherSelection(_ sender: Any?) {
        modifySelection("Feather", prompt: "Radius (px):", defaultValue: "5") { $0.feathered(radius: $1) }
    }

    @objc func expandSelection(_ sender: Any?) {
        modifySelection("Expand", prompt: "By (px):", defaultValue: "4") { $0.expanded(by: Int($1.rounded())) }
    }

    @objc func contractSelection(_ sender: Any?) {
        modifySelection("Contract", prompt: "By (px):", defaultValue: "4") { $0.expanded(by: -Int($1.rounded())) }
    }

    // MARK: Image

    @objc func imageSize(_ sender: Any?) {
        let doc = model.document
        guard let input = Prompt.fields(title: "Image Size", message: "Resamples the whole image. Leave one field empty to keep proportions.",
                                        fields: [("Width (px):", "\(doc.width)"), ("Height (px):", "\(doc.height)")]) else { return }
        var w = Int(input[0]), h = Int(input[1])
        if w == nil, let hv = h { w = Int((Double(hv) * Double(doc.width) / Double(doc.height)).rounded()) }
        if h == nil, let wv = w { h = Int((Double(wv) * Double(doc.height) / Double(doc.width)).rounded()) }
        guard let nw = w, let nh = h, nw > 0, nh > 0, nw <= 20000, nh <= 20000 else { NSSound.beep(); return }
        model.perform("Image Size") { $0.resizeImage(width: nw, height: nh) }
    }

    @objc func canvasSize(_ sender: Any?) {
        let doc = model.document
        let anchors: [(String, CanvasAnchor)] = [
            ("Center", .center), ("Top Left", .topLeft), ("Top", .top), ("Top Right", .topRight), ("Left", .left),
            ("Right", .right), ("Bottom Left", .bottomLeft), ("Bottom", .bottom), ("Bottom Right", .bottomRight),
        ]
        let popup = NSPopUpButton(frame: NSRect(x: 118, y: 0, width: 180, height: 26), pullsDown: false)
        popup.addItems(withTitles: anchors.map { $0.0 })
        let label = makeLabel("Anchor:", size: NSFont.systemFontSize)
        label.alignment = .right
        label.frame = NSRect(x: 0, y: 4, width: 110, height: 20)
        let extra = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        extra.addSubview(label)
        extra.addSubview(popup)
        guard let input = Prompt.fields(title: "Canvas Size", message: "Changes the canvas without scaling the image.",
                                        fields: [("Width (px):", "\(doc.width)"), ("Height (px):", "\(doc.height)")], accessory: extra),
              let nw = Int(input[0]), let nh = Int(input[1]), nw > 0, nh > 0, nw <= 20000, nh <= 20000 else { return }
        let anchor = anchors[max(0, popup.indexOfSelectedItem)].1
        model.perform("Canvas Size") { $0.resizeCanvas(width: nw, height: nh, anchor: anchor) }
    }

    @objc func cropToSelection(_ sender: Any?) {
        guard let box = model.document.effectiveSelection?.bounds() else { return }
        model.perform("Crop") { $0.crop(to: box) }
    }

    @objc func rotateCanvasCW(_ sender: Any?) { model.perform("Rotate 90° CW") { $0.rotate(quarterTurns: 1) } }
    @objc func rotateCanvasCCW(_ sender: Any?) { model.perform("Rotate 90° CCW") { $0.rotate(quarterTurns: 3) } }
    @objc func rotateCanvas180(_ sender: Any?) { model.perform("Rotate 180°") { $0.rotate(quarterTurns: 2) } }
    @objc func flipCanvasHorizontal(_ sender: Any?) { model.perform("Flip Canvas Horizontal") { $0.flipHorizontally() } }
    @objc func flipCanvasVertical(_ sender: Any?) { model.perform("Flip Canvas Vertical") { $0.flipVertically() } }

    // MARK: Adjustments and filters

    @objc func runAdjustment(_ sender: NSMenuItem) {
        guard Operations.adjustments.indices.contains(sender.tag) else { return }
        run(Operations.adjustments[sender.tag], interactive: true)
    }

    @objc func runFilter(_ sender: NSMenuItem) {
        guard Operations.filters.indices.contains(sender.tag) else { return }
        run(Operations.filters[sender.tag], interactive: true)
    }

    func run(_ operation: LayerOperation, interactive: Bool) {
        guard requirePaintableLayer() else { return }
        let original = model.document
        let model = self.model
        let onMask = model.isEditingMask
        func preview(_ values: [Double]) {
            var doc = original
            if onMask {
                doc.modifyActiveMask { operation.apply(&$0, values) }
            } else {
                doc.modifyActiveLayer { operation.apply(&$0, values) }
            }
            model.setDocumentLive(doc)
        }
        let defaults = operation.params.map { $0.value }
        if operation.kind == .curves && interactive {
            let dialog = CurvesDialog(channels: Adjustment(kind: .curves).curveChannels) { preview(Adjustment.curves(channels: $0).values) }
            if let channels = dialog.run(title: operation.name) {
                preview(Adjustment.curves(channels: channels).values)
                model.commit(operation.name)
            } else {
                model.setDocumentLive(original)
            }
            return
        }
        if operation.params.isEmpty || !interactive {
            preview(defaults)
            model.commit(operation.name)
            return
        }
        let dialog = SliderDialog(params: operation.params) { preview($0) }
        if let values = dialog.run(title: operation.name) {
            preview(values)
            model.commit(operation.name)
        } else {
            model.setDocumentLive(original)
        }
    }

    // MARK: Layers

    @objc func newLayer(_ sender: Any?) { model.perform("New Layer") { $0.addLayer() } }

    @objc func duplicateLayer(_ sender: Any?) {
        model.perform("Duplicate Layer") { $0.duplicateLayer(at: $0.activeIndex) }
    }

    /// Stands in for the confirmation dialog when set (used by the self-test).
    var confirmDeleteOverride: ((Layer) -> Bool)?

    var canDeleteActiveLayer: Bool {
        let doc = model.document
        return doc.layers.count > doc.blockRange(at: doc.activeIndex).count
    }

    /// What the Delete key, the layers panel's bin button and the menu do: asks first, then deletes.
    @objc func requestDeleteLayer(_ sender: Any?) {
        let doc = model.document
        guard canDeleteActiveLayer else {
            NSSound.beep()
            showStatusMessage("The only layer cannot be deleted.")
            return
        }
        let layer = doc.activeLayer
        if let answer = confirmDeleteOverride {
            if answer(layer) { deleteLayer(sender) }
            return
        }
        let alert = NSAlert()
        alert.messageText = layer.isGroup ? "Delete the group “\(layer.name)” and everything in it?" : "Delete the layer “\(layer.name)”?"
        alert.informativeText = "You can bring it back with Undo."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        deleteLayer(sender)
    }

    /// Deletes the selected layer straight away.
    @objc func deleteLayer(_ sender: Any?) {
        let doc = model.document
        guard canDeleteActiveLayer else { NSSound.beep(); return }
        model.perform(doc.activeLayer.isGroup ? "Delete Group" : "Delete Layer") { $0.deleteLayer(at: $0.activeIndex) }
    }

    @objc func mergeDown(_ sender: Any?) {
        guard canMergeDown else { NSSound.beep(); return }
        if model.document.activeLayer.isGroup {
            model.perform("Merge Group") { $0.mergeGroup(at: $0.activeIndex) }
        } else {
            model.perform("Merge Down") { $0.mergeDown(at: $0.activeIndex) }
        }
    }

    @objc func mergeVisible(_ sender: Any?) { model.perform("Stamp Visible") { $0.mergeVisibleToNewLayer() } }

    @objc func mergeVisibleLayers(_ sender: Any?) {
        var copy = model.document
        guard copy.mergeVisible() else { NSSound.beep(); return }
        model.perform("Merge Visible") { $0 = copy }
    }
    @objc func flattenImage(_ sender: Any?) { model.perform("Flatten Image") { $0.flatten() } }

    /// Steps the layer (or group) up the stack; at a group's edge it moves into or out of the group.
    @objc func moveLayerUp(_ sender: Any?) {
        var probe = model.document
        guard probe.moveLayerUp(at: probe.activeIndex) != nil else { NSSound.beep(); return }
        model.perform("Move Layer Up") { $0.moveLayerUp(at: $0.activeIndex) }
    }

    @objc func moveLayerDown(_ sender: Any?) {
        var probe = model.document
        guard probe.moveLayerDown(at: probe.activeIndex) != nil else { NSSound.beep(); return }
        model.perform("Move Layer Down") { $0.moveLayerDown(at: $0.activeIndex) }
    }

    @objc func flipLayerHorizontal(_ sender: Any?) {
        guard requirePaintableLayer() else { return }
        model.perform("Flip Layer Horizontal") { d in
            let i = d.activeIndex
            d.layers[i].bitmap = d.layers[i].bitmap.flippedHorizontally()
            d.layers[i].mask = d.layers[i].mask?.mapped { $0.flippedHorizontally() }
        }
    }

    @objc func flipLayerVertical(_ sender: Any?) {
        guard requirePaintableLayer() else { return }
        model.perform("Flip Layer Vertical") { d in
            let i = d.activeIndex
            d.layers[i].bitmap = d.layers[i].bitmap.flippedVertically()
            d.layers[i].mask = d.layers[i].mask?.mapped { $0.flippedVertically() }
        }
    }

    // MARK: Free transform

    @objc func freeTransform(_ sender: Any?) {
        if canvas.beginFreeTransform() { window?.makeFirstResponder(canvas) }
    }

    // MARK: Layer masks

    @objc func addLayerMask(_ sender: Any?) {
        model.perform("Add Layer Mask") { $0.layers[$0.activeIndex].mask = Mask(width: $0.width, height: $0.height, fill: 255) }
        model.setEditingMask(true)
    }

    @objc func addLayerMaskFromSelection(_ sender: Any?) {
        guard let selection = model.document.effectiveSelection else { NSSound.beep(); return }
        model.perform("Add Layer Mask") { d in
            d.layers[d.activeIndex].mask = selection
            d.layers[d.activeIndex].maskEnabled = true
            d.selection = nil
        }
    }

    @objc func deleteLayerMask(_ sender: Any?) {
        guard model.document.activeLayer.mask != nil else { NSSound.beep(); return }
        model.perform("Delete Layer Mask") { $0.layers[$0.activeIndex].mask = nil }
    }

    /// Bakes the mask into the layer's transparency.
    @objc func applyLayerMask(_ sender: Any?) {
        let layer = model.document.activeLayer
        guard let mask = layer.mask, !layer.isAdjustment else { NSSound.beep(); return }
        model.perform("Apply Layer Mask") { d in
            let i = d.activeIndex
            let text = d.layers[i].text
            if d.layers[i].maskEnabled { d.layers[i].bitmap = d.layers[i].bitmap.masked(by: mask) }
            d.layers[i].mask = nil
            d.layers[i].maskEnabled = true
            if !layer.maskEnabled { d.layers[i].text = text }
        }
    }

    @objc func toggleLayerMask(_ sender: Any?) {
        guard model.document.activeLayer.mask != nil else { NSSound.beep(); return }
        let enabled = !model.document.activeLayer.maskEnabled
        model.perform(enabled ? "Enable Layer Mask" : "Disable Layer Mask") { $0.layers[$0.activeIndex].maskEnabled = enabled }
    }

    @objc func toggleEditMask(_ sender: Any?) {
        guard model.document.activeLayer.mask != nil else { NSSound.beep(); return }
        model.setEditingMask(!model.isEditingMask)
    }

    // MARK: Adjustment layers

    @objc func newAdjustmentLayer(_ sender: NSMenuItem) {
        guard Operations.adjustments.indices.contains(sender.tag), let kind = Operations.adjustments[sender.tag].kind else { return }
        addAdjustmentLayer(kind, interactive: true)
    }

    func addAdjustmentLayer(_ kind: Adjustment.Kind, values: [Double]? = nil, interactive: Bool) {
        let params = Operations.params(for: kind)
        let original = model.document
        let model = self.model
        func preview(_ v: [Double]) {
            var doc = original
            doc.addAdjustmentLayer(Adjustment(kind: kind, values: v))
            model.setDocumentLive(doc)
        }
        let name = "\(kind.displayName) Layer"
        if kind == .curves && interactive {
            let dialog = CurvesDialog(channels: Adjustment(kind: .curves).curveChannels) { preview(Adjustment.curves(channels: $0).values) }
            if let channels = dialog.run(title: "New Curves Layer") {
                preview(Adjustment.curves(channels: channels).values)
                model.commit(name)
            } else {
                model.setDocumentLive(original)
            }
            return
        }
        if params.isEmpty || !interactive {
            preview(values ?? params.map { $0.value })
            model.commit(name)
            return
        }
        let dialog = SliderDialog(params: params) { preview($0) }
        if let chosen = dialog.run(title: "New \(kind.displayName) Layer") {
            preview(chosen)
            model.commit(name)
        } else {
            model.setDocumentLive(original)
        }
    }

    @objc func editAdjustment(_ sender: Any?) {
        guard let adjustment = model.document.activeLayer.adjustment else { NSSound.beep(); return }
        var params = Operations.params(for: adjustment.kind)
        guard !params.isEmpty || adjustment.kind == .curves else { return }
        for i in params.indices where i < adjustment.values.count { params[i].value = adjustment.values[i] }
        let original = model.document
        let model = self.model
        func preview(_ v: [Double]) {
            var doc = original
            doc.layers[doc.activeIndex].adjustment = Adjustment(kind: adjustment.kind, values: v)
            model.setDocumentLive(doc)
        }
        if adjustment.kind == .curves {
            let dialog = CurvesDialog(channels: adjustment.curveChannels) { preview(Adjustment.curves(channels: $0).values) }
            if let channels = dialog.run(title: "Curves") {
                preview(Adjustment.curves(channels: channels).values)
                model.commit("Edit Curves")
            } else {
                model.setDocumentLive(original)
            }
            return
        }
        let dialog = SliderDialog(params: params) { preview($0) }
        if let chosen = dialog.run(title: adjustment.kind.displayName) {
            preview(chosen)
            model.commit("Edit \(adjustment.kind.displayName)")
        } else {
            model.setDocumentLive(original)
        }
    }

    // MARK: Layer style

    @objc func layerStyle(_ sender: Any?) {
        guard !model.document.activeLayer.isAdjustment, !model.document.activeLayer.isGroup else { NSSound.beep(); return }
        let original = model.document
        let model = self.model
        let dialog = LayerStyleDialog(style: original.activeLayer.style, defaultColor: model.foreground) { style in
            var doc = original
            doc.layers[doc.activeIndex].style = style
            model.setDocumentLive(doc)
        }
        if let style = dialog.run() {
            model.setDocumentLive(original)
            if style != original.activeLayer.style { setLayerStyle(style) }
        } else {
            model.setDocumentLive(original)
        }
    }

    func setLayerStyle(_ style: LayerStyle) {
        model.perform("Layer Style") { $0.layers[$0.activeIndex].style = style }
    }

    @objc func rasterizeLayer(_ sender: Any?) {
        guard !model.document.activeLayer.isAdjustment, !model.document.activeLayer.isGroup else { NSSound.beep(); return }
        model.perform("Rasterize Layer") { $0.rasterizeLayer(at: $0.activeIndex) }
    }

    // MARK: Text

    /// The text tool edits a text layer when you click on one, and otherwise starts a new one.
    func textToolClicked(at point: CGPoint) {
        let doc = model.document
        let x = Int(floor(point.x)), y = Int(floor(point.y))
        for index in doc.layers.indices.reversed() {
            let layer = doc.layers[index]
            guard layer.visible, !layer.locked, let text = layer.text,
                  let box = layer.bitmap.contentBounds(), box.insetBy(-4).contains(x: x, y: y) else { continue }
            promptForText(existing: text, layerIndex: index, at: point)
            return
        }
        promptForText(existing: nil, layerIndex: nil, at: point)
    }

    /// Opens the text under a point for editing; false if there is none there.
    func editText(at point: CGPoint) -> Bool {
        let doc = model.document
        guard let index = doc.layerIndex(atX: Int(floor(point.x)), y: Int(floor(point.y))),
              let text = doc.layers[index].text, !doc.layers[index].locked else { return false }
        model.setActiveLayer(index)
        promptForText(existing: text, layerIndex: index, at: point)
        return true
    }

    @objc func editText(_ sender: Any?) {
        let doc = model.document
        guard let text = doc.activeLayer.text else { NSSound.beep(); return }
        promptForText(existing: text, layerIndex: doc.activeIndex, at: CGPoint(x: text.x, y: text.y))
    }

    private func promptForText(existing: TextContent?, layerIndex: Int?, at point: CGPoint) {
        let dialog = TextDialog(existing: existing, defaultSize: model.options.fontSize, color: existing?.color ?? model.foreground)
        guard var content = dialog.run(title: existing == nil ? "Add Text" : "Edit Text",
                                       okTitle: existing == nil ? "Add" : "Update"), !content.string.isEmpty else { return }
        content.x = existing?.x ?? Double(point.x)
        content.y = existing?.y ?? Double(point.y)
        model.options.fontSize = content.fontSize
        setText(content, layerIndex: layerIndex)
    }

    /// Creates a text layer, or re-renders an existing one when `layerIndex` is given.
    func setText(_ content: TextContent, layerIndex: Int?) {
        let doc = model.document
        guard let bitmap = ImageCodec.renderText(content, width: doc.width, height: doc.height) else { return }
        let name = String(content.string.prefix(24))
        if let index = layerIndex, doc.layers.indices.contains(index) {
            model.perform("Edit Text") { d in
                // Keep a custom layer name; follow the text if the name was still the automatic one.
                let automatic = d.layers[index].text.map { String($0.string.prefix(24)) }
                d.layers[index].bitmap = bitmap
                d.layers[index].text = content
                if d.layers[index].name == automatic { d.layers[index].name = name }
            }
        } else {
            model.perform("Text") { d in
                d.activeIndex = d.layers.count - 1
                let index = d.addLayer(name: name, bitmap: bitmap)
                d.layers[index].text = content
            }
        }
    }

    func addText(_ text: String, size: Double, at point: CGPoint) {
        setText(TextContent(string: text, fontSize: size, color: model.foreground, x: Double(point.x), y: Double(point.y)),
                layerIndex: nil)
    }
}
