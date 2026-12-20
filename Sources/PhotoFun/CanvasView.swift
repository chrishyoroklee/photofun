import AppKit
import PhotoFunCore

/// Keeps the canvas centred when it is smaller than the visible area.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
        if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
        return rect
    }
}

/// Displays the document and turns mouse/keyboard input into tool operations.
final class CanvasView: NSView {
    let model: EditorModel
    weak var controller: EditorWindowController?

    private(set) var zoom: CGFloat = 1
    private var cachedImage: CGImage?

    // In-progress interaction state.
    private var stroke: StrokeSession?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var dragMode: SelectionMode = .replace
    private var lassoPoints = [CGPoint]()
    private var moveOrigin: Document?
    private var moveFloating: Bitmap?
    private var moveHole: Bitmap?
    private var moveDidChange = false
    private var handStart: (window: NSPoint, origin: NSPoint)?
    /// Space is held down: dragging scrolls the canvas whatever the tool.
    private var spaceHeld = false
    private(set) var pendingCrop: IntRect?
    private var cloneSource: CGPoint?
    private var cloneOffset: (dx: Int, dy: Int)?
    private var hoverPoint: CGPoint?

    private var transform: TransformSession?
    private var transformDrag: TransformDrag?
    private var transformDirty: IntRect?

    /// True when `cachedImage` no longer matches the composite everywhere (small edits are drawn
    /// straight from the composite instead of rebuilding the whole image).
    private var cachedImageStale = false
    private var moveBaseBox: IntRect?
    private var moveLastDirty: IntRect?
    /// A guide being dragged with the move tool: its index in the document (nil for a new one).
    private var guideDrag: (index: Int?, guide: Guide)?
    /// A guide being pulled out of a ruler.
    var previewGuide: Guide? { didSet { needsDisplay = true } }
    /// Anchors of the path being drawn with the pen tool.
    private(set) var penAnchors = [PathAnchor]()
    private var penDragging = false
    /// The anchor picked with the Edit Path tool.
    private(set) var selectedAnchor: Int?
    private enum PathDrag {
        case anchor(Int)
        case handle(Int, outgoing: Bool)
    }
    private var pathDrag: PathDrag?
    private var pathEditChanged = false
    /// Quick selection: the brushed seeds, what is being sampled, and the selection it started from.
    private var quickSession: StrokeSession?
    private var quickSource: Bitmap?
    private var quickBase: Mask?
    private var quickSubtract = false

