import AppKit
import PhotoFunCore

// Groups, alignment, guides, placing images and content-aware fill.
extension EditorWindowController {
    // MARK: Groups

    @objc func newGroup(_ sender: Any?) { model.perform("New Group") { $0.addGroup() } }

    /// Wraps the active layer (or group) in a new group.
    @objc func groupLayers(_ sender: Any?) { model.perform("Group Layer") { $0.groupLayer(at: $0.activeIndex) } }

    @objc func ungroupLayers(_ sender: Any?) {
        guard model.document.activeLayer.isGroup else { NSSound.beep(); return }
        model.perform("Ungroup") { $0.ungroup(at: $0.activeIndex) }
    }

    func toggleGroupCollapsed(at index: Int) {
        guard model.document.layers.indices.contains(index), model.document.layers[index].isGroup else { return }
        model.performOverlay(model.document.layers[index].collapsed ? "Expand Group" : "Collapse Group") {
            $0.layers[index].collapsed.toggle()
        }
    }

    // MARK: Align and distribute

    static let alignEdges: [(title: String, edge: AlignEdge)] = [
        ("Left Edges", .left), ("Horizontal Centers", .horizontalCenter), ("Right Edges", .right),
        ("Top Edges", .top), ("Vertical Centers", .verticalCenter), ("Bottom Edges", .bottom),
    ]

    /// Aligns the active layer or group to the selection, or to the canvas when nothing is selected.
    @objc func alignLayer(_ sender: NSMenuItem) {
        guard EditorWindowController.alignEdges.indices.contains(sender.tag) else { return }
        align(EditorWindowController.alignEdges[sender.tag].edge)
    }

    func align(_ edge: AlignEdge) {
        if let reason = model.moveBlockedReason {
            NSSound.beep()
            showStatusMessage(reason)
            return
        }
        model.perform("Align") { $0.alignLayer(at: $0.activeIndex, edge) }
    }

    /// Spaces the active layer and its siblings evenly (tag 0 horizontally, 1 vertically).
    @objc func distributeLayers(_ sender: NSMenuItem) { distribute(horizontally: sender.tag == 0) }

    func distribute(horizontally: Bool) {
        let doc = model.document
        // Locked layers stay put, and so does anything that fills the canvas (a background has nowhere to go).
        let siblings = doc.siblings(of: doc.activeIndex).filter {
            guard !doc.layers[$0].locked, let box = doc.contentBounds(at: $0) else { return false }
            return box != doc.bounds
        }
        guard siblings.count >= 3 else { NSSound.beep(); return }
        model.perform(horizontally ? "Distribute Horizontally" : "Distribute Vertically") {
            $0.distributeLayers(siblings, horizontally: horizontally)
        }
    }

    // MARK: Guides, rulers, snapping

    @objc func toggleRulers(_ sender: Any?) { setRulersVisible(!rulersVisible) }

    @objc func toggleGuides(_ sender: Any?) {
        model.options.showGuides.toggle()
        canvas.needsDisplay = true
    }

    @objc func toggleSnap(_ sender: Any?) {
        model.options.snap.toggle()
        if model.tool == .move { selectTool(.move) }
    }

    @objc func newGuide(_ sender: Any?) {
        let popup = NSPopUpButton(frame: NSRect(x: 118, y: 0, width: 180, height: 26), pullsDown: false)
        popup.addItems(withTitles: ["Vertical", "Horizontal"])
        let label = makeLabel("Orientation:", size: NSFont.systemFontSize)
        label.alignment = .right
        label.frame = NSRect(x: 0, y: 4, width: 110, height: 20)
        let extra = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        extra.addSubview(label)
        extra.addSubview(popup)
        guard let input = Prompt.fields(title: "New Guide", fields: [("Position (px):", "0")], accessory: extra),
              let position = Int(input[0]) else { return }
        addGuide(vertical: popup.indexOfSelectedItem == 0, position: position)
    }

