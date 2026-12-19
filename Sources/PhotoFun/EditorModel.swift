import AppKit
import PhotoFunCore

enum Tool: Int, CaseIterable {
    case move, marqueeRect, marqueeEllipse, lasso, wand, crop, eyedropper
    case brush, pencil, eraser, clone, bucket, gradient
    case shapeRect, shapeEllipse, shapeLine, text, hand, zoom

    var title: String {
        switch self {
        case .move: return "Move"
        case .marqueeRect: return "Rectangular Marquee"
        case .marqueeEllipse: return "Elliptical Marquee"
        case .lasso: return "Lasso"
        case .wand: return "Magic Wand"
        case .crop: return "Crop"
        case .eyedropper: return "Eyedropper"
        case .brush: return "Brush"
        case .pencil: return "Pencil"
        case .eraser: return "Eraser"
        case .clone: return "Clone Stamp"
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

    /// Single-key shortcut.
    var key: String {
        switch self {
        case .move: return "v"
        case .marqueeRect: return "m"
        case .marqueeEllipse: return "o"
        case .lasso: return "l"
        case .wand: return "w"
        case .crop: return "c"
        case .eyedropper: return "i"
        case .brush: return "b"
        case .pencil: return "n"
        case .eraser: return "e"
        case .clone: return "s"
        case .bucket: return "k"
        case .gradient: return "g"
        case .shapeRect: return "u"
        case .shapeEllipse: return "y"
        case .shapeLine: return "j"
        case .text: return "t"
        case .hand: return "h"
        case .zoom: return "z"
        }
    }

    var symbolName: String {
        switch self {
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .marqueeRect: return "rectangle.dashed"
        case .marqueeEllipse: return "circle.dashed"
        case .lasso: return "lasso"
        case .wand: return "wand.and.stars"
        case .crop: return "crop"
        case .eyedropper: return "eyedropper"
        case .brush: return "paintbrush.pointed"
        case .pencil: return "pencil"
        case .eraser: return "eraser"
        case .clone: return "doc.on.doc"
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

    var usesBrush: Bool { self == .brush || self == .pencil || self == .eraser || self == .clone }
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
}

/// Editing state for one open document: the image, its undo history and the current tool setup.
final class EditorModel {
    private(set) var document: Document
    let history: History
    /// All visible layers flattened; kept up to date incrementally.
    private(set) var composite: Bitmap

    var foreground = RGBA.black { didSet { onColorsChanged?() } }
    var background = RGBA.white { didSet { onColorsChanged?() } }
    var tool: Tool = .brush
    var options = ToolOptions()
    var fileURL: URL?
    var title: String
    private(set) var isDirty = false

    /// Pixels changed; nil means everything (possibly including the canvas size).
    var onCanvasChanged: ((IntRect?) -> Void)?
    /// Layers, history, title or dirty flag changed.
    var onStateChanged: (() -> Void)?
    var onColorsChanged: (() -> Void)?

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
    }

    // MARK: Document mutation

    /// Replaces the document without recording history (used for live previews).
    func setDocumentLive(_ newDocument: Document) {
        let sizeChanged = newDocument.width != document.width || newDocument.height != document.height
        document = newDocument
        outlineCache = nil
        maskScratch = nil
        if sizeChanged {
            composite = document.flattenedBitmap()
        } else {
            document.composite(into: &composite)
        }
        onCanvasChanged?(nil)
    }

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
        editingMaskFlag = editMask && document.layers[index].mask != nil
        maskScratch = nil
        onStateChanged?()
    }

    /// Records the current document as a new undo step.
    func commit(_ name: String) {
        history.push(name: name, document: document)
        isDirty = true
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
        if layer.isAdjustment && !isEditingMask { return "Adjustment layers have no pixels. Add a mask to paint where it applies." }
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