    private var antsPhase: CGFloat = 0
    private var antsTimer: Timer?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        model.beforeExternalChange = { [weak self] in self?.commitFreeTransform() }
        registerForDraggedTypes([.fileURL])
        updateFrameSize()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { antsTimer?.invalidate() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    func setZoom(_ newZoom: CGFloat) {
        zoom = max(0.02, min(64, newZoom))
        updateFrameSize()
    }

    func updateFrameSize() {
        let size = NSSize(width: max(1, (CGFloat(model.document.width) * zoom).rounded()),
                          height: max(1, (CGFloat(model.document.height) * zoom).rounded()))
        if frame.size != size { setFrameSize(size) }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func viewRect(_ r: IntRect) -> NSRect {
        NSRect(x: CGFloat(r.x) * zoom, y: CGFloat(r.y) * zoom, width: CGFloat(r.width) * zoom, height: CGFloat(r.height) * zoom)
    }

    func documentPoint(for event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x / zoom, y: p.y / zoom)
    }

    // MARK: Model notifications

    func canvasChanged(_ rect: IntRect?) {
        if let r = rect {
            cachedImageStale = true
            setNeedsDisplay(viewRect(r).insetBy(dx: -2, dy: -2))
        } else {
            cachedImage = nil
            cachedImageStale = false
            updateFrameSize()
            if let crop = pendingCrop, crop.intersection(model.document.bounds) != crop { pendingCrop = nil }
            needsDisplay = true
        }
        updateAntsTimer()
    }

    /// The selection outline or the guides changed; no pixels did.
    func overlayChanged() {
        needsDisplay = true
        updateAntsTimer()
    }

    func toolChanged() {
        commitFreeTransform()
        if model.tool != .pen { finishPenPath() }
        if model.tool != .pathEdit { selectedAnchor = nil }
        if model.tool != .crop { pendingCrop = nil }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func updateAntsTimer() {
        let needed = model.document.effectiveSelection != nil && window != nil
        if needed && antsTimer == nil {
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.antsPhase = (self.antsPhase + 1).truncatingRemainder(dividingBy: 8)
                if let box = self.model.document.effectiveSelection?.bounds() {
                    self.setNeedsDisplay(self.viewRect(box).insetBy(dx: -3, dy: -3))
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            antsTimer = timer
        } else if !needed, let timer = antsTimer {
            timer.invalidate()
            antsTimer = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAntsTimer()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let docRect = bounds
        let visible = dirtyRect.intersection(docRect)
        if visible.isNull || visible.isEmpty { return }

        // Transparency checkerboard.
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(visible)
        ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
        let tile: CGFloat = 8
        let tx0 = Int(floor(visible.minX / tile)), tx1 = Int(floor((visible.maxX - 0.001) / tile))
        let ty0 = Int(floor(visible.minY / tile)), ty1 = Int(floor((visible.maxY - 0.001) / tile))
        if tx1 >= tx0 && ty1 >= ty0 {
            for ty in ty0...ty1 {
                for tx in tx0...tx1 where (tx + ty) % 2 != 0 {
                    ctx.fill(CGRect(x: CGFloat(tx) * tile, y: CGFloat(ty) * tile, width: tile, height: tile).intersection(docRect))
                }
            }
        }

        // The image. CGImages draw bottom-up, so flip back inside this flipped view.
        let largeUpdate = visible.width * visible.height > docRect.width * docRect.height * 0.3
        if cachedImage == nil || (cachedImageStale && largeUpdate) {
            cachedImage = ImageCodec.cgImage(from: model.composite)
            cachedImageStale = false
        }
        if cachedImageStale {
            // A small update (a brush dab, a nudge): draw just that part from the composite.
            let part = IntRect(x0: Double(visible.minX / zoom) - 2, y0: Double(visible.minY / zoom) - 2,
                               x1: Double(visible.maxX / zoom) + 2, y1: Double(visible.maxY / zoom) + 2)
                .intersection(model.document.bounds)
            if let image = ImageCodec.cgImage(from: model.composite, rect: part) {
                let target = viewRect(part)
                ctx.saveGState()
                ctx.clip(to: visible)
                ctx.interpolationQuality = zoom >= 1.5 ? .none : .medium
                ctx.translateBy(x: target.minX, y: target.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
                ctx.restoreGState()
            }
        } else if let image = cachedImage {
            ctx.saveGState()
            ctx.interpolationQuality = zoom >= 1.5 ? .none : .medium
            ctx.translateBy(x: 0, y: docRect.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: docRect.width, height: docRect.height))
            ctx.restoreGState()
        }

        drawGuides(ctx)
        drawSelectionOutline(ctx)
        drawPenOverlay(ctx)
        drawPathEditOverlay(ctx)
        drawInteractionOverlay(ctx)
        drawTransformOverlay(ctx)
    }

    private func strokeOverlayPath(_ ctx: CGContext, _ path: CGPath, dashed: Bool = true) {
        ctx.saveGState()
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        if dashed { ctx.setLineDash(phase: antsPhase, lengths: [4, 4]) }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawGuides(_ ctx: CGContext) {
        guard model.options.showGuides || previewGuide != nil || guideDrag != nil else { return }
        var guides = model.options.showGuides ? model.document.guides : []
        if let drag = guideDrag {
            if let i = drag.index, guides.indices.contains(i) { guides.remove(at: i) }
            guides.append(drag.guide)
        }
        if let preview = previewGuide { guides.append(preview) }
        if guides.isEmpty { return }
        ctx.saveGState()
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CGColor(red: 0, green: 0.75, blue: 1, alpha: 1))
        for g in guides {
            let v = (CGFloat(g.position) * zoom).rounded() + 0.5
            if g.vertical {
                ctx.move(to: CGPoint(x: v, y: 0)); ctx.addLine(to: CGPoint(x: v, y: bounds.height))
            } else {
                ctx.move(to: CGPoint(x: 0, y: v)); ctx.addLine(to: CGPoint(x: bounds.width, y: v))
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawPenOverlay(_ ctx: CGContext) {
        guard !penAnchors.isEmpty else { return }
        func view(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * zoom, y: CGFloat(y) * zoom) }
        let path = CGMutablePath()
        path.move(to: view(penAnchors[0].x, penAnchors[0].y))
        for i in 1..<max(1, penAnchors.count) {
            let a = penAnchors[i - 1], b = penAnchors[i]
            path.addCurve(to: view(b.x, b.y), control1: view(a.outX, a.outY), control2: view(b.inX, b.inY))
        }
        strokeOverlayPath(ctx, path, dashed: false)
        ctx.saveGState()
        ctx.setLineWidth(1)
        if let last = penAnchors.last, last.outX != last.x || last.outY != last.y {
            ctx.setStrokeColor(CGColor(gray: 0.3, alpha: 1))
            ctx.move(to: view(last.inX, last.inY)); ctx.addLine(to: view(last.outX, last.outY))
            ctx.strokePath()
        }
        for (i, a) in penAnchors.enumerated() {
            let c = view(a.x, a.y)
            let square = CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)
            ctx.setFillColor(i == 0 ? CGColor(red: 0, green: 0.6, blue: 1, alpha: 1) : CGColor(gray: 1, alpha: 1))
            ctx.fill(square)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.stroke(square)
        }
        ctx.restoreGState()
    }

    /// The active shape layer's outline with its anchors and the selected anchor's curve handles.
    private func drawPathEditOverlay(_ ctx: CGContext) {
        guard model.tool == .pathEdit, let shape = model.document.activeLayer.shape, !shape.anchors.isEmpty else { return }
        func view(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * zoom, y: CGFloat(y) * zoom) }
        let anchors = shape.anchors
        let path = CGMutablePath()
        path.move(to: view(anchors[0].x, anchors[0].y))
        let segments = shape.closed ? anchors.count : anchors.count - 1
        if segments > 0 {
            for i in 0..<segments {
                let a = anchors[i], b = anchors[(i + 1) % anchors.count]
                path.addCurve(to: view(b.x, b.y), control1: view(a.outX, a.outY), control2: view(b.inX, b.inY))
            }
        }
        if shape.closed { path.closeSubpath() }
        strokeOverlayPath(ctx, path, dashed: false)

        ctx.saveGState()
        if let s = selectedAnchor, anchors.indices.contains(s) {
            let a = anchors[s]
            let handles = CGMutablePath()
            for (hx, hy) in [(a.inX, a.inY), (a.outX, a.outY)] where hx != a.x || hy != a.y {
                handles.move(to: view(a.x, a.y))
                handles.addLine(to: view(hx, hy))
                handles.addEllipse(in: CGRect(x: CGFloat(hx) * zoom - 3.5, y: CGFloat(hy) * zoom - 3.5, width: 7, height: 7))
            }
            strokeOverlayPath(ctx, handles, dashed: false)
        }
        for (i, a) in anchors.enumerated() {
            let p = view(a.x, a.y)
            let box = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
            ctx.setFillColor(i == selectedAnchor ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            ctx.setStrokeColor(i == selectedAnchor ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(1)
            ctx.stroke(box)
        }
        ctx.restoreGState()
    }

    private func drawSelectionOutline(_ ctx: CGContext) {
        let segments = model.selectionOutline
        if segments.isEmpty { return }
        let path = CGMutablePath()
        for s in segments {
            path.move(to: CGPoint(x: CGFloat(s.x0) * zoom, y: CGFloat(s.y0) * zoom))
            path.addLine(to: CGPoint(x: CGFloat(s.x1) * zoom, y: CGFloat(s.y1) * zoom))
        }
        strokeOverlayPath(ctx, path)
    }

    private func dragRectInView() -> CGRect? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        return CGRect(x: min(a.x, b.x) * zoom, y: min(a.y, b.y) * zoom, width: abs(a.x - b.x) * zoom, height: abs(a.y - b.y) * zoom)
    }

    private func drawInteractionOverlay(_ ctx: CGContext) {
        switch model.tool {
        case .marqueeRect, .shapeRect:
            if let r = dragRectInView() { strokeOverlayPath(ctx, CGPath(rect: r, transform: nil)) }
        case .marqueeEllipse, .shapeEllipse:
            if let r = dragRectInView() { strokeOverlayPath(ctx, CGPath(ellipseIn: r, transform: nil)) }
        case .gradient, .shapeLine:
            if let a = dragStart, let b = dragCurrent {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: a.x * zoom, y: a.y * zoom))
                path.addLine(to: CGPoint(x: b.x * zoom, y: b.y * zoom))
                strokeOverlayPath(ctx, path, dashed: false)
            }
        case .lasso:
            if lassoPoints.count > 1 {
                let path = CGMutablePath()
                path.addLines(between: lassoPoints.map { CGPoint(x: $0.x * zoom, y: $0.y * zoom) })
                strokeOverlayPath(ctx, path)
            }
        case .crop:
            let rect = dragRectInView() ?? pendingCrop.map { viewRect($0) }
            if let r = rect {
                ctx.saveGState()
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
                ctx.addRect(bounds)
                ctx.addRect(r)
                ctx.fillPath(using: .evenOdd)
                ctx.restoreGState()
                strokeOverlayPath(ctx, CGPath(rect: r, transform: nil), dashed: false)
            }
        case .move:
            // Outline of what the move tool has hold of, so a click that picks a layer shows.
            if moveOrigin == nil, transform == nil, guideDrag == nil,
               let box = model.document.contentBounds(at: model.document.activeIndex) {
                // A white halo keeps the line visible against content of any colour.
                let frame = viewRect(box).insetBy(dx: -1.5, dy: -1.5)
                ctx.saveGState()
                ctx.setLineWidth(3)
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
                ctx.stroke(frame)
                ctx.setLineWidth(1)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.stroke(frame)
                // Corner marks, as on a transform box.
                for corner in [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                               CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY)] {
                    let mark = CGRect(x: corner.x - 3, y: corner.y - 3, width: 6, height: 6)
                    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                    ctx.fill(mark)
                    ctx.stroke(mark)
                }
                ctx.restoreGState()
            }
        default:
            break
        }

        if model.tool.usesBrush, transform == nil, let p = hoverPoint {
            let d = CGFloat(model.tool == .pencil ? max(1, model.options.brushSize) : model.options.brushSize) * zoom
            let r = CGRect(x: p.x * zoom - d / 2, y: p.y * zoom - d / 2, width: d, height: d)
            strokeOverlayPath(ctx, CGPath(ellipseIn: r, transform: nil), dashed: false)
        }
        if model.tool == .clone || model.tool == .heal, let s = cloneSource {
            let c = CGPoint(x: s.x * zoom, y: s.y * zoom)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: c.x - 6, y: c.y)); path.addLine(to: CGPoint(x: c.x + 6, y: c.y))
            path.move(to: CGPoint(x: c.x, y: c.y - 6)); path.addLine(to: CGPoint(x: c.x, y: c.y + 6))
            strokeOverlayPath(ctx, path, dashed: false)
        }
    }

