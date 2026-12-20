import Foundation

public enum CanvasAnchor {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var fractions: (Double, Double) {
        switch self {
        case .topLeft: return (0, 0)
        case .top: return (0.5, 0)
        case .topRight: return (1, 0)
        case .left: return (0, 0.5)
        case .center: return (0.5, 0.5)
        case .right: return (1, 0.5)
        case .bottomLeft: return (0, 1)
        case .bottom: return (0.5, 1)
        case .bottomRight: return (1, 1)
        }
    }
}

/// A layered image. Layers are stored bottom-first and are all the size of the canvas.
/// Being a value type, a `Document` can be snapshotted for undo by simple assignment.
public struct Document: Equatable {
    public private(set) var width: Int
    public private(set) var height: Int
    public var layers: [Layer]
    public var activeIndex: Int
    /// nil means "no selection" (operations affect the whole layer).
    public var selection: Mask?
    /// Ruler guides, in canvas pixels.
    public var guides: [Guide] = []
    var layerCounter: Int = 1
    var idCounter: Int = 0

    public init(width: Int, height: Int, background: RGBA? = .white) {
        self.width = max(1, width)
        self.height = max(1, height)
        let w = max(1, width), h = max(1, height)
        let bitmap = background.map { Bitmap(width: w, height: h, fill: $0) } ?? Bitmap(width: w, height: h)
        self.layers = [Layer(name: background == nil ? "Layer 1" : "Background", bitmap: bitmap)]
        self.activeIndex = 0
        fixStructure()
    }

    /// Single-layer document from an image.
    public init(bitmap: Bitmap, layerName: String = "Background") {
        self.width = max(1, bitmap.width)
        self.height = max(1, bitmap.height)
        self.layers = [Layer(name: layerName, bitmap: bitmap.width > 0 && bitmap.height > 0 ? bitmap : Bitmap(width: 1, height: 1))]
        self.activeIndex = 0
        fixStructure()
    }

    init(width: Int, height: Int, layers: [Layer], activeIndex: Int) {
        self.width = width; self.height = height
        self.layers = layers
        self.activeIndex = min(max(0, activeIndex), layers.count - 1)
        self.layerCounter = layers.count
        fixStructure()
    }

    public var bounds: IntRect { IntRect(x: 0, y: 0, width: width, height: height) }

    public var activeLayer: Layer {
        get { layers[activeIndex] }
        set { layers[activeIndex] = newValue }
    }

    /// Selection with fully-empty masks normalised to "nothing selected".
    public var effectiveSelection: Mask? {
        guard let s = selection, !s.isEmpty else { return nil }
        return s
    }

    // MARK: Compositing

    /// Renders all visible layers into `out` (same size as the document) within `rect`.
    public func composite(into out: inout Bitmap, rect: IntRect? = nil) {
        precondition(out.width == width && out.height == height, "composite target size mismatch")
        let r = (rect ?? bounds).intersection(bounds)
        if r.isEmpty { return }
        let w = width
        out.data.withUnsafeMutableBufferPointer { o in
            for y in r.y..<r.maxY {
                let start = (y * w + r.x) * 4
                for k in 0..<(r.width * 4) { o[start + k] = 0 }
            }
        }
        renderMembers(of: nil, in: 0..<layers.count, onto: &out, rect: r)
    }

