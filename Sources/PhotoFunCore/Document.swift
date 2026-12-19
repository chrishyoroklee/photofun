import Foundation

public enum BlendMode: String, CaseIterable, Codable {
    case normal, multiply, screen, overlay, darken, lighten
    case colorDodge, colorBurn, hardLight, softLight, difference, exclusion, add

    public var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .multiply: return "Multiply"
        case .screen: return "Screen"
        case .overlay: return "Overlay"
        case .darken: return "Darken"
        case .lighten: return "Lighten"
        case .colorDodge: return "Color Dodge"
        case .colorBurn: return "Color Burn"
        case .hardLight: return "Hard Light"
        case .softLight: return "Soft Light"
        case .difference: return "Difference"
        case .exclusion: return "Exclusion"
        case .add: return "Linear Dodge (Add)"
        }
    }

    /// Separable blend function on normalised channel values (backdrop, source).
    @inline(__always)
    func apply(_ b: Float, _ s: Float) -> Float {
        switch self {
        case .normal: return s
        case .multiply: return b * s
        case .screen: return b + s - b * s
        case .overlay: return b <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)
        case .darken: return min(b, s)
        case .lighten: return max(b, s)
        case .colorDodge: return b <= 0 ? 0 : (s >= 1 ? 1 : min(1, b / (1 - s)))
        case .colorBurn: return b >= 1 ? 1 : (s <= 0 ? 0 : 1 - min(1, (1 - b) / s))
        case .hardLight: return s <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)
        case .softLight:
            if s <= 0.5 { return b - (1 - 2 * s) * b * (1 - b) }
            let d: Float = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : b.squareRoot()
            return b + (2 * s - 1) * (d - b)
        case .difference: return abs(b - s)
        case .exclusion: return b + s - 2 * b * s
        case .add: return min(1, b + s)
        }
    }
}

public struct Layer: Equatable {
    public var name: String
    public var bitmap: Bitmap
    public var opacity: Double = 1
    public var blendMode: BlendMode = .normal
    public var visible: Bool = true
    public var locked: Bool = false