    func addGuide(vertical: Bool, position: Int) {
        let limit = vertical ? model.document.width : model.document.height
        guard position >= 0, position <= limit else { NSSound.beep(); return }
        model.options.showGuides = true
        model.performOverlay("Add Guide") { $0.guides.append(Guide(vertical: vertical, position: position)) }
    }

    @objc func clearGuides(_ sender: Any?) {
        guard !model.document.guides.isEmpty else { return }
        model.performOverlay("Clear Guides") { $0.guides = [] }
    }

    @objc func pathToSelection(_ sender: Any?) { canvas.penPathToSelection() }

    // MARK: Placing images

    @objc func placeImage(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "The image is added as a layer that can be scaled repeatedly without losing quality."
        guard panel.runModal() == .OK else { return }
        placeFiles(panel.urls, at: nil)
    }

    /// Adds image files as placed layers (centred on `point`, or on the canvas), then starts a free transform.
    func placeFiles(_ urls: [URL], at point: CGPoint?) {
        var placed = 0
        for url in urls {
            let bitmap = (ImageCodec.isRAW(url) ? ImageCodec.developRAW(url) : nil) ?? ImageCodec.loadImage(from: url)
            guard let image = bitmap else {
                showStatusMessage("“\(url.lastPathComponent)” could not be opened as an image.")
                continue
            }
            place(image, name: (url.lastPathComponent as NSString).deletingPathExtension, at: point)
            placed += 1
        }
        if placed == 0 { NSSound.beep(); return }
        selectTool(.move)
        if placed == 1, canvas.beginFreeTransform() { window?.makeFirstResponder(canvas) }
    }

    func place(_ image: Bitmap, name: String, at point: CGPoint?) {
        model.perform("Place Image") { d in
            d.selection = nil
            let index = d.placeImage(image, name: name)
            // Move the fitted image so its centre sits where it was dropped.
            if let p = point, let box = d.contentBounds(at: index) {
                d.moveLayerContent(at: index, dx: Int(p.x.rounded()) - (box.x + box.width / 2),
                                   dy: Int(p.y.rounded()) - (box.y + box.height / 2))
            }
        }
    }

    // MARK: Retouching

    /// Replaces the selected area with matching texture from nearby.
    @objc func contentAwareFill(_ sender: Any?) {
        guard requirePaintableLayer(), let selection = model.document.effectiveSelection else { NSSound.beep(); return }
        model.performOnTarget("Content-Aware Fill") { $0 = $0.contentAwareFilled(region: selection) }
    }

    /// Destructive curves on the active layer (also what the Curves dialog applies).
    func applyCurves(_ channels: [[CurvePoint]]) {
        guard requirePaintableLayer() else { return }
        let adjustment = Adjustment.curves(channels: channels)
        model.performOnTarget("Curves") { adjustment.apply(to: &$0) }
    }
}

// MARK: Rulers

/// A ruler along the top or left of the canvas. Dragging out of it creates a guide.
final class RulerView: NSView {
    static let horizontalThickness: CGFloat = 18
    static let verticalThickness: CGFloat = 30

    let vertical: Bool
    private weak var canvas: CanvasView?
    private weak var controller: EditorWindowController?