    public func flattenedBitmap() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        composite(into: &out)
        return out
    }

    /// The region of the composite that must be redrawn when `rect` of a layer's pixels change
    /// (layer effects such as shadows reach beyond the pixels themselves).
    public func affectedRect(forChange rect: IntRect, inLayer index: Int) -> IntRect {
        guard layers.indices.contains(index) else { return rect.intersection(bounds) }
        let m = layers[index].style.margin
        return rect.insetBy(-m).intersection(bounds)
    }

    /// Draws one layer (pixels, mask, effects, or adjustment) onto `out` within `r`.
    static func render(_ layer: Layer, onto out: inout Bitmap, rect r: IntRect) {
        if let adjustment = layer.adjustment {
            applyAdjustment(adjustment, to: &out, rect: r, opacity: layer.opacity, mask: layer.activeMask)
            return
        }
        if layer.style.isEmpty {
            blendPixels(of: layer, onto: &out, rect: r, opacity: layer.opacity, mode: layer.blendMode, mask: layer.activeMask)
        } else {
            renderStyled(layer, onto: &out, rect: r)
        }
    }

    /// Blends a layer's pixels, wherever they are stored, onto `dst` within `r`.
    static func blendPixels(of layer: Layer, onto dst: inout Bitmap, rect r: IntRect, opacity: Double, mode: BlendMode,
                            mask: Mask? = nil) {
        let s = layer.stored
        guard let f = s.frame else {
            blend(s.bitmap, onto: &dst, rect: r, opacity: opacity, mode: mode, mask: mask)
            return
        }
        let area = r.intersection(f)
        if area.isEmpty { return }
        blend(s.bitmap, origin: (f.x, f.y), onto: &dst, rect: area, opacity: opacity, mode: mode, mask: mask)
    }

    /// Stores every layer except the active one cropped to its content, which is what keeps
    /// documents with many small layers on a large canvas affordable.
    public mutating func packInactiveLayers() {
        for i in layers.indices where i != activeIndex { layers[i].pack() }
    }

    /// Bytes of layer pixel data held by the document.
    public var pixelBytes: Int { layers.reduce(0) { $0 + $1.storedPixelBytes } }

    /// Blends `src` onto `dst` within `r`. `src` may be a smaller bitmap whose top-left sits at `origin`.
    static func blend(_ src: Bitmap, origin: (x: Int, y: Int) = (0, 0), onto dst: inout Bitmap, rect r: IntRect,
                      opacity: Double, mode: BlendMode, mask: Mask? = nil) {
        let w = dst.width
        let sw = src.width
        let op = Int((clamp01(opacity) * 255).rounded())
        if op == 0 || r.isEmpty { return }
        let srcRect = IntRect(x: origin.x, y: origin.y, width: src.width, height: src.height)
        precondition(srcRect.intersection(r) == r, "blend rect outside the source")
        dst.data.withUnsafeMutableBufferPointer { dp in
            let base = dp.baseAddress!
            let d = SharedBuffer(base: base)
            src.data.withUnsafeBufferPointer { s in
                parallelRanges(r.height, workPerItem: r.width * 4) { rows in
                for y in (r.y + rows.lowerBound)..<(r.y + rows.upperBound) {
                    var i = (y * w + r.x) * 4
                    var si = ((y - origin.y) * sw + (r.x - origin.x)) * 4
                    for x in r.x..<r.maxX {
                        defer { i += 4; si += 4 }
                        var sa = Int(s[si + 3])
                        if sa == 0 { continue }
                        if op != 255 { sa = (sa * op + 127) / 255 }
                        if let m = mask {
                            sa = (sa * Int(m.data[y * w + x]) + 127) / 255
                            if sa == 0 { continue }
                        }
                        let da = Int(d[i + 3])
                        if mode == .normal || da == 0 {
                            blendNormal(base + i, Int(s[si]), Int(s[si + 1]), Int(s[si + 2]), sa)
                            continue
                        }
                        let fa = Float(sa) / 255, ba = Float(da) / 255
                        let outA = fa + ba * (1 - fa)
                        let wSrc = (1 - ba) * fa, wBoth = ba * fa, wDst = (1 - fa) * ba
                        for c in 0..<3 {
                            let cs = Float(s[si + c]) / 255, cb = Float(d[i + c]) / 255
                            let v = (wSrc * cs + wBoth * mode.apply(cb, cs) + wDst * cb) / outA
                            d[i + c] = clampByte(v * 255)
                        }
                        d[i + 3] = clampByte(outA * 255)
                    }
                }
                }
            }
        }
    }

    /// Recolours what has been composited so far (adjustment layers).
    static func applyAdjustment(_ adjustment: Adjustment, to out: inout Bitmap, rect r: IntRect, opacity: Double, mask: Mask?) {
        var region = out.cropped(to: r)
        adjustment.apply(to: &region)
        let w = out.width
        let op = Int((clamp01(opacity) * 255).rounded())
        if op == 0 { return }
        out.data.withUnsafeMutableBufferPointer { o in
            region.data.withUnsafeBufferPointer { a in
                for y in r.y..<r.maxY {
                    for x in r.x..<r.maxX {
                        let i = (y * w + x) * 4
                        if o[i + 3] == 0 { continue }
                        var weight: Int = op
                        if let m = mask { weight = (weight * Int(m.data[y * w + x]) + 127) / 255 }
                        if weight == 0 { continue }
                        let ai: Int = ((y - r.y) * r.width + (x - r.x)) * 4
                        for c in 0..<3 {
                            let from: Int = Int(o[i + c]) * (255 - weight)
                            let to: Int = Int(a[ai + c]) * weight
                            o[i + c] = UInt8((from + to + 127) / 255)
                        }
                    }
                }
            }
        }
    }

    // MARK: Layer management

    mutating func nextLayerName() -> String {
        layerCounter += 1
        return "Layer \(layerCounter)"
    }

    /// Adds an empty layer above the active one and makes it active.
    @discardableResult
    public mutating func addLayer(name: String? = nil, bitmap: Bitmap? = nil) -> Int {
        let bmp = bitmap ?? Bitmap(width: width, height: height)
        precondition(bmp.width == width && bmp.height == height, "layer size mismatch")
        let index = min(layers.count, activeIndex + 1)
        var layer = Layer(name: name ?? nextLayerName(), bitmap: bmp)
        layer.id = newID()
        layer.parentID = layers.indices.contains(activeIndex) ? layers[activeIndex].parentID : nil
        layers.insert(layer, at: index)
        activeIndex = index
        return index
    }

    /// Removes a layer. The last remaining layer cannot be removed.
    @discardableResult
    public mutating func deleteLayer(at index: Int) -> Bool {
        guard layers.indices.contains(index) else { return false }
        let block = blockRange(at: index)
        guard layers.count > block.count else { return false }
        layers.removeSubrange(block)
        if activeIndex >= block.upperBound {
            activeIndex -= block.count
        } else if activeIndex >= block.lowerBound {
            activeIndex = max(0, block.lowerBound - 1)
        }
        activeIndex = min(activeIndex, layers.count - 1)
        return true
    }

    @discardableResult
    public mutating func duplicateLayer(at index: Int) -> Int? {
        guard layers.indices.contains(index) else { return nil }
        let block = blockRange(at: index)
        var copies = Array(layers[block])
        // Fresh ids, with links inside the copied group pointing at the copies.
        var remap = [Int: Int]()
        for i in copies.indices {
            let id = newID()
            remap[copies[i].id] = id
            copies[i].id = id
        }
        for i in copies.indices {
            if let p = copies[i].parentID, let mapped = remap[p] { copies[i].parentID = mapped }
        }
        copies[copies.count - 1].name += " copy"
        layers.insert(contentsOf: copies, at: block.upperBound)
        activeIndex = block.upperBound + copies.count - 1
        return activeIndex
    }

    @discardableResult
    public mutating func moveLayer(from: Int, to: Int) -> Bool {
        guard layers.indices.contains(from), layers.indices.contains(to), from != to else { return false }
        guard !layers.contains(where: { $0.isGroup }) else { return false }  // grouped documents use moveLayerUp/Down
        let layer = layers.remove(at: from)
        layers.insert(layer, at: to)
        activeIndex = to
        return true
    }

    /// Merges the layer at `index` into the one below it, baking masks, effects and adjustments.
    @discardableResult
    public mutating func mergeDown(at index: Int) -> Bool {
        guard index > 0, layers.indices.contains(index), !layers[index - 1].isAdjustment,
              !layers[index].isGroup, !layers[index - 1].isGroup,
              layers[index].parentID == layers[index - 1].parentID else { return false }
        let upper = layers[index]
        var lower = layers[index - 1]
        var baked = Bitmap(width: width, height: height)
        var lowerNormal = lower
        lowerNormal.blendMode = .normal
        Document.render(lowerNormal, onto: &baked, rect: bounds)
        if upper.visible { Document.render(upper, onto: &baked, rect: bounds) }
        lower.bitmap = baked
        lower.opacity = 1
        lower.mask = nil
        lower.style = LayerStyle()
        layers[index - 1] = lower
        layers.remove(at: index)
        activeIndex = index - 1
        return true
    }

    /// Replaces a layer's mask, effects and text with plain pixels that look the same.
    public mutating func rasterizeLayer(at index: Int) {
        guard layers.indices.contains(index), !layers[index].isAdjustment, !layers[index].isGroup else { return }
        var source = layers[index]
        source.opacity = 1
        source.blendMode = .normal
        var baked = Bitmap(width: width, height: height)
        Document.render(source, onto: &baked, rect: bounds)
        layers[index].bitmap = baked
        layers[index].mask = nil
        layers[index].style = LayerStyle()
    }

    /// Adds an adjustment layer above the active layer.
    @discardableResult
    public mutating func addAdjustmentLayer(_ adjustment: Adjustment) -> Int {
        let index = addLayer(name: adjustment.kind.displayName, bitmap: Bitmap.blank(width: width, height: height))
        layers[index].adjustment = adjustment
        return index
    }

    public mutating func flatten() {
        let flat = flattenedBitmap()
        layers = [Layer(name: "Background", bitmap: flat)]
        activeIndex = 0
        fixStructure()
    }

    /// Composites all visible layers into a new layer on top ("stamp visible").
    public mutating func mergeVisibleToNewLayer() {
        let flat = flattenedBitmap()
        activeIndex = layers.count - 1
        addLayer(name: "Merged", bitmap: flat)
        layers[activeIndex].parentID = nil
    }

    // MARK: Whole-canvas geometry

    private mutating func mapLayers(newWidth: Int, newHeight: Int, _ f: (Bitmap) -> Bitmap) {
        for i in layers.indices {
            layers[i].bitmap = f(layers[i].bitmap)
            if let m = layers[i].mask { layers[i].mask = m.mapped(f) }
        }
        width = newWidth; height = newHeight
        selection = nil
        guides = []
    }

    public mutating func flipHorizontally() { mapLayers(newWidth: width, newHeight: height) { $0.flippedHorizontally() } }
    public mutating func flipVertically() { mapLayers(newWidth: width, newHeight: height) { $0.flippedVertically() } }

    public mutating func rotate(quarterTurns: Int) {
        let q = ((quarterTurns % 4) + 4) % 4
        if q == 0 { return }
        let swap = q != 2
        mapLayers(newWidth: swap ? height : width, newHeight: swap ? width : height) { $0.rotated(quarterTurns: q) }
    }

    /// Resamples the whole image ("Image Size").
    public mutating func resizeImage(width nw: Int, height nh: Int) {
        let nw = max(1, nw), nh = max(1, nh)
        mapLayers(newWidth: nw, newHeight: nh) { $0.resized(toWidth: nw, height: nh) }
    }

    public mutating func crop(to rect: IntRect) {
        let r = rect.intersection(bounds)
        if r.isEmpty { return }
        mapLayers(newWidth: r.width, newHeight: r.height) { $0.cropped(to: r) }
    }

    /// Changes the canvas without resampling ("Canvas Size"). Pixels previously moved off the
    /// canvas reappear if the new canvas covers them.
    public mutating func resizeCanvas(width nw: Int, height nh: Int, anchor: CanvasAnchor = .center) {
        let nw = max(1, nw), nh = max(1, nh)
        let (fx, fy) = anchor.fractions
        let ox = Int((Double(nw - width) * fx).rounded()), oy = Int((Double(nh - height) * fy).rounded())
        for i in layers.indices {
            layers[i] = layers[i].repositioned(dx: ox, dy: oy, canvasWidth: nw, canvasHeight: nh)
        }
        width = nw; height = nh
        selection = nil
        guides = guides.map { Guide(vertical: $0.vertical, position: $0.position + ($0.vertical ? ox : oy)) }

    }

    // MARK: Editing helpers

    /// Runs a pixel operation on the active layer, limited to the current selection if there is one.
    public mutating func modifyActiveLayer(_ body: (inout Bitmap) -> Void) {
        let original = layers[activeIndex].bitmap
        var result = original
        body(&result)
        precondition(result.width == width && result.height == height, "operation changed the layer size")
        layers[activeIndex].bitmap = Bitmap.mix(original: original, result: result, mask: effectiveSelection)
    }

    /// Runs a pixel operation on the active layer's mask (as a greyscale image), limited to the selection.
    public mutating func modifyActiveMask(_ body: (inout Bitmap) -> Void) {
        guard let mask = layers[activeIndex].mask else { return }
        let original = mask.bitmap
        var result = original
        body(&result)
        precondition(result.width == width && result.height == height, "operation changed the mask size")
        layers[activeIndex].mask = Mask(bitmap: Bitmap.mix(original: original, result: result, mask: effectiveSelection))
    }

    /// Copies the selected part of the active layer (or of all layers merged) trimmed to its bounds.
    public func copySelection(merged: Bool = false) -> (bitmap: Bitmap, x: Int, y: Int)? {
        var source = merged ? flattenedBitmap() : activeLayer.bitmap
        if let sel = effectiveSelection { source = source.masked(by: sel) }
        guard let box = source.contentBounds() else { return nil }
        return (source.cropped(to: box), box.x, box.y)
    }

    /// Erases the selection from the active layer (everything when nothing is selected).
    public mutating func clearSelection() {
        layers[activeIndex].bitmap.clear(mask: effectiveSelection)
    }

    /// Pastes an image as a new layer, top-left at (x, y); nil centres it on the canvas.
    public mutating func paste(_ image: Bitmap, atX x: Int? = nil, y: Int? = nil, name: String? = nil) {
        var bmp = Bitmap(width: width, height: height)
        bmp.draw(image, atX: x ?? (width - image.width) / 2, y: y ?? (height - image.height) / 2)
        addLayer(name: name, bitmap: bmp)
    }

    /// Colour of the composited image at a point (eyedropper).
    public func sampleColor(x: Int, y: Int, activeLayerOnly: Bool = false) -> RGBA {
        if activeLayerOnly { return activeLayer.bitmap[x, y] }
        guard bounds.contains(x: x, y: y) else { return .clear }
        var out = Bitmap(width: width, height: height)
        composite(into: &out, rect: IntRect(x: x, y: y, width: 1, height: 1))
        return out[x, y]
    }
}

