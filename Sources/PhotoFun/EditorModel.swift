import AppKit
import PhotoFunCore

enum Tool: Int, CaseIterable {
    case move, marqueeRect, marqueeEllipse, lasso, wand, quickSelect, crop, eyedropper
    case brush, pencil, eraser, clone, heal, dodge, burn, bucket, gradient
    case shapeRect, shapeEllipse, shapeLine, pen, pathEdit, text, hand, zoom

    var title: String {
        switch self {
        case .move: return "Move"
        case .marqueeRect: return "Rectangular Marquee"
        case .marqueeEllipse: return "Elliptical Marquee"
        case .lasso: return "Lasso"
        case .wand: return "Magic Wand"
        case .quickSelect: return "Quick Selection"
        case .pathEdit: return "Edit Path"
        case .crop: return "Crop"
        case .eyedropper: return "Eyedropper"
        case .brush: return "Brush"
        case .pencil: return "Pencil"
        case .eraser: return "Eraser"
        case .clone: return "Clone Stamp"
        case .heal: return "Healing Brush"
        case .dodge: return "Dodge"
        case .burn: return "Burn"
        case .pen: return "Pen"
        case .bucket: return "Paint Bucket"
        case .gradient: return "Gradient"
        case .shapeRect: return "Rectangle"
        case .shapeEllipse: return "Ellipse"
        case .shapeLine: return "Line"
        case .text: return "Text"
        case .hand: return "Hand"
        case .zoom: return "Zoom"
        }
    }

    /// Single-key shortcut. Tools that share a key are cycled with Shift, as in Photoshop.
    var key: String {
        switch self {
        case .move: return "v"
        case .marqueeRect, .marqueeEllipse: return "m"
        case .lasso: return "l"
        case .quickSelect, .wand: return "w"
        case .crop: return "c"
        case .eyedropper: return "i"
        case .heal: return "j"
        case .brush, .pencil: return "b"
        case .clone: return "s"
        case .eraser: return "e"
        case .gradient, .bucket: return "g"
        case .dodge, .burn: return "o"
        case .pen: return "p"
        case .text: return "t"
        case .pathEdit: return "a"
        case .shapeRect, .shapeEllipse, .shapeLine: return "u"
        case .hand: return "h"
        case .zoom: return "z"
        }
    }

    /// The tools sharing a shortcut key, in cycling order.
    static func group(forKey key: String) -> [Tool] {
        let order: [Tool] = [.move, .marqueeRect, .marqueeEllipse, .lasso, .quickSelect, .wand, .crop, .eyedropper,
                             .heal, .brush, .pencil, .clone, .eraser, .gradient, .bucket, .dodge, .burn,
                             .pen, .text, .pathEdit, .shapeRect, .shapeEllipse, .shapeLine, .hand, .zoom]
        return order.filter { $0.key == key }
    }

    /// Text for the tool's tooltip, e.g. "Brush (B)" or "Pencil (B, Shift-B cycles)".
    var shortcutHint: String {
        Tool.group(forKey: key).count > 1 ? "\(title) (\(key.uppercased()), Shift-\(key.uppercased()) cycles)"
                                          : "\(title) (\(key.uppercased()))"
    }

    /// Tools whose options include an opacity, which the number keys set.
    var hasOpacityOption: Bool {
        switch self {
        case .brush, .pencil, .eraser, .clone, .bucket, .gradient, .shapeRect, .shapeEllipse, .shapeLine: return true
        default: return false
        }
    }

    var symbolName: String {
        switch self {
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .marqueeRect: return "rectangle.dashed"
        case .marqueeEllipse: return "circle.dashed"
        case .lasso: return "lasso"
        case .wand: return "wand.and.stars"
        case .quickSelect: return "paintbrush"
        case .pathEdit: return "point.topleft.down.curvedto.point.bottomright.up"
        case .crop: return "crop"
        case .eyedropper: return "eyedropper"
        case .brush: return "paintbrush.pointed"
        case .pencil: return "pencil"
        case .eraser: return "eraser"
        case .clone: return "doc.on.doc"
        case .heal: return "bandage"
        case .dodge: return "sun.max"
        case .burn: return "flame"
        case .pen: return "pencil.tip"
        case .bucket: return "drop.fill"
        case .gradient: return "square.lefthalf.filled"
        case .shapeRect: return "rectangle"
        case .shapeEllipse: return "circle"
        case .shapeLine: return "line.diagonal"
        case .text: return "textformat"
        case .hand: return "hand.raised"
        case .zoom: return "magnifyingglass"
        }
    }

    var usesBrush: Bool {
        switch self {
        case .brush, .pencil, .eraser, .clone, .heal, .dodge, .burn, .quickSelect: return true
        default: return false
        }
    }
}