    init(vertical: Bool, canvas: CanvasView, controller: EditorWindowController) {
        self.vertical = vertical
        self.canvas = canvas
        self.controller = controller
        super.init(frame: .zero)
        toolTip = "Drag onto the canvas to add a guide"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Where document coordinate 0 falls along this ruler.
    private var originOffset: CGFloat {
        guard let canvas = canvas else { return 0 }
        let p = convert(canvas.convert(NSPoint.zero, to: nil), from: nil)
        return vertical ? p.y : p.x
    }

    /// Spacing of labelled ticks in document pixels, chosen so labels never crowd.
    static func majorStep(zoom: CGFloat) -> CGFloat {
        let steps: [CGFloat] = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000]
        return steps.first { $0 * zoom >= 56 } ?? 10000
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        (vertical ? NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
            : NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1)).fill()
        guard let canvas = canvas else { return }
        let zoom = canvas.zoom
        let major = RulerView.majorStep(zoom: zoom)
        let minor = major >= 10 ? major / 10 : (major >= 5 ? major / 5 : major)
        let origin = originOffset
        let length = vertical ? bounds.height : bounds.width
        let thickness = vertical ? bounds.width : bounds.height
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        NSColor.tertiaryLabelColor.setFill()
        var value = (-origin / zoom / minor).rounded(.down) * minor
        while origin + value * zoom <= length {
            let position = (origin + value * zoom).rounded()
            let isMajor = abs((value / major).rounded() - value / major) < 1e-6
            let tick: CGFloat = isMajor ? thickness : 4
            if vertical {
                NSRect(x: thickness - tick, y: position, width: tick, height: 1).fill()
            } else {
                NSRect(x: position, y: thickness - tick, width: 1, height: tick).fill()
            }
            if isMajor {
                let label = NSAttributedString(string: String(Int(value)), attributes: attributes)
                label.draw(at: vertical ? NSPoint(x: 2, y: position + 1) : NSPoint(x: position + 3, y: 1))
            }
            value += minor
        }
    }

    // Dragging from the top ruler pulls out a horizontal guide; from the left ruler a vertical one.
    private func guide(for event: NSEvent) -> Guide? {
        guard let canvas = canvas else { return nil }
        let p = canvas.convert(event.locationInWindow, from: nil)
        let position = Int(((vertical ? p.x : p.y) / canvas.zoom).rounded())
        return Guide(vertical: vertical, position: position)
    }

    override func mouseDown(with event: NSEvent) {
        canvas?.previewGuide = guide(for: event)
    }

    override func mouseDragged(with event: NSEvent) {
        canvas?.previewGuide = guide(for: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let canvas = canvas else { return }
        canvas.previewGuide = nil
        guard let g = guide(for: event) else { return }
        let limit = vertical ? canvas.model.document.width : canvas.model.document.height
        if g.position >= 0 && g.position <= limit { controller?.addGuide(vertical: g.vertical, position: g.position) }
    }
}

// MARK: Curves

/// A tone-curve editor: click to add a point, drag to move it, drag it out of the box to remove it.
final class CurveEditorView: NSView {
    static let identity = [CurvePoint(x: 0, y: 0), CurvePoint(x: 255, y: 255)]

    /// Point lists for the combined RGB curve, then red, green and blue.
    private(set) var channels: [[CurvePoint]]
    var channel = 0 { didSet { needsDisplay = true } }
    var onChange: (() -> Void)?
    private var dragIndex: Int?
    private let inset: CGFloat = 8