/// Linear undo history of document snapshots.
public final class History {
    public struct Entry {
        public let name: String
        public let document: Document
    }

    public private(set) var entries: [Entry]
    public private(set) var index: Int
    public var limit: Int
    /// Older states are dropped once the pixel data held by the history exceeds this many bytes.
    public var byteLimit: Int = max(1 << 30, Int(min(UInt64(Int.max), ProcessInfo.processInfo.physicalMemory / 4)))

    /// Bytes of pixel data held by all states together; states share whatever did not change between them.
    public var storedBytes: Int {
        var seen = Set<UnsafeRawPointer>()
        var total = 0
        func count(_ bytes: [UInt8]) {
            bytes.withUnsafeBufferPointer { p in
                if let base = p.baseAddress, seen.insert(UnsafeRawPointer(base)).inserted { total += p.count }
            }
        }
        for entry in entries {
            for layer in entry.document.layers {
                count(layer.stored.bitmap.data)
                if let m = layer.mask { count(m.data) }
                if let s = layer.smart { count(s.source.data) }
                if let o = layer.offCanvas { count(o.bitmap.data) }
            }
            if let sel = entry.document.selection { count(sel.data) }
        }
        return total
    }

    public init(initial: Document, name: String = "New", limit: Int = 50) {
        entries = [Entry(name: name, document: initial)]
        index = 0
        self.limit = max(2, limit)
    }

    public var canUndo: Bool { index > 0 }
    public var canRedo: Bool { index < entries.count - 1 }
    public var current: Document { entries[index].document }
    public var undoName: String? { canUndo ? entries[index].name : nil }
    public var redoName: String? { canRedo ? entries[index + 1].name : nil }

    public func push(name: String, document: Document) {
        if index < entries.count - 1 { entries.removeSubrange((index + 1)...) }
        entries.append(Entry(name: name, document: document))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        while entries.count > 2 && storedBytes > byteLimit { entries.removeFirst() }
        index = entries.count - 1
    }

    public func undo() -> Document? {
        guard canUndo else { return nil }
        index -= 1
        return entries[index].document
    }

    public func redo() -> Document? {
        guard canRedo else { return nil }
        index += 1
        return entries[index].document
    }

    public func jump(to newIndex: Int) -> Document? {
        guard entries.indices.contains(newIndex) else { return nil }
        index = newIndex
        return entries[index].document
    }
}