struct ToolOptions {
    var brushSize: Double = 24
    var hardness: Double = 0.8
    var opacity: Double = 1
    var tolerance: Double = 32
    var contiguous = true
    var sampleAllLayers = false
    var feather: Double = 0
    var gradientShape: GradientShape = .linear
    var gradientToTransparent = false
    var shapeFilled = true
    var strokeWidth: Double = 4
    var fontSize: Double = 48
    /// Rectangle and ellipse tools make vector shape layers instead of painting pixels.
    var shapeAsLayer = true
    /// Strength of the dodge and burn tools.
    var exposure: Double = 0.5
    var snap = true
    var showGuides = true
    /// The move tool selects the layer under the pointer when you click (Command-click does the opposite).
    var autoSelect = true
    /// With a pen tablet, pressure controls the brush size and/or how strongly it paints.
    var pressureSize = true
    var pressureOpacity = false
}

/// Editing state for one open document: the image, its undo history and the current tool setup.
final class EditorModel {
    private(set) var document: Document
    let history: History
    /// All visible layers flattened; kept up to date incrementally.
    private(set) var composite: Bitmap

    var foreground = RGBA.black { didSet { onColorsChanged?() } }
    var background = RGBA.white { didSet { onColorsChanged?() } }
    var tool: Tool = .brush { didSet { lastToolForKey[tool.key] = tool } }
    /// The tool last used from each group of tools sharing a shortcut key.
    private(set) var lastToolForKey = [String: Tool]()
    /// The selection that was last removed, for Select ▸ Reselect.
    var lastSelection: Mask?
    var options = ToolOptions()
    var fileURL: URL?
    var title: String
    private(set) var isDirty = false
    /// Goes up with every change to the document; autosave uses it to tell whether there is anything new.
    private(set) var changeCount = 0
    /// Camera and file metadata (EXIF, GPS, IPTC…) of the opened image, written back on export.
    var imageProperties: [CFString: Any]?

    /// Pixels changed; nil means everything (possibly including the canvas size).
    var onCanvasChanged: ((IntRect?) -> Void)?
    /// Layers, history, title or dirty flag changed.
    var onStateChanged: (() -> Void)?
    var onColorsChanged: (() -> Void)?
    /// Something drawn over the image changed (selection outline, guides) but no pixels did.
    var onOverlayChanged: (() -> Void)?

    /// Called before a change that should not land in the middle of an on-canvas interaction
    /// (the canvas uses it to apply a pending free transform first).
    var beforeExternalChange: (() -> Void)?

    private var outlineCache: [OutlineSegment]?
    private var editingMaskFlag = false
    /// Greyscale working copy of the mask being painted, kept for the duration of a stroke.
    private var maskScratch: Bitmap?

    init(document: Document, title: String, historyName: String = "New") {
        self.document = document
        self.title = title
        self.history = History(initial: document, name: historyName)
        self.composite = document.flattenedBitmap()
        self.document.packInactiveLayers()
    }

    /// Changes the selection without recording history (used while a selection is being dragged out).
    func setSelectionLive(_ mask: Mask?) {
        document.selection = mask
        outlineCache = nil
        onOverlayChanged?()
    }

    /// Marks a document as having unsaved changes without adding an undo step (a recovered document).
    func markUnsaved() {
        isDirty = true
        changeCount += 1
        onStateChanged?()
    }

    // MARK: Document mutation

    /// Replaces the document without recording history (used for live previews).
    /// `dirty` limits the redraw to the part of the picture that can have changed.
    func setDocumentLive(_ newDocument: Document, dirty: IntRect? = nil) {
        let sizeChanged = newDocument.width != document.width || newDocument.height != document.height
        document = newDocument
        outlineCache = nil
        maskScratch = nil
        if sizeChanged {
            composite = document.flattenedBitmap()
            onCanvasChanged?(nil)
        } else if let rect = dirty {
            let r = rect.intersection(document.bounds)
            if !r.isEmpty { document.composite(into: &composite, rect: r) }
            onCanvasChanged?(r)
        } else {
            document.composite(into: &composite)
            onCanvasChanged?(nil)
        }
    }

    /// Applies a change that touches no pixels (selection, guides, names) as one undo step,
    /// without recompositing the picture.
    func performOverlay(_ name: String, _ body: (inout Document) -> Void) {
        beforeExternalChange?()
        body(&document)
        outlineCache = nil
        onOverlayChanged?()
        commit(name)
    }

    /// The largest distance any layer's effects reach beyond its pixels.
    var maxStyleMargin: Int { document.layers.map { $0.style.margin }.max() ?? 0 }

    /// Edits the paint target (the active layer's pixels, or its mask) in place within `rect`
    /// without recording history. Used for brush strokes.
    func mutateActiveLayerLive(rect: IntRect, _ body: (inout Bitmap) -> Void) {
        let index = document.activeIndex
        if isEditingMask {
            if maskScratch == nil { maskScratch = document.layers[index].mask?.bitmap }
            if var scratch = maskScratch {
                maskScratch = nil  // keep the buffer uniquely referenced while it is painted
                body(&scratch)
                document.layers[index].mask?.assign(from: scratch, rect: rect)
                maskScratch = scratch
            }
        } else {
            body(&document.layers[index].bitmap)
        }
        let dirty = document.affectedRect(forChange: rect, inLayer: index)
        document.composite(into: &composite, rect: dirty)
        onCanvasChanged?(dirty)
    }