    init(channels: [[CurvePoint]]) {
        var filled = channels
        while filled.count < 4 { filled.append([]) }
        self.channels = filled.map { $0.count >= 2 ? $0.sorted { $0.x < $1.x } : CurveEditorView.identity }
        super.init(frame: NSRect(x: 0, y: 0, width: 272, height: 272))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The curves with untouched channels left empty, as an adjustment stores them.
    var result: [[CurvePoint]] { channels.map { $0 == CurveEditorView.identity ? [] : $0 } }

    private var plot: NSRect { bounds.insetBy(dx: inset, dy: inset) }

    private func viewPoint(_ p: CurvePoint) -> NSPoint {
        NSPoint(x: plot.minX + CGFloat(p.x) / 255 * plot.width, y: plot.minY + CGFloat(p.y) / 255 * plot.height)
    }

    private func curvePoint(_ p: NSPoint) -> CurvePoint {
        CurvePoint(x: Double(max(0, min(255, (p.x - plot.minX) / plot.width * 255))),
                   y: Double(max(0, min(255, (p.y - plot.minY) / plot.height * 255))))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        plot.fill()
        NSColor.separatorColor.setStroke()
        let grid = NSBezierPath()
        for i in 0...4 {
            let f = CGFloat(i) / 4
            grid.move(to: NSPoint(x: plot.minX + f * plot.width, y: plot.minY))
            grid.line(to: NSPoint(x: plot.minX + f * plot.width, y: plot.maxY))
            grid.move(to: NSPoint(x: plot.minX, y: plot.minY + f * plot.height))
            grid.line(to: NSPoint(x: plot.maxX, y: plot.minY + f * plot.height))
        }
        grid.move(to: NSPoint(x: plot.minX, y: plot.minY))
        grid.line(to: NSPoint(x: plot.maxX, y: plot.maxY))
        grid.lineWidth = 0.5
        grid.stroke()

        let colors: [NSColor] = [.labelColor, .systemRed, .systemGreen, .systemBlue]
        colors[min(3, max(0, channel))].setStroke()
        let lut = Curve.lut(channels[channel])
        let line = NSBezierPath()
        for v in 0...255 {
            let p = viewPoint(CurvePoint(x: Double(v), y: Double(lut[v])))
            if v == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        line.lineWidth = 1.5
        line.stroke()
        for p in channels[channel] {
            let c = viewPoint(p)
            let dot = NSBezierPath(rect: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
            NSColor.textBackgroundColor.setFill()
            dot.fill()
            dot.stroke()
        }
    }

    /// Adds a point (or moves the one already at that input level) and returns its index.
    @discardableResult
    func setPoint(_ point: CurvePoint) -> Int {
        var points = channels[channel]
        if let existing = points.firstIndex(where: { abs($0.x - point.x) < 1 }) {
            points[existing].y = point.y
            channels[channel] = points
            return existing
        }
        let index = points.firstIndex { $0.x > point.x } ?? points.count
        points.insert(point, at: index)
        channels[channel] = points
        return index
    }

    func reset() {
        channels[channel] = CurveEditorView.identity
        needsDisplay = true
        onChange?()
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let points = channels[channel]
        if let hit = points.firstIndex(where: { hypot(viewPoint($0).x - location.x, viewPoint($0).y - location.y) <= 8 }) {
            dragIndex = hit
        } else {
            dragIndex = setPoint(curvePoint(location))
        }
        needsDisplay = true
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let index = dragIndex, channels[channel].indices.contains(index) else { return }
        let location = convert(event.locationInWindow, from: nil)
        var points = channels[channel]
        // Pulling a point well outside the box removes it (two points always remain).
        if points.count > 2 && !bounds.insetBy(dx: -24, dy: -24).contains(location) {
            points.remove(at: index)
            channels[channel] = points
            dragIndex = nil
        } else {
            var p = curvePoint(location)
            // A point cannot pass its neighbours.
            if index > 0 { p.x = max(p.x, points[index - 1].x + 1) }
            if index < points.count - 1 { p.x = min(p.x, points[index + 1].x - 1) }
            points[index] = p
            channels[channel] = points
        }
        needsDisplay = true
        onChange?()
    }

    override func mouseUp(with event: NSEvent) { dragIndex = nil }
}

/// Modal curves editor with live preview.
final class CurvesDialog: NSObject {
    let editor: CurveEditorView
    private let onChange: ([[CurvePoint]]) -> Void
    private var pending: DispatchWorkItem?

    init(channels: [[CurvePoint]], onChange: @escaping ([[CurvePoint]]) -> Void) {
        self.editor = CurveEditorView(channels: channels)
        self.onChange = onChange
        super.init()
        editor.onChange = { [weak self] in self?.schedule() }
    }

    private func schedule() {
        // Coalesce rapid dragging so large images stay responsive.
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.onChange(self.editor.result)
        }
        pending = item
        RunLoop.main.perform(inModes: [.modalPanel, .default, .eventTracking]) {
            if !item.isCancelled { item.perform() }
        }
    }

    func makeView() -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 272, height: 310))
        editor.setFrameOrigin(NSPoint(x: 0, y: 0))
        container.addSubview(editor)
        let popup = ClosurePopUp(items: ["RGB", "Red", "Green", "Blue"], selected: 0) { [weak self] in self?.editor.channel = $0 }
        popup.controlSize = .regular
        popup.frame = NSRect(x: 8, y: 280, width: 110, height: 26)
        let reset = ClosureButton(title: "Reset Channel") { [weak self] in self?.editor.reset() }
        reset.frame = NSRect(x: 150, y: 278, width: 114, height: 28)
        container.addSubview(popup)
        container.addSubview(reset)
        return container
    }

    /// Returns the four point lists, or nil if cancelled.
    func run(title: String) -> [[CurvePoint]]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Click the curve to add a point, drag to shape it, drag a point away to remove it."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = makeView()
        onChange(editor.result)
        let response = alert.runModal()
        pending?.cancel()
        return response == .alertFirstButtonReturn ? editor.result : nil
    }
}