    // MARK: Cursor and tracking

    override func resetCursorRects() {
        let cursor: NSCursor
        switch model.tool {
        case .hand: cursor = .openHand
        case .move: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func brushCursorRect(at p: CGPoint) -> NSRect {
        let d = CGFloat(model.options.brushSize) * zoom + 6
        return NSRect(x: p.x * zoom - d / 2, y: p.y * zoom - d / 2, width: d, height: d)
    }

    private func setHover(_ p: CGPoint?) {
        if model.tool.usesBrush {
            if let old = hoverPoint { setNeedsDisplay(brushCursorRect(at: old)) }
            if let new = p { setNeedsDisplay(brushCursorRect(at: new)) }
        }
        hoverPoint = p
        controller?.updateStatus(cursor: p)
    }

    override func mouseMoved(with event: NSEvent) { setHover(documentPoint(for: event)) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }

    // MARK: Mouse input

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if model.tool == .hand || spaceHeld, let clip = enclosingScrollView?.contentView {
            handStart = (event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.set()
            return
        }
        // Double-clicking text with the move tool opens it for editing.
        if event.clickCount == 2, model.tool == .move, transform == nil,
           controller?.editText(at: documentPoint(for: event)) == true {
            return
        }
        toolDown(at: documentPoint(for: event), modifiers: event.modifierFlags, pressure: pressure(of: event))
    }

    /// Pen pressure for tablet events; a mouse always reports full pressure.
    private func pressure(of event: NSEvent) -> Double {
        event.subtype == .tabletPoint ? Double(event.pressure) : 1
    }

    override func mouseDragged(with event: NSEvent) {
        if let start = handStart, let scroll = enclosingScrollView {
            let now = event.locationInWindow
            let clip = scroll.contentView
            let target = NSPoint(x: start.origin.x - (now.x - start.window.x), y: start.origin.y + (now.y - start.window.y))
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
            return
        }
        let p = documentPoint(for: event)
        setHover(p)
        toolDragged(to: p, modifiers: event.modifierFlags, pressure: pressure(of: event))
    }

    override func mouseUp(with event: NSEvent) {
        if handStart != nil {
            handStart = nil
            if model.tool == .hand || spaceHeld { NSCursor.openHand.set() } else { window?.invalidateCursorRects(for: self) }
            return
        }
        toolUp(at: documentPoint(for: event), modifiers: event.modifierFlags)
    }

    override func magnify(with event: NSEvent) {
        controller?.setZoom(zoom * (1 + event.magnification), anchor: documentPoint(for: event))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let factor: CGFloat = event.scrollingDeltaY > 0 ? 1.1 : (event.scrollingDeltaY < 0 ? 1 / 1.1 : 1)
            controller?.setZoom(zoom * factor, anchor: documentPoint(for: event))
        } else {
            super.scrollWheel(with: event)
        }
    }

    // MARK: Tool behaviour (also driven directly by the self-test)

    private func selectionMode(for modifiers: NSEvent.ModifierFlags) -> SelectionMode {
        let shift = modifiers.contains(.shift), option = modifiers.contains(.option)
        if shift && option { return .intersect }
        if shift { return .add }
        if option { return .subtract }
        return .replace
    }

    private func requirePaintableLayer() -> Bool {
        if model.canPaintOnActiveLayer { return true }
        NSSound.beep()
        controller?.showStatusMessage(model.paintBlockedReason ?? "")
        return false
    }

    func toolDown(at p: CGPoint, modifiers: NSEvent.ModifierFlags = [], pressure: Double = 1) {
        if transform != nil { transformDown(at: p); return }
        let doc = model.document
        switch model.tool {
        case .brush, .pencil, .eraser, .clone, .heal, .dodge, .burn:
            if (model.tool == .clone || model.tool == .heal) && modifiers.contains(.option) {
                cloneSource = p
                cloneOffset = nil
                controller?.showStatusMessage(model.tool == .clone ? "Clone source set." : "Healing source set.")
                needsDisplay = true
                return
            }
            guard requirePaintableLayer() else { return }
            let o = model.options
            let kind: StrokeKind
            var settings = BrushSettings(size: o.brushSize, hardness: o.hardness, opacity: o.opacity,
                                         pressureSize: o.pressureSize, pressureOpacity: o.pressureOpacity)
            switch model.tool {
            case .eraser:
                // A mask has no transparency: erasing paints the background colour instead.
                kind = model.isEditingMask ? .paint(model.paintColor(model.background)) : .erase
            case .pencil:
                kind = .paint(model.paintColor(model.foreground))
                settings.hardness = 1
                settings.antialiased = false
            case .clone:
                guard let source = cloneSource else {
                    NSSound.beep()
                    controller?.showStatusMessage("Option-click to set the clone source first.")
                    return
                }
                // The source keeps its offset from the brush for subsequent strokes ("aligned").
                if cloneOffset == nil {
                    cloneOffset = (Int((source.x - p.x).rounded()), Int((source.y - p.y).rounded()))
                }
                kind = .clone(dx: cloneOffset!.dx, dy: cloneOffset!.dy)
            case .heal:
                // With a source the stroke previews as a clone and is blended in when it ends;
                // without one the source is chosen automatically at the end (spot healing).
                if let source = cloneSource {
                    if cloneOffset == nil {
                        cloneOffset = (Int((source.x - p.x).rounded()), Int((source.y - p.y).rounded()))
                    }
                    kind = .clone(dx: cloneOffset!.dx, dy: cloneOffset!.dy)
                } else {
                    kind = .clone(dx: 0, dy: 0)
                }
                settings.opacity = 1
            case .dodge:
                kind = .dodge(exposure: o.exposure)
                settings.opacity = 1
            case .burn:
                kind = .burn(exposure: o.exposure)
                settings.opacity = 1
            default:
                kind = .paint(model.paintColor(model.foreground))
            }
            var session = StrokeSession(base: model.targetBitmap(), settings: settings, kind: kind)
            let dirty = session.begin(x: Double(p.x), y: Double(p.y), pressure: pressure)
            stroke = session
            applyStroke(dirty)

        case .quickSelect:
            let layer = doc.activeLayer
            let source = model.options.sampleAllLayers || layer.isGroup || layer.isAdjustment ? model.composite : layer.bitmap
            quickSource = source
            quickBase = doc.selection
            quickSubtract = modifiers.contains(.option)
            var session = StrokeSession(base: source, settings: BrushSettings(size: model.options.brushSize, hardness: 1),
                                        kind: .paint(.black))
            _ = session.begin(x: Double(p.x), y: Double(p.y))
            quickSession = session
            updateQuickSelection()

        case .pathEdit:
            pathEditDown(at: p, modifiers: modifiers)

        case .marqueeRect, .marqueeEllipse, .gradient, .shapeRect, .shapeEllipse, .shapeLine, .crop:
            if model.tool != .marqueeRect && model.tool != .marqueeEllipse && model.tool != .crop && !makesShapeLayer {
                guard requirePaintableLayer() else { return }
            }
            if model.tool == .crop { pendingCrop = nil }
            dragStart = p
            dragCurrent = p
            dragMode = selectionMode(for: modifiers)
            needsDisplay = true

        case .lasso:
            lassoPoints = [p]
            dragMode = selectionMode(for: modifiers)

        case .wand:
            let x = Int(floor(p.x)), y = Int(floor(p.y))
            guard doc.bounds.contains(x: x, y: y) else { return }
            let source = model.options.sampleAllLayers ? model.composite : model.targetBitmap()
            let mask = source.floodMask(x: x, y: y, tolerance: Int(model.options.tolerance), contiguous: model.options.contiguous)
            applySelection(mask, mode: selectionMode(for: modifiers), name: "Magic Wand")

        case .bucket:
            let x = Int(floor(p.x)), y = Int(floor(p.y))
            guard doc.bounds.contains(x: x, y: y), requirePaintableLayer() else { return }
            let source = model.options.sampleAllLayers ? model.composite : model.targetBitmap()
            let mask = source.floodMask(x: x, y: y, tolerance: Int(model.options.tolerance), contiguous: model.options.contiguous)
            let color = model.paintColor(model.foreground), opacity = model.options.opacity
            model.performOnTarget("Paint Bucket") { $0.fill(color, mask: mask, opacity: opacity) }

        case .eyedropper:
            pickColor(at: p, background: modifiers.contains(.option))

        case .move:
            // A guide under the pointer is picked up instead of the layer.
            if model.options.showGuides {
                let reach = 4 / zoom
                let guides = model.document.guides
                if let i = guides.firstIndex(where: { abs(CGFloat($0.position) - ($0.vertical ? p.x : p.y)) <= reach }) {
                    guideDrag = (i, guides[i])
                    return
                }
            }
            pickLayer(at: p, modifiers: modifiers)
            let doc = model.document
            if let reason = model.moveBlockedReason {
                NSSound.beep()
                controller?.showStatusMessage(reason)
                return
            }
            dragStart = p
            moveOrigin = doc
            moveDidChange = false
            moveLastDirty = nil
            if let sel = doc.effectiveSelection, !doc.activeLayer.isGroup, model.canPaintOnActiveLayer {
                let floating = doc.activeLayer.bitmap.masked(by: sel)
                moveFloating = floating
                var hole = doc.activeLayer.bitmap
                hole.clear(mask: sel)
                moveHole = hole
                moveBaseBox = sel.bounds()
            } else {
                moveFloating = nil
                moveHole = nil
                moveBaseBox = doc.contentBounds(at: doc.activeIndex)
            }

        case .pen:
            // Clicking the first anchor again closes the path.
            if penAnchors.count >= 2, let first = penAnchors.first,
               hypot(CGFloat(first.x) - p.x, CGFloat(first.y) - p.y) <= 6 / zoom {
                finishPenPath()
                return
            }
            penAnchors.append(PathAnchor(x: Double(p.x), y: Double(p.y)))
            penDragging = true
            needsDisplay = true

        case .text, .zoom, .hand:
            break
        }
    }

    func toolDragged(to p: CGPoint, modifiers: NSEvent.ModifierFlags = [], pressure: Double = 1) {
        if transform != nil { transformDragged(to: p, modifiers: modifiers); return }
        switch model.tool {
        case .brush, .pencil, .eraser, .clone, .heal, .dodge, .burn:
            guard stroke != nil else { return }
            let dirty = stroke!.move(toX: Double(p.x), y: Double(p.y), pressure: pressure)
            applyStroke(dirty)

        case .quickSelect:
            guard quickSession != nil else { return }
            _ = quickSession!.move(toX: Double(p.x), y: Double(p.y))
            updateQuickSelection()

        case .pathEdit:
            pathEditDragged(to: p, modifiers: modifiers)

        case .marqueeRect, .marqueeEllipse, .gradient, .shapeRect, .shapeEllipse, .shapeLine, .crop:
            guard dragStart != nil else { return }
            var point = constrained(p, modifiers: modifiers)
            if model.tool != .gradient && model.tool != .shapeLine && !modifiers.contains(.shift) { point = snappedPoint(point) }
            dragCurrent = point
            needsDisplay = true

        case .pen:
            guard penDragging, var anchor = penAnchors.last else { return }
            // Dragging pulls out a pair of mirrored handles, making the corner a curve.
            anchor.outX = Double(p.x); anchor.outY = Double(p.y)
            anchor.inX = 2 * anchor.x - Double(p.x); anchor.inY = 2 * anchor.y - Double(p.y)
            penAnchors[penAnchors.count - 1] = anchor
            needsDisplay = true

        case .lasso:
            guard !lassoPoints.isEmpty else { return }
            lassoPoints.append(p)
            needsDisplay = true

        case .eyedropper:
            pickColor(at: p, background: modifiers.contains(.option))

        case .move:
            if var drag = guideDrag {
                drag.guide.position = Int((drag.guide.vertical ? p.x : p.y).rounded())
                guideDrag = drag
                needsDisplay = true
                return
            }
            guard let start = dragStart, let origin = moveOrigin else { return }
            var dx = Int((p.x - start.x).rounded()), dy = Int((p.y - start.y).rounded())
            if modifiers.contains(.shift) {
                if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
            } else if let box = moveBaseBox, model.options.snap {
                // Edges and centre of the moved content snap to guides, canvas edges and the canvas centre.
                let targets = snapTargets(includeCenter: true)
                let xs = [CGFloat(box.x + dx), CGFloat(box.x + dx) + CGFloat(box.width) / 2, CGFloat(box.maxX + dx)]
                let ys = [CGFloat(box.y + dy), CGFloat(box.y + dy) + CGFloat(box.height) / 2, CGFloat(box.maxY + dy)]
                dx += Int(snapOffset(xs, to: targets.xs).rounded())
                dy += Int(snapOffset(ys, to: targets.ys).rounded())
            }
            var doc = origin
            if let floating = moveFloating, var hole = moveHole {
                hole.draw(floating.translated(dx: dx, dy: dy), atX: 0, y: 0)
                doc.layers[doc.activeIndex].bitmap = hole
                doc.selection = origin.selection?.translated(dx: dx, dy: dy)
            } else {
                // Whole-layer moves keep pixels that leave the canvas, plus masks and text positions;
                // a group moves everything inside it.
                doc.moveLayerContent(at: doc.activeIndex, dx: dx, dy: dy)
            }
            moveDidChange = dx != 0 || dy != 0
            // Only the area the content left and the area it arrived in need redrawing.
            if let box = moveBaseBox {
                let now = IntRect(x: box.x + dx, y: box.y + dy, width: box.width, height: box.height)
                    .insetBy(-(model.maxStyleMargin + 2))
                let dirty = now.union(moveLastDirty ?? box.insetBy(-(model.maxStyleMargin + 2)))
                moveLastDirty = now
                model.setDocumentLive(doc, dirty: dirty)
                if moveFloating != nil { needsDisplay = true }
            } else {
                model.setDocumentLive(doc)
            }

        default:
            break
        }
    }

    func toolUp(at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        if transform != nil { transformDrag = nil; return }
        let doc = model.document
        let w = doc.width, h = doc.height
        defer {
            dragStart = nil
            dragCurrent = nil
            lassoPoints = []
            needsDisplay = true
        }
        switch model.tool {
        case .heal:
            guard let session = stroke else { return }
            stroke = nil
            var region = session.coverage
            if let selection = doc.effectiveSelection { region = region.combined(with: selection, mode: .intersect) }
            guard let box = region.bounds() else { return }
            let base = session.base
            let offset: (dx: Int, dy: Int)? = cloneSource != nil ? cloneOffset : base.healSourceOffset(for: region)
            let healed = base.healed(region: region, offset: offset)
            model.mutateActiveLayerLive(rect: box.insetBy(-2).intersection(doc.bounds)) { $0 = healed }
            model.commit(model.tool.title)

        case .brush, .pencil, .eraser, .clone, .dodge, .burn:
            guard stroke != nil else { return }
            stroke = nil
            model.commit(model.tool.title)

        case .marqueeRect, .marqueeEllipse:
            guard let a = dragStart, let b = dragCurrent else { return }
            let rect = IntRect(x0: Double(a.x).rounded(), y0: Double(a.y).rounded(), x1: Double(b.x).rounded(), y1: Double(b.y).rounded())
            if rect.width < 1 || rect.height < 1 {
                // A plain click clears the selection.
                if dragMode == .replace && doc.selection != nil {
                    model.performOverlay("Deselect") { $0.selection = nil }
                }
                return
            }
            let mask = model.tool == .marqueeRect ? Mask.rect(width: w, height: h, rect: rect)
                : Mask.ellipse(width: w, height: h, rect: rect)
            applySelection(mask, mode: dragMode, name: model.tool.title)

        case .lasso:
            guard lassoPoints.count >= 3 else { return }
            let mask = Mask.polygon(width: w, height: h, points: lassoPoints.map { (x: Double($0.x), y: Double($0.y)) })
            applySelection(mask, mode: dragMode, name: "Lasso")

        case .gradient:
            guard let a = dragStart, let b = dragCurrent, hypot(a.x - b.x, a.y - b.y) >= 1 else { return }
            let from = model.paintColor(model.foreground)
            let to = model.options.gradientToTransparent ? RGBA(r: from.r, g: from.g, b: from.b, a: 0)
                : model.paintColor(model.background)
            let shape = model.options.gradientShape, opacity = model.options.opacity
            model.performOnTarget("Gradient") {
                $0.drawGradient(from: from, to: to, x0: Double(a.x), y0: Double(a.y), x1: Double(b.x), y1: Double(b.y),
                                shape: shape, opacity: opacity)
            }

        case .shapeRect, .shapeEllipse, .shapeLine:
            guard let a = dragStart, let b = dragCurrent, hypot(a.x - b.x, a.y - b.y) >= 1 else { return }
            if makesShapeLayer {
                var fill = model.foreground
                fill.a = UInt8((model.options.opacity * 255).rounded())
                let x0 = Double(min(a.x, b.x)).rounded(), y0 = Double(min(a.y, b.y)).rounded()
                let x1 = Double(max(a.x, b.x)).rounded(), y1 = Double(max(a.y, b.y)).rounded()
                guard x1 > x0, y1 > y0 else { return }
                var shape = model.tool == .shapeRect ? ShapeContent.rectangle(x0: x0, y0: y0, x1: x1, y1: y1, fill: fill)
                    : ShapeContent.ellipse(x0: x0, y0: y0, x1: x1, y1: y1, fill: fill)
                if !model.options.shapeFilled {
                    // Outline only: the colour goes on the stroke instead of the fill.
                    shape.stroke = fill
                    shape.strokeWidth = model.options.strokeWidth
                    shape.fill = RGBA(r: fill.r, g: fill.g, b: fill.b, a: 0)
                }
                model.perform(model.tool.title) { $0.addShapeLayer(shape) }
                return
            }
            let kind: ShapeKind = model.tool == .shapeRect ? .rectangle : (model.tool == .shapeEllipse ? .ellipse : .line)
            let mask = Mask.shape(kind, width: w, height: h, x0: Double(a.x), y0: Double(a.y), x1: Double(b.x), y1: Double(b.y),
                                  filled: model.options.shapeFilled, strokeWidth: model.options.strokeWidth)
            let color = model.paintColor(model.foreground), opacity = model.options.opacity
            model.performOnTarget(model.tool.title) { $0.fill(color, mask: mask, opacity: opacity) }

        case .crop:
            guard let a = dragStart, let b = dragCurrent else { return }
            let rect = IntRect(x0: Double(a.x).rounded(), y0: Double(a.y).rounded(), x1: Double(b.x).rounded(), y1: Double(b.y).rounded())
                .intersection(doc.bounds)
            pendingCrop = rect.width >= 1 && rect.height >= 1 ? rect : nil
            if pendingCrop != nil { controller?.showStatusMessage("Press Return to crop, Esc to cancel.") }

        case .move:
            if let drag = guideDrag {
                guideDrag = nil
                let position = drag.guide.position
                let limit = drag.guide.vertical ? doc.width : doc.height
                let keep = position >= 0 && position <= limit
                if let i = drag.index, doc.guides.indices.contains(i) {
                    if !keep {
                        model.performOverlay("Remove Guide") { $0.guides.remove(at: i) }
                    } else if doc.guides[i].position != position {
                        model.performOverlay("Move Guide") { $0.guides[i].position = position }
                    }
                }
                return
            }
            if moveDidChange { model.commit("Move") }
            needsDisplay = true
            moveOrigin = nil
            moveFloating = nil
            moveHole = nil
            moveBaseBox = nil
            moveLastDirty = nil
            moveDidChange = false

        case .pen:
            penDragging = false

        case .quickSelect:
            guard quickSession != nil else { return }
            quickSession = nil
            quickSource = nil
            quickBase = nil
            model.commit("Quick Selection")

        case .pathEdit:
            if pathEditChanged { model.commit("Edit Path") }
            pathDrag = nil
            pathEditChanged = false

        case .text:
            controller?.textToolClicked(at: p)

        case .zoom:
            controller?.setZoom(zoom * (modifiers.contains(.option) ? 0.5 : 2), anchor: p)

        case .wand, .bucket, .eyedropper, .hand:
            break
        }
    }

    /// Rectangle and ellipse tools make a vector layer when asked to (and not while painting a mask).
    private var makesShapeLayer: Bool {
        (model.tool == .shapeRect || model.tool == .shapeEllipse) && model.options.shapeAsLayer && !model.isEditingMask
    }

    // MARK: Quick selection

    /// Grows the selection from everything brushed so far and shows it.
    private func updateQuickSelection() {
        guard let session = quickSession, let source = quickSource else { return }
        let doc = model.document
        let grown = source.quickSelection(seeds: session.coverage, tolerance: Int(model.options.tolerance))
        let existing = quickBase ?? Mask(width: doc.width, height: doc.height)
        let result = existing.combined(with: grown, mode: quickSubtract ? .subtract : .add)
        model.setSelectionLive(result.isEmpty ? nil : result)
    }

    // MARK: Path editing

    private func activeShape() -> (index: Int, shape: ShapeContent)? {
        let doc = model.document
        guard let shape = doc.activeLayer.shape else { return nil }
        return (doc.activeIndex, shape)
    }

    /// The part of the canvas a shape (with its outline and the layer's effects) can touch.
    private func dirtyRect(of shape: ShapeContent, layer index: Int) -> IntRect {
        guard let b = shape.bounds else { return .zero }
        let rect = IntRect(x0: b.x0 - 2, y0: b.y0 - 2, x1: b.x1 + 2, y1: b.y1 + 2)
        return model.document.affectedRect(forChange: rect, inLayer: index)
    }

    private func pathEditDown(at p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        pathDrag = nil
        pathEditChanged = false
        guard let (index, shape) = activeShape() else {
            NSSound.beep()
            controller?.showStatusMessage("Select a shape layer to edit its path.")
            return
        }
        if let reason = model.moveBlockedReason {
            NSSound.beep()
            controller?.showStatusMessage(reason)
            return
        }
        let reach = Double(7 / zoom)
        let x = Double(p.x), y = Double(p.y)
        // The selected anchor's curve handles are picked before anything else.
        if let s = selectedAnchor, shape.anchors.indices.contains(s) {
            let a = shape.anchors[s]
            if (a.outX != a.x || a.outY != a.y) && hypot(a.outX - x, a.outY - y) <= reach {
                pathDrag = .handle(s, outgoing: true)
                return
            }
            if (a.inX != a.x || a.inY != a.y) && hypot(a.inX - x, a.inY - y) <= reach {
                pathDrag = .handle(s, outgoing: false)
                return
            }
        }
        if let i = shape.anchorIndex(nearX: x, y: y, radius: reach) {
            selectedAnchor = i
            if modifiers.contains(.option) {
                var edited = shape
                edited.toggleSmooth(i)
                model.perform("Convert Anchor") { $0.setShape(edited, at: index) }
            } else {
                pathDrag = .anchor(i)
            }
            needsDisplay = true
            return
        }
        // Clicking the outline adds an anchor there, ready to be dragged.
        if let hit = shape.nearestOutlinePoint(toX: x, y: y, tolerance: reach) {
            var edited = shape
            if let added = edited.insertAnchor(segment: hit.segment, t: hit.t) {
                var doc = model.document
                doc.setShape(edited, at: index)
                model.setDocumentLive(doc, dirty: dirtyRect(of: shape, layer: index))
                selectedAnchor = added
                pathDrag = .anchor(added)
                pathEditChanged = true
            }
            needsDisplay = true
            return
        }
        selectedAnchor = nil
        needsDisplay = true
    }

    private func pathEditDragged(to p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let drag = pathDrag, let (index, shape) = activeShape() else { return }
        var edited = shape
        switch drag {
        case .anchor(let i):
            edited.moveAnchor(i, toX: Double(p.x), y: Double(p.y))
        case .handle(let i, let outgoing):
            // Option breaks the pair, so one side of the curve can be bent on its own.
            edited.moveHandle(i, outgoing: outgoing, toX: Double(p.x), y: Double(p.y), mirrored: !modifiers.contains(.option))
        }
        if edited == shape { return }
        var doc = model.document
        doc.setShape(edited, at: index)
        model.setDocumentLive(doc, dirty: dirtyRect(of: shape, layer: index).union(dirtyRect(of: edited, layer: index)))
        pathEditChanged = true
        needsDisplay = true
    }

    /// Removes the selected anchor (Delete with the Edit Path tool). Returns false if there was nothing to remove.
    @discardableResult
    func deleteSelectedAnchor() -> Bool {
        guard model.tool == .pathEdit, let s = selectedAnchor, let (index, shape) = activeShape() else { return false }
        var edited = shape
        guard edited.removeAnchor(s) else {
            NSSound.beep()
            controller?.showStatusMessage("A shape needs at least three points.")
            return true
        }
        selectedAnchor = nil
        model.perform("Delete Anchor") { $0.setShape(edited, at: index) }
        return true
    }

    // MARK: Snapping

    /// Positions things snap to: guides and the canvas edges (and optionally its centre).
    private func snapTargets(includeCenter: Bool) -> (xs: [CGFloat], ys: [CGFloat]) {
        let doc = model.document
        var xs: [CGFloat] = [0, CGFloat(doc.width)], ys: [CGFloat] = [0, CGFloat(doc.height)]
        if includeCenter {
            xs.append(CGFloat(doc.width) / 2)
            ys.append(CGFloat(doc.height) / 2)
        }
        if model.options.showGuides {
            for g in doc.guides {
                if g.vertical { xs.append(CGFloat(g.position)) } else { ys.append(CGFloat(g.position)) }
            }
        }
        return (xs, ys)
    }

    /// The smallest shift that puts one of `values` exactly on a target, if one is close enough.
    private func snapOffset(_ values: [CGFloat], to targets: [CGFloat]) -> CGFloat {
        let reach = 6 / zoom
        var best: CGFloat = 0, bestDistance = CGFloat.infinity
        for v in values {
            for t in targets where abs(t - v) <= reach && abs(t - v) < bestDistance {
                bestDistance = abs(t - v)
                best = t - v
            }
        }
        return best
    }

    private func snappedPoint(_ p: CGPoint) -> CGPoint {
        guard model.options.snap else { return p }
        let targets = snapTargets(includeCenter: false)
        return CGPoint(x: p.x + snapOffset([p.x], to: targets.xs), y: p.y + snapOffset([p.y], to: targets.ys))
    }

    // MARK: Pen

    /// Turns the path drawn so far into a vector shape layer filled with the foreground colour.
    func finishPenPath() {
        let anchors = penAnchors
        penAnchors = []
        penDragging = false
        needsDisplay = true
        let curved = anchors.contains { $0.outX != $0.x || $0.outY != $0.y }
        guard anchors.count >= 3 || (anchors.count == 2 && curved) else { return }
        let shape = ShapeContent(anchors: anchors, closed: true, fill: model.foreground)
        model.perform("Pen Shape") { $0.addShapeLayer(shape) }
    }

    /// The pen path as a selection instead of a layer.
    func penPathToSelection() {
        let anchors = penAnchors
        guard anchors.count >= 2 else { NSSound.beep(); return }
        penAnchors = []
        penDragging = false
        let doc = model.document
        let mask = ShapeContent(anchors: anchors, closed: true, fill: .black).coverage(width: doc.width, height: doc.height)
        applySelection(mask, mode: .replace, name: "Path to Selection")
        needsDisplay = true
    }

    // MARK: Dropped files

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFiles(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        guard !urls.isEmpty else { return false }
        let p = convert(sender.draggingLocation, from: nil)
        controller?.placeFiles(urls, at: CGPoint(x: p.x / zoom, y: p.y / zoom))
        return true
    }

    /// Shift constrains shapes to squares/circles and lines to 45° steps.
    private func constrained(_ p: CGPoint, modifiers: NSEvent.ModifierFlags) -> CGPoint {
        guard modifiers.contains(.shift), let a = dragStart else { return p }
        let dx = p.x - a.x, dy = p.y - a.y
        switch model.tool {
        case .shapeRect, .shapeEllipse, .crop:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -side : side), y: a.y + (dy < 0 ? -side : side))
        case .shapeLine, .gradient:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
        default:
            return p
        }
    }

    private func applyStroke(_ rect: IntRect) {
        guard let session = stroke, !rect.isEmpty else { return }
        let selection = model.document.effectiveSelection
        model.mutateActiveLayerLive(rect: rect) { bitmap in
            session.apply(to: &bitmap, rect: rect, selection: selection)
        }
    }

    private func applySelection(_ mask: Mask, mode: SelectionMode, name: String) {
        var result = mask
        if model.options.feather > 0 { result = result.feathered(radius: model.options.feather) }
        let doc = model.document
        if mode != .replace {
            let existing = doc.selection ?? Mask(width: doc.width, height: doc.height)
            result = existing.combined(with: result, mode: mode)
        }
        model.performOverlay(name) { $0.selection = result.isEmpty ? nil : result }
    }

    private func pickColor(at p: CGPoint, background: Bool) {
        let x = Int(floor(p.x)), y = Int(floor(p.y))
        guard model.document.bounds.contains(x: x, y: y) else { return }
        var color = model.composite[x, y]
        if color.a == 0 { return }
        color.a = 255
        if background { model.background = color } else { model.foreground = color }
    }

    // MARK: Crop

    func commitPendingCrop() {
        guard let rect = pendingCrop else { return }
        pendingCrop = nil
        model.perform("Crop") { $0.crop(to: rect) }
    }

    func cancelInteraction() {
        cancelFreeTransform()
        penAnchors = []
        penDragging = false
        pathDrag = nil
        pathEditChanged = false
        quickSession = nil
        quickSource = nil
        quickBase = nil
        guideDrag = nil
        pendingCrop = nil
        dragStart = nil
        dragCurrent = nil
        lassoPoints = []
        needsDisplay = true
    }

    // MARK: Picking layers

    /// With Auto-Select on, a click with the move tool makes the topmost layer under the pointer
    /// the active one; Command reverses the setting for one click. A click inside a selection
    /// keeps the current layer, so selected pixels can be dragged.
    private func pickLayer(at p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard model.options.autoSelect != modifiers.contains(.command) else { return }
        let doc = model.document
        let x = Int(floor(p.x)), y = Int(floor(p.y))
        if let selection = doc.effectiveSelection, selection[x, y] > 0 { return }
        guard let hit = doc.layerIndex(atX: x, y: y), hit != doc.activeIndex else { return }
        // Clicking inside a group that is already selected as a whole keeps the group, so it moves together.
        if doc.activeLayer.isGroup, doc.blockRange(at: doc.activeIndex).contains(hit) { return }
        model.setActiveLayer(hit)
        controller?.showStatusMessage("Selected “\(doc.layers[hit].name)”.")
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { endSpaceHand() } else { super.keyUp(with: event) }
    }

    private func endSpaceHand() {
        guard spaceHeld else { return }
        spaceHeld = false
        if handStart == nil { window?.invalidateCursorRects(for: self) }
    }

    override func resignFirstResponder() -> Bool {
        endSpaceHand()
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if flags.isEmpty, event.keyCode == 49 {
            // Space: a temporary hand tool.
            if !spaceHeld, transform == nil {
                spaceHeld = true
                NSCursor.openHand.set()
            }
            return
        }
        if flags.isEmpty, event.keyCode == 48 {
            controller?.togglePanels(nil)
            return
        }
        switch event.keyCode {
        case 36, 76:  // return, enter
            if transform != nil { commitFreeTransform(); return }
            if !penAnchors.isEmpty { finishPenPath(); return }
            if pendingCrop != nil { commitPendingCrop(); return }
        case 53:  // escape
            cancelInteraction()
            return
        case 51, 117:  // delete, forward delete
            if flags.isEmpty && !penAnchors.isEmpty {
                penAnchors.removeLast()
                needsDisplay = true
                return
            }
            if flags.isEmpty && deleteSelectedAnchor() { return }
            // With a selection, Delete clears the selected pixels; without one it deletes the layer.
            if flags.isEmpty {
                if model.document.effectiveSelection != nil {
                    controller?.clearSelection(nil)
                } else {
                    controller?.requestDeleteLayer(nil)
                }
                return
            }
        default:
            break
        }
        guard flags.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let shift = event.modifierFlags.contains(.shift)
        switch chars {
        case "x": model.swapColors()
        case "d": model.resetColors()
        case "[": controller?.adjustBrushSize(by: -1)
        case "]": controller?.adjustBrushSize(by: 1)
        case "{": controller?.adjustBrushHardness(by: -1)
        case "}": controller?.adjustBrushHardness(by: 1)
        case "f": window?.toggleFullScreen(nil)
        case "0": controller?.setOpacityFromKey(1)
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            controller?.setOpacityFromKey(Double(Int(chars) ?? 10) / 10)
        default:
            if let tool = toolForKey(chars, cycling: shift) {
                if tool != model.tool { controller?.selectTool(tool) }
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// The tool a shortcut key selects: the one last used from its group, or with Shift
    /// (when a tool of the group is already active) the next one in the group.
    func toolForKey(_ key: String, cycling: Bool) -> Tool? {
        let group = Tool.group(forKey: key)
        guard !group.isEmpty else { return nil }
        if let current = group.firstIndex(of: model.tool) {
            return cycling ? group[(current + 1) % group.count] : model.tool
        }
        return model.lastToolForKey[key] ?? group[0]
    }

    // MARK: Free transform

    /// An in-progress free transform of the active layer (or of the selected pixels).
    private struct TransformSession {
        let origin: Document
        let floating: Bitmap
        /// The layer with the selected pixels lifted out; nil when the whole layer is transformed.
        let hole: Bitmap?
        let mask: Mask?
        /// Bounds of the content before the transform, in document coordinates.
        let box: CGRect
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var degrees: CGFloat = 0
        var offset = CGPoint.zero

        var center: CGPoint { CGPoint(x: box.midX + offset.x, y: box.midY + offset.y) }
        var halfWidth: CGFloat { box.width * scaleX / 2 }
        var halfHeight: CGFloat { box.height * scaleY / 2 }

        /// Box-local coordinates (unrotated, centred) to document coordinates.
        func toDocument(_ local: CGPoint) -> CGPoint {
            let r = degrees * .pi / 180
            return CGPoint(x: center.x + local.x * cos(r) - local.y * sin(r), y: center.y + local.x * sin(r) + local.y * cos(r))
        }

        func toLocal(_ p: CGPoint) -> CGPoint {
            let r = degrees * .pi / 180
            let dx = p.x - center.x, dy = p.y - center.y
            return CGPoint(x: dx * cos(r) + dy * sin(r), y: -dx * sin(r) + dy * cos(r))
        }

        /// Position of a handle; hx and hy are -1, 0 or 1.
        func handle(_ hx: Int, _ hy: Int) -> CGPoint {
            toDocument(CGPoint(x: CGFloat(hx) * halfWidth, y: CGFloat(hy) * halfHeight))
        }
    }

    private enum TransformDragKind {
        case move, rotate
        case handle(hx: Int, hy: Int)
    }

    private struct TransformDrag {
        let kind: TransformDragKind
        let start: CGPoint
        let initial: TransformSession
    }

    private static let handleOffsets: [(Int, Int)] = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]

    var isTransforming: Bool { transform != nil }

    /// Starts an on-canvas transform with handles. Return applies it, Esc cancels.
    @discardableResult
    func beginFreeTransform() -> Bool {
        guard transform == nil else { return true }
        let doc = model.document
        let layer = doc.activeLayer
        if let reason = model.moveBlockedReason {
            NSSound.beep()
            controller?.showStatusMessage(reason)
            return false
        }
        var floating = layer.bitmap
        var hole: Bitmap?
        if let selection = doc.effectiveSelection, !layer.isGroup {
            guard model.canPaintOnActiveLayer else {
                NSSound.beep()
                controller?.showStatusMessage(model.paintBlockedReason ?? "")
                return false
            }
            floating = layer.bitmap.masked(by: selection)
            var rest = layer.bitmap
            rest.clear(mask: selection)
            hole = rest
        }
        // The whole layer (or group) is transformed unless only a selection is.
        guard let box = hole != nil ? floating.contentBounds() : doc.contentBounds(at: doc.activeIndex) else {
            NSSound.beep()
            controller?.showStatusMessage("There is nothing to transform.")
            return false
        }
        pendingCrop = nil
        transformDirty = nil
        transform = TransformSession(origin: doc, floating: floating, hole: hole, mask: nil, box: box.cgRect)
        controller?.showStatusMessage("Drag handles to scale, outside to rotate, inside to move. Return applies, Esc cancels.")
        needsDisplay = true
        return true
    }

    /// Document position of a transform handle (hx, hy in -1...1), for hit-testing and tests.
    func transformHandlePoint(_ hx: Int, _ hy: Int) -> CGPoint? { transform?.handle(hx, hy) }

    private func transformDown(at p: CGPoint) {
        guard let t = transform else { return }
        let reach = 8 / zoom
        for (hx, hy) in CanvasView.handleOffsets {
            let h = t.handle(hx, hy)
            if hypot(h.x - p.x, h.y - p.y) <= reach {
                transformDrag = TransformDrag(kind: .handle(hx: hx, hy: hy), start: p, initial: t)
                return
            }
        }
        let local = t.toLocal(p)
        let inside = abs(local.x) <= t.halfWidth && abs(local.y) <= t.halfHeight
        transformDrag = TransformDrag(kind: inside ? .move : .rotate, start: p, initial: t)
    }

    private func transformDragged(to p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard var t = transform, let drag = transformDrag else { return }
        let initial = drag.initial
        switch drag.kind {
        case .move:
            t.offset = CGPoint(x: initial.offset.x + (p.x - drag.start.x).rounded(), y: initial.offset.y + (p.y - drag.start.y).rounded())
        case .rotate:
            let c = initial.center
            let delta = atan2(p.y - c.y, p.x - c.x) - atan2(drag.start.y - c.y, drag.start.x - c.x)
            var degrees = initial.degrees + delta * 180 / .pi
            if modifiers.contains(.shift) { degrees = (degrees / 15).rounded() * 15 }
            t.degrees = degrees
        case .handle(let hx, let hy):
            // The opposite edge (or corner) stays where it is; the dragged one follows the pointer.
            let local = initial.toLocal(p)
            var newHalfW = initial.halfWidth, newHalfH = initial.halfHeight
            if hx != 0 { newHalfW = max(0.5, (CGFloat(hx) * local.x + initial.halfWidth) / 2) }
            if hy != 0 { newHalfH = max(0.5, (CGFloat(hy) * local.y + initial.halfHeight) / 2) }
            if modifiers.contains(.shift), hx != 0, hy != 0 {
                let factor = max(newHalfW / initial.halfWidth, newHalfH / initial.halfHeight)
                newHalfW = initial.halfWidth * factor
                newHalfH = initial.halfHeight * factor
            }
            let shift = CGPoint(x: CGFloat(hx) * (newHalfW - initial.halfWidth), y: CGFloat(hy) * (newHalfH - initial.halfHeight))
            let newCenter = initial.toDocument(shift)
            t.scaleX = newHalfW * 2 / initial.box.width
            t.scaleY = newHalfH * 2 / initial.box.height
            t.offset = CGPoint(x: newCenter.x - initial.box.midX, y: newCenter.y - initial.box.midY)
        }
        transform = t
        applyTransformPreview()
    }

    private func applyTransformPreview() {
        guard let t = transform else { return }
        var doc = t.origin
        let index = doc.activeIndex
        if var rest = t.hole {
            let moved = t.floating.transformed(scaleX: Double(t.scaleX), scaleY: Double(t.scaleY), degrees: Double(t.degrees),
                                               pivotX: Double(t.box.midX), pivotY: Double(t.box.midY),
                                               offsetX: Double(t.offset.x), offsetY: Double(t.offset.y))
            rest.draw(moved, atX: 0, y: 0)
            doc.layers[index].bitmap = rest
            doc.selection = nil
        } else {
            // Shape and placed layers are redrawn from their source, so they stay sharp.
            let affine = Affine.scaleRotate(scaleX: Double(t.scaleX), scaleY: Double(t.scaleY), degrees: Double(t.degrees),
                                            pivotX: Double(t.box.midX), pivotY: Double(t.box.midY),
                                            offsetX: Double(t.offset.x), offsetY: Double(t.offset.y))
            for i in doc.blockRange(at: index) { doc.transformLayer(at: i, by: affine) }
        }
        // Redraw only where the content was and where it is now.
        let corners = [t.handle(-1, -1), t.handle(1, -1), t.handle(1, 1), t.handle(-1, 1)]
        let xs = corners.map { Double($0.x) }, ys = corners.map { Double($0.y) }
        let margin = model.maxStyleMargin + 3
        let now = IntRect(x0: xs.min()!, y0: ys.min()!, x1: xs.max()!, y1: ys.max()!).insetBy(-margin)
        let before = transformDirty ?? IntRect(x0: Double(t.box.minX), y0: Double(t.box.minY),
                                               x1: Double(t.box.maxX), y1: Double(t.box.maxY)).insetBy(-margin)
        transformDirty = now
        model.setDocumentLive(doc, dirty: now.union(before))
        needsDisplay = true
    }

    func commitFreeTransform() {
        guard let t = transform else { return }
        transform = nil
        transformDrag = nil
        if t.scaleX != 1 || t.scaleY != 1 || t.degrees != 0 || t.offset != .zero {
            model.commit("Free Transform")
        }
        needsDisplay = true
    }

    func cancelFreeTransform() {
        guard let t = transform else { return }
        transform = nil
        transformDrag = nil
        model.setDocumentLive(t.origin)
        needsDisplay = true
    }

    private func drawTransformOverlay(_ ctx: CGContext) {
        guard let t = transform else { return }
        func view(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom, y: p.y * zoom) }
        let outline = CGMutablePath()
        outline.addLines(between: [t.handle(-1, -1), t.handle(1, -1), t.handle(1, 1), t.handle(-1, 1)].map(view))
        outline.closeSubpath()
        strokeOverlayPath(ctx, outline, dashed: false)
        ctx.saveGState()
        ctx.setLineWidth(1)
        for (hx, hy) in CanvasView.handleOffsets {
            let c = view(t.handle(hx, hy))
            let square = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(square)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.stroke(square)
        }
        ctx.restoreGState()
    }

    /// Renders the view offscreen (used by the self-test).
    func snapshot() -> NSBitmapImageRep? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}
