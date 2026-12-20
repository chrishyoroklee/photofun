import AppKit
import PhotoFunCore

final class ClosureTextField: NSTextField {
    var onCommit: ((String) -> Void)?

    convenience init(text: String, onCommit: @escaping (String) -> Void) {
        self.init(string: text)
        isBordered = false
        drawsBackground = false
        isEditable = true
        font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        lineBreakMode = .byTruncatingTail
        cell?.usesSingleLineMode = true
        self.onCommit = onCommit
        target = self
        action = #selector(textCommitted)
    }

    @objc private func textCommitted() { onCommit?(stringValue) }
}

/// A table that reports the Delete key, so a selected layer can be removed from the keyboard.
final class DeleteKeyTableView: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if plain, event.keyCode == 51 || event.keyCode == 117, let onDelete = onDelete {
            onDelete()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: Layers

final class LayersPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: EditorModel
    let table = DeleteKeyTableView()
    private var blendPopUp: ClosurePopUp!
    private var opacitySlider: ClosureSlider!
    private var opacityLabel = makeLabel("100%")
    private var lockCheckbox: ClosureButton!
    private var isReloading = false

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    weak var controller: EditorWindowController?
    /// Layer indices shown as rows, top layer first; layers inside collapsed groups are left out.
    private(set) var rows = [Int]()

    private func layerIndex(forRow row: Int) -> Int { rows.indices.contains(row) ? rows[row] : -1 }

    private func rebuildRows() {
        let doc = model.document
        rows = doc.layers.indices.reversed().filter { !doc.isHiddenByCollapsedGroup($0) }
    }