// MARK: Text

/// Rich text editor for text layers: fonts, sizes, styles and colours can vary within the text,
/// and an optional width makes it wrap as a paragraph.
final class TextDialog: NSObject {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
    private let families = ["System"] + NSFontManager.shared.availableFontFamilies
    private var familyPopUp: ClosurePopUp!
    private let sizeField = NSTextField(string: "")
    private let widthField = NSTextField(string: "")
    private let alignment = NSSegmentedControl(labels: ["Left", "Center", "Right", "Justify"], trackingMode: .selectOne,
                                               target: nil, action: nil)
    private var colorWell: ClosureColorWell!
    private let existing: TextContent?

    init(existing: TextContent?, defaultSize: Double, color: RGBA) {
        self.existing = existing
        super.init()
        let size = existing?.fontSize ?? defaultSize
        let base = TextContent(string: existing?.string ?? "", fontName: existing?.fontName, fontSize: size, color: color,
                               x: 0, y: 0, rtf: existing?.rtf, alignment: existing?.alignment, lineSpacing: existing?.lineSpacing)
        textView.isRichText = true
        textView.allowsUndo = true
        textView.usesFontPanel = true
        textView.textStorage?.setAttributedString(ImageCodec.attributedString(for: base))
        textView.typingAttributes = [
            .font: ImageCodec.font(family: existing?.fontName, size: CGFloat(size)),
            .foregroundColor: color.nsColor,
        ]
        // Typed against a neutral background so pale and dark colours are both readable.
        textView.backgroundColor = NSColor(white: 0.5, alpha: 1)
        sizeField.stringValue = String(Int(size.rounded()))
        widthField.stringValue = existing?.boxWidth.map { String(Int($0.rounded())) } ?? ""
        widthField.placeholderString = "none"
        alignment.selectedSegment = min(3, max(0, existing?.alignment ?? 0))
    }

    /// The characters a control acts on: the selection, or everything when nothing is selected.
    private var targetRange: NSRange {
        let selected = textView.selectedRange()
        return selected.length > 0 ? selected : NSRange(location: 0, length: textView.textStorage?.length ?? 0)
    }