    public init(name: String, bitmap: Bitmap) {
        self.name = name
        self.bitmap = bitmap
    }
}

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
    var layerCounter: Int = 1

    public init(width: Int, height: Int, background: RGBA? = .white) {
        self.width = max(1, width)
        self.height = max(1, height)
        let w = max(1, width), h = max(1, height)
        let bitmap = background.map { Bitmap(width: w, height: h, fill: $0) } ?? Bitmap(width: w, height: h)
        self.layers = [Layer(name: background == nil ? "Layer 1" : "Background", bitmap: bitmap)]
        self.activeIndex = 0
    }

    /// Single-layer document from an image.
    public init(bitmap: Bitmap, layerName: String = "Background") {
        self.width = max(1, bitmap.width)
        self.height = max(1, bitmap.height)
        self.layers = [Layer(name: layerName, bitmap: bitmap.width > 0 && bitmap.height > 0 ? bitmap : Bitmap(width: 1, height: 1))]
        self.activeIndex = 0
    }

    init(width: Int, height: Int, layers: [Layer], activeIndex: Int) {
        self.width = width; self.height = height
        self.layers = layers
        self.activeIndex = min(max(0, activeIndex), layers.count - 1)
        self.layerCounter = layers.count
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
        for layer in layers where layer.visible && layer.opacity > 0 {
            Document.blend(layer.bitmap, onto: &out, rect: r, opacity: layer.opacity, mode: layer.blendMode)
        }
    }

    public func flattenedBitmap() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        composite(into: &out)
        return out
    }

    static func blend(_ src: Bitmap, onto dst: inout Bitmap, rect r: IntRect, opacity: Double, mode: BlendMode) {
        let w = dst.width
        let op = Int((clamp01(opacity) * 255).rounded())
        if op == 0 { return }
        dst.data.withUnsafeMutableBufferPointer { d in
            let base = d.baseAddress!
            src.data.withUnsafeBufferPointer { s in
                for y in r.y..<r.maxY {
                    var i = (y * w + r.x) * 4
                    for _ in 0..<r.width {
                        defer { i += 4 }
                        var sa = Int(s[i + 3])
                        if sa == 0 { continue }
                        if op != 255 { sa = (sa * op + 127) / 255 }
                        let da = Int(d[i + 3])
                        if mode == .normal || da == 0 {
                            blendNormal(base + i, Int(s[i]), Int(s[i + 1]), Int(s[i + 2]), sa)
                            continue
                        }
                        let fa = Float(sa) / 255, ba = Float(da) / 255
                        let outA = fa + ba * (1 - fa)
                        let wSrc = (1 - ba) * fa, wBoth = ba * fa, wDst = (1 - fa) * ba
                        for c in 0..<3 {
                            let cs = Float(s[i + c]) / 255, cb = Float(d[i + c]) / 255
                            let v = (wSrc * cs + wBoth * mode.apply(cb, cs) + wDst * cb) / outA
                            d[i + c] = clampByte(v * 255)
                        }
                        d[i + 3] = clampByte(outA * 255)
                    }
                }
            }
        }
    }

    // MARK: Layer management

    private mutating func nextLayerName() -> String {
        layerCounter += 1
        return "Layer \(layerCounter)"
    }

    /// Adds an empty layer above the active one and makes it active.
    @discardableResult
    public mutating func addLayer(name: String? = nil, bitmap: Bitmap? = nil) -> Int {
        let bmp = bitmap ?? Bitmap(width: width, height: height)
        precondition(bmp.width == width && bmp.height == height, "layer size mismatch")
        let index = min(layers.count, activeIndex + 1)
        layers.insert(Layer(name: name ?? nextLayerName(), bitmap: bmp), at: index)
        activeIndex = index
        return index
    }

    /// Removes a layer. The last remaining layer cannot be removed.
    @discardableResult
    public mutating func deleteLayer(at index: Int) -> Bool {
        guard layers.count > 1, layers.indices.contains(index) else { return false }
        layers.remove(at: index)
        if activeIndex > index || activeIndex >= layers.count { activeIndex = max(0, activeIndex - 1) }
        return true
    }

    @discardableResult
    public mutating func duplicateLayer(at index: Int) -> Int? {
        guard layers.indices.contains(index) else { return nil }
        var copy = layers[index]
        copy.name += " copy"
        layers.insert(copy, at: index + 1)
        activeIndex = index + 1
        return index + 1
    }

    @discardableResult
    public mutating func moveLayer(from: Int, to: Int) -> Bool {
        guard layers.indices.contains(from), layers.indices.contains(to), from != to else { return false }
        let layer = layers.remove(at: from)
        layers.insert(layer, at: to)
        activeIndex = to
        return true
    }

    /// Merges the layer at `index` into the one below it.
    @discardableResult
    public mutating func mergeDown(at index: Int) -> Bool {
        guard index > 0, layers.indices.contains(index) else { return false }
        let upper = layers[index]
        var lower = layers[index - 1]
        // Bake the lower layer's opacity so the merged result looks the same at 100%.
        var baked = Bitmap(width: width, height: height)
        Document.blend(lower.bitmap, onto: &baked, rect: bounds, opacity: lower.opacity, mode: .normal)
        if upper.visible {
            Document.blend(upper.bitmap, onto: &baked, rect: bounds, opacity: upper.opacity, mode: upper.blendMode)
        }
        lower.bitmap = baked
        lower.opacity = 1
        layers[index - 1] = lower
        layers.remove(at: index)
        activeIndex = index - 1
        return true
    }

    public mutating func flatten() {
        let flat = flattenedBitmap()
        layers = [Layer(name: "Background", bitmap: flat)]
        activeIndex = 0
    }

    /// Composites all visible layers into a new layer on top ("stamp visible").
    public mutating func mergeVisibleToNewLayer() {
        let flat = flattenedBitmap()
        activeIndex = layers.count - 1
        addLayer(name: "Merged", bitmap: flat)
    }

    // MARK: Whole-canvas geometry

    private mutating func mapLayers(newWidth: Int, newHeight: Int, _ f: (Bitmap) -> Bitmap) {
        for i in layers.indices { layers[i].bitmap = f(layers[i].bitmap) }
        width = newWidth; height = newHeight
        selection = nil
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

    /// Changes the canvas without resampling ("Canvas Size").
    public mutating func resizeCanvas(width nw: Int, height nh: Int, anchor: CanvasAnchor = .center) {
        let nw = max(1, nw), nh = max(1, nh)
        let (fx, fy) = anchor.fractions
        let ox = Int((Double(nw - width) * fx).rounded()), oy = Int((Double(nh - height) * fy).rounded())
        let rect = IntRect(x: -ox, y: -oy, width: nw, height: nh)
        mapLayers(newWidth: nw, newHeight: nh) { $0.cropped(to: rect) }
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
        var out = RGBA.clear
        withUnsafeMutablePointer(to: &out) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: 4) { px in
                for layer in layers where layer.visible && layer.opacity > 0 {
                    let c = layer.bitmap[x, y]
                    let sa = Int((Double(c.a) * clamp01(layer.opacity)).rounded())
                    if sa == 0 { continue }
                    if layer.blendMode == .normal || px[3] == 0 {
                        blendNormal(px, Int(c.r), Int(c.g), Int(c.b), sa)
                    } else {
                        let fa = Float(sa) / 255, ba = Float(px[3]) / 255
                        let outA = fa + ba * (1 - fa)
                        let src = [Float(c.r) / 255, Float(c.g) / 255, Float(c.b) / 255]
                        for k in 0..<3 {
                            let cb = Float(px[k]) / 255
                            let v = ((1 - ba) * fa * src[k] + ba * fa * layer.blendMode.apply(cb, src[k]) + (1 - fa) * ba * cb) / outA
                            px[k] = clampByte(v * 255)
                        }
                        px[3] = clampByte(outA * 255)
                    }
                }
            }
        }
        return out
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
