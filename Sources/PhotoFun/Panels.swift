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

// MARK: Layers

final class LayersPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: EditorModel
    private let table = NSTableView()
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

    /// Table rows run top layer first; the document stores layers bottom first.
    private func layerIndex(forRow row: Int) -> Int { model.document.layers.count - 1 - row }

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
        let buttons = NSStackView(views: [
            button("+", "New Layer", #selector(EditorWindowController.newLayer(_:))),
            button("Dup", "Duplicate Layer", #selector(EditorWindowController.duplicateLayer(_:))),
            button("↑", "Move Layer Up", #selector(EditorWindowController.moveLayerUp(_:))),
            button("↓", "Move Layer Down", #selector(EditorWindowController.moveLayerDown(_:))),
            button("Merge", "Merge Down", #selector(EditorWindowController.mergeDown(_:))),
            button("−", "Delete Layer", #selector(EditorWindowController.deleteLayer(_:))),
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
        table.reloadData()
        let doc = model.document
        let row = doc.layers.count - 1 - doc.activeIndex
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        let layer = doc.activeLayer
        blendPopUp.selectItem(at: BlendMode.allCases.firstIndex(of: layer.blendMode) ?? 0)
        opacitySlider.doubleValue = layer.opacity * 100
        opacityLabel.stringValue = "\(Int((layer.opacity * 100).rounded()))%"
        lockCheckbox.state = layer.locked ? .on : .off
        isReloading = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.document.layers.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let index = layerIndex(forRow: row)
        guard model.document.layers.indices.contains(index) else { return nil }
        let layer = model.document.layers[index]
        let cell = NSView()

        let eye = ClosureButton(checkboxTitle: "", checked: layer.visible) { [weak self] in
            guard let self = self, self.model.document.layers.indices.contains(index) else { return }
            let visible = !self.model.document.layers[index].visible
            self.model.perform(visible ? "Show Layer" : "Hide Layer") { $0.layers[index].visible = visible }
        }
        eye.toolTip = "Show or hide this layer"

        let thumb = NSImageView()
        thumb.image = ImageCodec.thumbnail(of: layer.bitmap, maxSide: 64)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.backgroundColor = NSColor(white: 0.9, alpha: 1).cgColor
        thumb.layer?.borderColor = NSColor.gray.cgColor
        thumb.layer?.borderWidth = 0.5

        let name = ClosureTextField(text: layer.name + (layer.locked ? "  🔒" : "")) { [weak self] text in
            guard let self = self, self.model.document.layers.indices.contains(index) else { return }
            let cleaned = text.replacingOccurrences(of: "🔒", with: "").trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty, cleaned != self.model.document.layers[index].name else { return }
            self.model.perform("Rename Layer") { $0.layers[index].name = cleaned }
        }

        for view in [eye, thumb, name] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            eye.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            eye.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            thumb.leadingAnchor.constraint(equalTo: eye.trailingAnchor, constant: 4),
            thumb.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 44),
            thumb.heightAnchor.constraint(equalToConstant: 32),
            name.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 6),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, table.selectedRow >= 0 else { return }
        model.setActiveLayer(layerIndex(forRow: table.selectedRow))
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