    private func modifyFonts(_ change: (NSFont) -> NSFont) {
        guard let storage = textView.textStorage else { return }
        let range = targetRange
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range, options: []) { value, sub, _ in
            let font = (value as? NSFont) ?? NSFont.systemFont(ofSize: 24)
            storage.addAttribute(.font, value: change(font), range: sub)
        }
        storage.endEditing()
        if let current = textView.typingAttributes[.font] as? NSFont {
            textView.typingAttributes[.font] = change(current)
        }
    }

    func setFamily(_ family: String?) {
        modifyFonts { font in
            if let family = family { return NSFontManager.shared.convert(font, toFamily: family) }
            return NSFont.systemFont(ofSize: font.pointSize)
        }
    }

    func setSize(_ size: Double) {
        let clamped = CGFloat(max(4, min(2000, size)))
        modifyFonts { NSFontManager.shared.convert($0, toSize: clamped) }
    }

    func toggleTrait(_ trait: NSFontTraitMask) {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let first = storage.attribute(.font, at: targetRange.location, effectiveRange: nil) as? NSFont
        let has = first.map { NSFontManager.shared.traits(of: $0).contains(trait) } ?? false
        modifyFonts { has ? NSFontManager.shared.convert($0, toNotHaveTrait: trait) : NSFontManager.shared.convert($0, toHaveTrait: trait) }
    }

    func setColor(_ color: NSColor) {
        textView.textStorage?.addAttribute(.foregroundColor, value: color, range: targetRange)
        textView.typingAttributes[.foregroundColor] = color
    }

    func makeView() -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]

        familyPopUp = ClosurePopUp(items: families, selected: 0) { [weak self] index in
            guard let self = self else { return }
            self.setFamily(index > 0 ? self.families[index] : nil)
        }
        if let name = existing?.fontName, let i = families.firstIndex(of: name) { familyPopUp.selectItem(at: i) }
        familyPopUp.controlSize = .regular
        familyPopUp.widthAnchor.constraint(equalToConstant: 150).isActive = true
        sizeField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let apply = ClosureButton(title: "Set") { [weak self] in
            guard let self = self, let size = Double(self.sizeField.stringValue) else { return }
            self.setSize(size)
        }
        let bold = ClosureButton(title: "B") { [weak self] in self?.toggleTrait(.boldFontMask) }
        bold.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        let italic = ClosureButton(title: "I") { [weak self] in self?.toggleTrait(.italicFontMask) }
        let firstColor = (textView.textStorage.flatMap { $0.length > 0 ? $0.attribute(.foregroundColor, at: 0, effectiveRange: nil) : nil } as? NSColor)
            ?? (textView.typingAttributes[.foregroundColor] as? NSColor) ?? .black
        colorWell = ClosureColorWell(color: firstColor) { [weak self] in self?.setColor($0) }
        let styleRow = NSStackView(views: [familyPopUp, makeLabel("Size:", size: NSFont.systemFontSize), sizeField, apply, bold, italic, colorWell])
        styleRow.spacing = 6
        widthField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let layoutRow = NSStackView(views: [alignment, makeLabel("Wrap width (px):", size: NSFont.systemFontSize), widthField])
        layoutRow.spacing = 6

        let hint = makeLabel("Style buttons apply to the selected text, or to all of it when nothing is selected.",
                             color: .secondaryLabelColor)
        let stack = NSStackView(views: [styleRow, scroll, layoutRow, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 420, height: 250)
        scroll.widthAnchor.constraint(equalToConstant: 420).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        return stack
    }

    /// What the dialog currently describes (position is filled in by the caller).
    func content() -> TextContent? {
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        let full = NSRange(location: 0, length: storage.length)
        // Alignment applies to the whole text.
        let paragraph = NSMutableParagraphStyle()
        let alignments: [NSTextAlignment] = [.left, .center, .right, .justified]
        paragraph.alignment = alignments[min(3, max(0, alignment.selectedSegment))]
        if let spacing = existing?.lineSpacing, spacing > 0 { paragraph.lineHeightMultiple = CGFloat(spacing) }
        storage.addAttribute(.paragraphStyle, value: paragraph, range: full)

        var fontRange = NSRange(), colorRange = NSRange()
        let font = (storage.attribute(.font, at: 0, longestEffectiveRange: &fontRange, in: full) as? NSFont) ?? NSFont.systemFont(ofSize: 24)
        let color = (storage.attribute(.foregroundColor, at: 0, longestEffectiveRange: &colorRange, in: full) as? NSColor) ?? .black
        let uniform = fontRange.length == full.length && colorRange.length == full.length
        let isSystem = font.familyName == NSFont.systemFont(ofSize: 12).familyName
        var content = TextContent(string: storage.string, fontName: isSystem ? nil : font.fontName,
                                  fontSize: Double(font.pointSize), color: RGBA(nsColor: color), x: 0, y: 0)
        // Mixed styling is kept as rich text; uniform text stays plain so it exports as real text.
        if !uniform { content.rtf = storage.rtf(from: full, documentAttributes: [:]) }
        if let width = Double(widthField.stringValue), width > 0 { content.boxWidth = width }
        content.alignment = alignment.selectedSegment > 0 ? alignment.selectedSegment : nil
        content.lineSpacing = existing?.lineSpacing
        return content
    }

    func run(title: String, okTitle: String) -> TextContent? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: okTitle)
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = makeView()
        alert.window.initialFirstResponder = textView
        let response = alert.runModal()
        NSColorPanel.shared.orderOut(nil)
        NSFontPanel.shared.orderOut(nil)
        return response == .alertFirstButtonReturn ? content() : nil
    }
}