    /// Runs a pixel operation on the paint target, limited to the selection, as one undo step.
    func performOnTarget(_ name: String, _ body: @escaping (inout Bitmap) -> Void) {
        let onMask = isEditingMask
        perform(name) { d in
            if onMask { d.modifyActiveMask(body) } else { d.modifyActiveLayer(body) }
        }
    }

    // MARK: Paint target

    /// True when tools paint on the active layer's mask rather than its pixels.
    var isEditingMask: Bool { editingMaskFlag && document.activeLayer.mask != nil }

    func setEditingMask(_ editing: Bool) {
        editingMaskFlag = editing
        maskScratch = nil
        onStateChanged?()
    }

    /// The image the painting tools currently work on.
    func targetBitmap() -> Bitmap {
        if isEditingMask, let mask = document.activeLayer.mask { return mask.bitmap }
        return document.activeLayer.bitmap
    }

    /// Masks are greyscale: colours paint as their luminance.
    func paintColor(_ color: RGBA) -> RGBA {
        guard isEditingMask else { return color }
        let weighted: Int = Int(color.r) * 77 + Int(color.g) * 150 + Int(color.b) * 29
        let lum = UInt8((weighted + 128) >> 8)
        return RGBA(r: lum, g: lum, b: lum, a: color.a)
    }

    func selectLayer(_ index: Int, editMask: Bool) {
        guard document.layers.indices.contains(index) else { return }
        beforeExternalChange?()
        document.activeIndex = index
        document.packInactiveLayers()
        editingMaskFlag = editMask && document.layers[index].mask != nil
        maskScratch = nil
        onStateChanged?()
    }

    /// Records the current document as a new undo step.
    func commit(_ name: String) {
        // Layers that are not being worked on are stored cropped to their content.
        document.packInactiveLayers()
        history.push(name: name, document: document)
        isDirty = true
        changeCount += 1
        onStateChanged?()
    }

    /// Applies a change and records it as one undo step.
    func perform(_ name: String, _ body: (inout Document) -> Void) {
        beforeExternalChange?()
        var copy = document
        body(&copy)
        setDocumentLive(copy)
        commit(name)
    }

    /// Changes that are not undoable steps on their own (active layer, visibility toggles while previewing).
    func setActiveLayer(_ index: Int) {
        guard document.layers.indices.contains(index), index != document.activeIndex else { return }
        beforeExternalChange?()
        document.activeIndex = index
        document.packInactiveLayers()
        editingMaskFlag = false
        maskScratch = nil
        onStateChanged?()
    }

    func undo() {
        guard let doc = history.undo() else { return }
        restore(doc)
    }

    func redo() {
        guard let doc = history.redo() else { return }
        restore(doc)
    }

    func jumpHistory(to index: Int) {
        beforeExternalChange?()
        guard index != history.index, let doc = history.jump(to: index) else { return }
        restore(doc)
    }

    private func restore(_ doc: Document) {
        setDocumentLive(doc)
        isDirty = true
        changeCount += 1
        onStateChanged?()
    }

    func markSaved(url: URL?) {
        if let url = url {
            fileURL = url
            title = url.lastPathComponent
        }
        isDirty = false
        onStateChanged?()
    }

    // MARK: Queries

    var canPaintOnActiveLayer: Bool { paintBlockedReason == nil }

    /// Why painting is not possible right now, or nil if it is.
    var paintBlockedReason: String? {
        let layer = document.activeLayer
        if layer.locked { return "The layer is locked." }
        if !layer.visible { return "The layer is hidden." }
        if !document.isEffectivelyVisible(document.activeIndex) { return "The layer's group is hidden." }
        if layer.isGroup && !isEditingMask { return "A group has no pixels of its own. Select a layer inside it." }
        if layer.isAdjustment && !isEditingMask { return "Adjustment layers have no pixels. Add a mask to paint where it applies." }
        return nil
    }

    /// Why the active layer (or group) cannot be moved or transformed, or nil if it can.
    var moveBlockedReason: String? {
        let doc = document
        for i in doc.blockRange(at: doc.activeIndex) where doc.layers[i].locked { return "The layer is locked." }
        if !doc.isEffectivelyVisible(doc.activeIndex) { return "The layer is hidden." }
        if doc.activeLayer.isAdjustment { return "Adjustment layers have nothing to move." }
        return nil
    }

    var selectionOutline: [OutlineSegment] {
        if let cached = outlineCache { return cached }
        let outline = document.effectiveSelection?.outlineSegments() ?? []
        outlineCache = outline
        return outline
    }

    func swapColors() {
        let fg = foreground
        foreground = background
        background = fg
    }

    func resetColors() {
        foreground = .black
        background = .white
    }
}