    private func build() {
        let header = makeLabel("LAYERS", size: 10, color: .secondaryLabelColor)

        blendPopUp = ClosurePopUp(items: BlendMode.allCases.map { $0.displayName }, selected: 0) { [weak self] index in
            guard let self = self else { return }
            let mode = BlendMode.allCases[index]
            guard mode != self.model.document.activeLayer.blendMode else { return }
            self.model.perform("Blend Mode") { $0.layers[$0.activeIndex].blendMode = mode }
        }
        opacitySlider = ClosureSlider(min: 0, max: 100, value: 100) { [weak self] value in
            self?.opacityChanged(value)
        }
        lockCheckbox = ClosureButton(checkboxTitle: "Lock", checked: false) { [weak self] in
            guard let self = self else { return }
            let locked = self.lockCheckbox.state == .on
            self.model.perform(locked ? "Lock Layer" : "Unlock Layer") { $0.layers[$0.activeIndex].locked = locked }
        }
        opacityLabel.alignment = .right

        let opacityRow = NSStackView(views: [makeLabel("Opacity"), opacitySlider, opacityLabel])
        opacityRow.spacing = 6
        opacityLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        let modeRow = NSStackView(views: [blendPopUp, lockCheckbox])
        modeRow.spacing = 6

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("layer"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 40
        table.onDelete = { [weak self] in self?.controller?.requestDeleteLayer(nil) }
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        func button(_ title: String, _ tip: String, _ selector: Selector) -> NSButton {
            let b = NSButton(title: title, target: nil, action: selector)
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            b.toolTip = tip
            return b
        }
        // Icon buttons, so the whole row fits the panel's width.
        func iconButton(_ symbol: String, _ fallback: String, _ tip: String, _ selector: Selector) -> NSButton {
            let b = button(fallback, tip, selector)
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
                b.image = image
                b.imagePosition = .imageOnly
            }
            b.setAccessibilityLabel(tip)
            return b
        }
        let buttons = NSStackView(views: [
            iconButton("plus", "+", "New Layer", #selector(EditorWindowController.newLayer(_:))),
            iconButton("folder", "Grp", "Group Layer (wraps the selected layer in a group)", #selector(EditorWindowController.groupLayers(_:))),
            iconButton("plus.square.on.square", "Dup", "Duplicate Layer", #selector(EditorWindowController.duplicateLayer(_:))),
            iconButton("arrow.up", "↑", "Move Layer Up", #selector(EditorWindowController.moveLayerUp(_:))),
            iconButton("arrow.down", "↓", "Move Layer Down", #selector(EditorWindowController.moveLayerDown(_:))),
            iconButton("arrow.down.to.line", "Mrg", "Merge Down", #selector(EditorWindowController.mergeDown(_:))),
            iconButton("trash", "Del", "Delete Layer (Delete key)", #selector(EditorWindowController.requestDeleteLayer(_:))),
        ])
        buttons.spacing = 2

        let stack = NSStackView(views: [header, modeRow, opacityRow, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            opacityRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
    }

    private func opacityChanged(_ value: Double) {
        var doc = model.document
        doc.layers[doc.activeIndex].opacity = value / 100
        opacityLabel.stringValue = "\(Int(value.rounded()))%"
        model.setDocumentLive(doc)
        // Record one undo step when the drag ends rather than one per tick.
        let type = NSApp.currentEvent?.type
        if type != .leftMouseDragged && type != .leftMouseDown {
            model.commit("Layer Opacity")
        }
    }

    func reload() {
        isReloading = true
        rebuildRows()
        table.reloadData()
        let doc = model.document
        // If the active layer sits inside a collapsed group, highlight the group that hides it.
        var shown = doc.activeIndex
        while !rows.contains(shown), let parent = doc.layers[shown].parentID, let g = doc.index(ofLayerID: parent) { shown = g }
        if let row = rows.firstIndex(of: shown) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        let layer = doc.activeLayer
        blendPopUp.selectItem(at: BlendMode.allCases.firstIndex(of: layer.blendMode) ?? 0)
        opacitySlider.doubleValue = layer.opacity * 100
        opacityLabel.stringValue = "\(Int((layer.opacity * 100).rounded()))%"
        lockCheckbox.state = layer.locked ? .on : .off
        isReloading = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// A clickable thumbnail; the highlighted one is what the tools paint on.
    private func thumbnailButton(image: NSImage?, highlighted: Bool, tip: String, onClick: @escaping () -> Void) -> NSButton {
        let button = ClosureButton(title: "", onClick: onClick)
        button.isBordered = false
        button.image = image
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = tip
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor(white: 0.9, alpha: 1).cgColor
        button.layer?.borderColor = (highlighted ? NSColor.controlAccentColor : NSColor.gray).cgColor
        button.layer?.borderWidth = highlighted ? 2 : 0.5
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 40).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return button
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let index = layerIndex(forRow: row)
        guard model.document.layers.indices.contains(index) else { return nil }
        let layer = model.document.layers[index]
        let isActive = index == model.document.activeIndex
        let editingMask = isActive && model.isEditingMask
        let cell = NSView()

        let eye = ClosureButton(checkboxTitle: "", checked: layer.visible) { [weak self] in
            guard let self = self, self.model.document.layers.indices.contains(index) else { return }
            let visible = !self.model.document.layers[index].visible
            self.model.perform(visible ? "Show Layer" : "Hide Layer") { $0.layers[index].visible = visible }
        }
        eye.toolTip = "Show or hide this layer"

        let layerImage: NSImage?
        if layer.isGroup {
            layerImage = NSImage(systemSymbolName: "folder", accessibilityDescription: "Group")
        } else if layer.isAdjustment {
            layerImage = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Adjustment layer")
        } else {
            // Sampled straight from the layer's storage, so packed layers are not unpacked for a preview.
            layerImage = ImageCodec.thumbnail(of: layer.thumbnail(maxSide: 64), maxSide: 64)
        }
        let thumb = thumbnailButton(image: layerImage, highlighted: isActive && !editingMask,
                                    tip: layer.isGroup ? "Group" : (layer.isAdjustment ? "Adjustment layer"
                                        : "Paint on the layer · Command-click selects its contents")) { [weak self] in
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true, !layer.isGroup, !layer.isAdjustment {
                self?.controller?.loadSelection(fromLayer: index)
            } else {
                self?.model.selectLayer(index, editMask: false)
            }
        }
        var views: [NSView] = [eye]
        if layer.clipped {
            let arrow = makeLabel("↳", size: NSFont.systemFontSize)
            arrow.toolTip = "Clipped to the layer below"
            views.append(arrow)
        }
        if layer.isGroup {
            let disclosure = ClosureButton(title: layer.collapsed ? "▸" : "▾") { [weak self] in
                self?.controller?.toggleGroupCollapsed(at: index)
            }
            disclosure.isBordered = false
            disclosure.toolTip = layer.collapsed ? "Show the group's layers" : "Hide the group's layers"
            disclosure.widthAnchor.constraint(equalToConstant: 14).isActive = true
            views.append(disclosure)
        }
        views.append(thumb)
        if let mask = layer.mask {
            let maskThumb = thumbnailButton(image: ImageCodec.thumbnail(of: mask.bitmap, maxSide: 64), highlighted: editingMask,
                                            tip: "Paint on the layer mask (black hides, white shows)") { [weak self] in
                self?.model.selectLayer(index, editMask: true)
            }
            maskThumb.alphaValue = layer.maskEnabled ? 1 : 0.35
            views.append(maskThumb)
        }

        let name = ClosureTextField(text: layer.name) { [weak self] text in
            guard let self = self, self.model.document.layers.indices.contains(index) else { return }
            let cleaned = text.trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty, cleaned != self.model.document.layers[index].name else { return }
            self.model.perform("Rename Layer") { $0.layers[index].name = cleaned }
        }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(name)

        var badges = [String]()
        if layer.text != nil { badges.append("T") }
        if layer.shape != nil { badges.append("vec") }
        if layer.smart != nil { badges.append("img") }
        if !layer.style.isEmpty { badges.append("fx") }
        if layer.locked { badges.append("🔒") }
        let badge = makeLabel(badges.joined(separator: " "), size: 10, color: .secondaryLabelColor)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(badge)

        let rowStack = NSStackView(views: views)
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 5
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowStack)
        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4 + CGFloat(model.document.depth(of: index)) * 14),
            rowStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            rowStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, table.selectedRow >= 0 else { return }
        let index = layerIndex(forRow: table.selectedRow)
        if index >= 0 { model.setActiveLayer(index) }
    }
}

// MARK: History

final class HistoryPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: EditorModel
    private let table = NSTableView()
    private var isReloading = false

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        let header = makeLabel("HISTORY", size: 10, color: .secondaryLabelColor)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 20
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let stack = NSStackView(views: [header, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func reload() {
        isReloading = true
        table.reloadData()
        let row = model.history.index
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        isReloading = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.history.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard model.history.entries.indices.contains(row) else { return nil }
        let label = makeLabel(model.history.entries[row].name,
                              color: row > model.history.index ? .tertiaryLabelColor : .labelColor)
        let cell = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, table.selectedRow >= 0 else { return }
        model.jumpHistory(to: table.selectedRow)
    }
}