// MARK: Camera RAW

/// Develop settings for a camera RAW file, with a live preview.
final class RawDialog: NSObject {
    private let url: URL
    private(set) var settings = RawSettings()
    private let preview = NSImageView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
    private var pending: DispatchWorkItem?

    init(url: URL) {
        self.url = url
        super.init()
        if let wb = ImageCodec.rawWhiteBalance(url) {
            settings.temperature = wb.temperature
            settings.tint = wb.tint
        }
    }

    private func refresh() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, let bitmap = ImageCodec.developRAW(self.url, settings: self.settings, maxSide: 960) else { return }
            self.preview.image = ImageCodec.nsImage(from: bitmap)
        }
        pending = item
        RunLoop.main.perform(inModes: [.modalPanel, .default, .eventTracking]) {
            if !item.isCancelled { item.perform() }
        }
    }

    func makeView() -> NSView {
        let rows: [(String, Double, Double, Double, (Double) -> Void)] = [
            ("Exposure", -3, 3, settings.exposure, { [weak self] in self?.settings.exposure = $0 }),
            ("Temperature", 2000, 12000, settings.temperature ?? 5500, { [weak self] in self?.settings.temperature = $0 }),
            ("Tint", -150, 150, settings.tint ?? 0, { [weak self] in self?.settings.tint = $0 }),
            ("Contrast boost", 0, 1, settings.boost, { [weak self] in self?.settings.boost = $0 }),
            ("Shadows", -1, 1, settings.shadows, { [weak self] in self?.settings.shadows = $0 }),
            ("Sharpness", 0, 1, settings.sharpness, { [weak self] in self?.settings.sharpness = $0 }),
            ("Noise reduction", 0, 1, settings.noiseReduction, { [weak self] in self?.settings.noiseReduction = $0 }),
        ]
        let rowHeight: CGFloat = 26
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 330 + CGFloat(rows.count) * rowHeight))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setFrameOrigin(NSPoint(x: 0, y: container.frame.height - 320))
        container.addSubview(preview)
        for (i, row) in rows.enumerated() {
            let y = container.frame.height - 330 - CGFloat(i + 1) * rowHeight + 4
            let label = makeLabel(row.0, size: NSFont.systemFontSize)
            label.alignment = .right
            label.frame = NSRect(x: 0, y: y, width: 120, height: 20)
            let set = row.4
            let slider = ClosureSlider(min: row.1, max: row.2, value: row.3) { [weak self] value in
                set(value)
                self?.refresh()
            }
            slider.frame = NSRect(x: 128, y: y, width: 340, height: 20)
            container.addSubview(label)
            container.addSubview(slider)
        }
        return container
    }

    /// Returns the chosen settings, or nil if cancelled.
    func run() -> RawSettings? {
        let alert = NSAlert()
        alert.messageText = "Develop “\(url.lastPathComponent)”"
        alert.informativeText = "These settings are applied once, when the RAW file is opened."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = makeView()
        refresh()
        let response = alert.runModal()
        pending?.cancel()
        return response == .alertFirstButtonReturn ? settings : nil
    }
}
