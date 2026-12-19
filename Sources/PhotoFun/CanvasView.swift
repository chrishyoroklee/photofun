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
    private(set) var pendingCrop: IntRect?
    private var cloneSource: CGPoint?
    private var cloneOffset: (dx: Int, dy: Int)?
    private var hoverPoint: CGPoint?

    private var antsPhase: CGFloat = 0
    private var antsTimer: Timer?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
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
        cachedImage = nil
        if let r = rect {
            setNeedsDisplay(viewRect(r).insetBy(dx: -2, dy: -2))
        } else {
            updateFrameSize()
            if let crop = pendingCrop, crop.intersection(model.document.bounds) != crop { pendingCrop = nil }
            needsDisplay = true
        }
        updateAntsTimer()
    }

    func toolChanged() {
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
        if cachedImage == nil { cachedImage = ImageCodec.cgImage(from: model.composite) }
        if let image = cachedImage {
            ctx.saveGState()
            ctx.interpolationQuality = zoom >= 1.5 ? .none : .medium
            ctx.translateBy(x: 0, y: docRect.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: docRect.width, height: docRect.height))
            ctx.restoreGState()
        }

        drawSelectionOutline(ctx)
        drawInteractionOverlay(ctx)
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
        default:
            break
        }

        if model.tool.usesBrush, let p = hoverPoint {
            let d = CGFloat(model.tool == .pencil ? max(1, model.options.brushSize) : model.options.brushSize) * zoom
            let r = CGRect(x: p.x * zoom - d / 2, y: p.y * zoom - d / 2, width: d, height: d)
            strokeOverlayPath(ctx, CGPath(ellipseIn: r, transform: nil), dashed: false)
        }
        if model.tool == .clone, let s = cloneSource {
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
        if model.tool == .hand, let clip = enclosingScrollView?.contentView {
            handStart = (event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.set()
            return
        }
        toolDown(at: documentPoint(for: event), modifiers: event.modifierFlags)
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
        toolDragged(to: p, modifiers: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        if handStart != nil {
            handStart = nil
            NSCursor.openHand.set()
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
        controller?.showStatusMessage(model.document.activeLayer.locked ? "The layer is locked." : "The layer is hidden.")
        return false
    }

    func toolDown(at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        let doc = model.document
        switch model.tool {
        case .brush, .pencil, .eraser, .clone:
            if model.tool == .clone && modifiers.contains(.option) {
                cloneSource = p
                cloneOffset = nil
                controller?.showStatusMessage("Clone source set.")
                needsDisplay = true
                return
            }
            guard requirePaintableLayer() else { return }
            let o = model.options
            let kind: StrokeKind
            var settings = BrushSettings(size: o.brushSize, hardness: o.hardness, opacity: o.opacity)
            switch model.tool {
            case .eraser:
                kind = .erase
            case .pencil:
                kind = .paint(model.foreground)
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
            default:
                kind = .paint(model.foreground)
            }
            var session = StrokeSession(base: doc.activeLayer.bitmap, settings: settings, kind: kind)
            let dirty = session.begin(x: Double(p.x), y: Double(p.y))
            stroke = session
            applyStroke(dirty)

        case .marqueeRect, .marqueeEllipse, .gradient, .shapeRect, .shapeEllipse, .shapeLine, .crop:
            if model.tool != .marqueeRect && model.tool != .marqueeEllipse && model.tool != .crop {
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
            let source = model.options.sampleAllLayers ? model.composite : doc.activeLayer.bitmap
            let mask = source.floodMask(x: x, y: y, tolerance: Int(model.options.tolerance), contiguous: model.options.contiguous)
            applySelection(mask, mode: selectionMode(for: modifiers), name: "Magic Wand")

        case .bucket:
            let x = Int(floor(p.x)), y = Int(floor(p.y))
            guard doc.bounds.contains(x: x, y: y), requirePaintableLayer() else { return }
            let source = model.options.sampleAllLayers ? model.composite : doc.activeLayer.bitmap
            let mask = source.floodMask(x: x, y: y, tolerance: Int(model.options.tolerance), contiguous: model.options.contiguous)
            let color = model.foreground, opacity = model.options.opacity
            model.perform("Paint Bucket") { d in
                d.modifyActiveLayer { $0.fill(color, mask: mask, opacity: opacity) }
            }

        case .eyedropper:
            pickColor(at: p, background: modifiers.contains(.option))

        case .move:
            guard requirePaintableLayer() else { return }
            dragStart = p
            moveOrigin = doc
            moveDidChange = false
            if let sel = doc.effectiveSelection {
                moveFloating = doc.activeLayer.bitmap.masked(by: sel)
                var hole = doc.activeLayer.bitmap
                hole.clear(mask: sel)
                moveHole = hole
            } else {
                moveFloating = nil
                moveHole = nil
            }

        case .text, .zoom, .hand:
            break
        }
    }

    func toolDragged(to p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        switch model.tool {
        case .brush, .pencil, .eraser, .clone:
            guard stroke != nil else { return }
            let dirty = stroke!.move(toX: Double(p.x), y: Double(p.y))
            applyStroke(dirty)

        case .marqueeRect, .marqueeEllipse, .gradient, .shapeRect, .shapeEllipse, .shapeLine, .crop:
            guard dragStart != nil else { return }
            dragCurrent = constrained(p, modifiers: modifiers)
            needsDisplay = true

        case .lasso:
            guard !lassoPoints.isEmpty else { return }
            lassoPoints.append(p)
            needsDisplay = true

        case .eyedropper:
            pickColor(at: p, background: modifiers.contains(.option))

        case .move:
            guard let start = dragStart, let origin = moveOrigin else { return }
            let dx = Int((p.x - start.x).rounded()), dy = Int((p.y - start.y).rounded())
            var doc = origin
            if let floating = moveFloating, var hole = moveHole {
                hole.draw(floating.translated(dx: dx, dy: dy), atX: 0, y: 0)
                doc.layers[doc.activeIndex].bitmap = hole
                doc.selection = origin.selection?.translated(dx: dx, dy: dy)
            } else {
                doc.layers[doc.activeIndex].bitmap = origin.activeLayer.bitmap.translated(dx: dx, dy: dy)
            }
            moveDidChange = dx != 0 || dy != 0
            model.setDocumentLive(doc)

        default:
            break
        }
    }

    func toolUp(at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        let doc = model.document
        let w = doc.width, h = doc.height
        defer {
            dragStart = nil
            dragCurrent = nil
            lassoPoints = []
            needsDisplay = true
        }
        switch model.tool {
        case .brush, .pencil, .eraser, .clone:
            guard stroke != nil else { return }
            stroke = nil
            model.commit(model.tool.title)

        case .marqueeRect, .marqueeEllipse:
            guard let a = dragStart, let b = dragCurrent else { return }
            let rect = IntRect(x0: Double(a.x).rounded(), y0: Double(a.y).rounded(), x1: Double(b.x).rounded(), y1: Double(b.y).rounded())
            if rect.width < 1 || rect.height < 1 {
                // A plain click clears the selection.
                if dragMode == .replace && doc.selection != nil {
                    model.perform("Deselect") { $0.selection = nil }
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
            let from = model.foreground
            let to = model.options.gradientToTransparent ? RGBA(r: from.r, g: from.g, b: from.b, a: 0) : model.background
            let shape = model.options.gradientShape, opacity = model.options.opacity
            model.perform("Gradient") { d in
                d.modifyActiveLayer {
                    $0.drawGradient(from: from, to: to, x0: Double(a.x), y0: Double(a.y), x1: Double(b.x), y1: Double(b.y),
                                    shape: shape, opacity: opacity)
                }
            }

        case .shapeRect, .shapeEllipse, .shapeLine:
            guard let a = dragStart, let b = dragCurrent, hypot(a.x - b.x, a.y - b.y) >= 1 else { return }
            let kind: ShapeKind = model.tool == .shapeRect ? .rectangle : (model.tool == .shapeEllipse ? .ellipse : .line)
            let mask = Mask.shape(kind, width: w, height: h, x0: Double(a.x), y0: Double(a.y), x1: Double(b.x), y1: Double(b.y),
                                  filled: model.options.shapeFilled, strokeWidth: model.options.strokeWidth)
            let color = model.foreground, opacity = model.options.opacity
            model.perform(model.tool.title) { d in
                d.modifyActiveLayer { $0.fill(color, mask: mask, opacity: opacity) }
            }

        case .crop:
            guard let a = dragStart, let b = dragCurrent else { return }
            let rect = IntRect(x0: Double(a.x).rounded(), y0: Double(a.y).rounded(), x1: Double(b.x).rounded(), y1: Double(b.y).rounded())
                .intersection(doc.bounds)
            pendingCrop = rect.width >= 1 && rect.height >= 1 ? rect : nil
            if pendingCrop != nil { controller?.showStatusMessage("Press Return to crop, Esc to cancel.") }

        case .move:
            if moveDidChange { model.commit("Move") }
            moveOrigin = nil
            moveFloating = nil
            moveHole = nil
            moveDidChange = false

        case .text:
            controller?.promptForText(at: p)

        case .zoom:
            controller?.setZoom(zoom * (modifiers.contains(.option) ? 0.5 : 2), anchor: p)

        case .wand, .bucket, .eyedropper, .hand:
            break
        }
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
        model.perform(name) { $0.selection = result.isEmpty ? nil : result }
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
        pendingCrop = nil
        dragStart = nil
        dragCurrent = nil
        lassoPoints = []
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        switch event.keyCode {
        case 36, 76:  // return, enter
            if pendingCrop != nil { commitPendingCrop(); return }
        case 53:  // escape
            cancelInteraction()
            return
        case 51, 117:  // delete, forward delete
            if flags.isEmpty { controller?.clearSelection(nil); return }
        default:
            break
        }
        guard flags.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch chars {
        case "x": model.swapColors()
        case "d": model.resetColors()
        case "[": controller?.adjustBrushSize(by: -1)
        case "]": controller?.adjustBrushSize(by: 1)
        default:
            if let tool = Tool.allCases.first(where: { $0.key == chars }) {
                controller?.selectTool(tool)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// Renders the view offscreen (used by the self-test).
    func snapshot() -> NSBitmapImageRep? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}
