import Foundation

// Colour conversions used by the colour picker.
extension RGBA {
    /// Hue, saturation and brightness, each 0...1. Greys report hue 0.
    public var hsb: (h: Double, s: Double, b: Double) {
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
        let hi = max(rf, gf, bf), lo = min(rf, gf, bf)
        let delta = hi - lo
        var h = 0.0
        if delta > 0 {
            if hi == rf {
                h = ((gf - bf) / delta).truncatingRemainder(dividingBy: 6)
            } else if hi == gf {
                h = (bf - rf) / delta + 2
            } else {
                h = (rf - gf) / delta + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, hi > 0 ? delta / hi : 0, hi)
    }

    /// An opaque colour from hue, saturation and brightness (each 0...1; hue wraps).
    public init(hue: Double, saturation: Double, brightness: Double) {
        let s = min(1, max(0, saturation)), v = min(1, max(0, brightness))
        var h = hue.truncatingRemainder(dividingBy: 1)
        if h < 0 { h += 1 }
        let sector = h * 6
        let i = Int(sector) % 6
        let f = sector - Double(Int(sector))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let rgb: (Double, Double, Double)
        switch i {
        case 0: rgb = (v, t, p)
        case 1: rgb = (q, v, p)
        case 2: rgb = (p, v, t)
        case 3: rgb = (p, q, v)
        case 4: rgb = (t, p, v)
        default: rgb = (v, p, q)
        }
        func byte(_ x: Double) -> UInt8 { UInt8(min(255, max(0, (x * 255).rounded()))) }
        self.init(r: byte(rgb.0), g: byte(rgb.1), b: byte(rgb.2))
    }

    /// Six upper-case hex digits, without the leading "#".
    public var hex: String {
        let digits = Array("0123456789ABCDEF")
        var out = ""
        for v in [r, g, b] {
            out.append(digits[Int(v >> 4)])
            out.append(digits[Int(v & 15)])
        }
        return out
    }

    /// Reads "#RRGGBB", "RRGGBB", "#RGB" or "RGB" (any letter case, surrounding spaces allowed).
    public init?(hex text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var values = [UInt8]()
        for ch in s.unicodeScalars {
            switch ch.value {
            case 48...57: values.append(UInt8(ch.value - 48))
            case 65...70: values.append(UInt8(ch.value - 55))
            case 97...102: values.append(UInt8(ch.value - 87))
            default: return nil
            }
        }
        if values.count == 3 {
            self.init(r: values[0] * 17, g: values[1] * 17, b: values[2] * 17)
        } else if values.count == 6 {
            self.init(r: values[0] * 16 + values[1], g: values[2] * 16 + values[3], b: values[4] * 16 + values[5])
        } else {
            return nil
        }
    }
}

extension Document {
    /// The topmost visible layer that has something at (x, y): what a click with the move tool picks.
    /// Text responds anywhere inside its box, since thin letters are hard to hit; everything else
    /// needs a pixel that is not transparent.
    public func layerIndex(atX x: Int, y: Int, alphaThreshold: Int = 8) -> Int? {
        guard bounds.contains(x: x, y: y) else { return nil }
        let spot = IntRect(x: x, y: y, width: 1, height: 1)
        func alpha(_ layer: Layer) -> Int {
            guard let box = layer.pixelBounds, box.contains(x: x, y: y) else { return 0 }
            return Int(layer.croppedPixels(to: spot)[0, 0].a)
        }
        for index in layers.indices.reversed() {
            let layer = layers[index]
            guard !layer.isGroup, !layer.isAdjustment, layer.opacity > 0, isEffectivelyVisible(index) else { continue }
            if let mask = layer.activeMask, Int(mask[x, y]) <= alphaThreshold { continue }
            if layer.clipped, let base = clipBase(of: index), alpha(layers[base]) <= alphaThreshold { continue }
            if layer.text != nil, let box = layer.pixelBounds, box.insetBy(-3).contains(x: x, y: y) { return index }
            if alpha(layer) > alphaThreshold { return index }
        }
        return nil
    }

    /// Merges every visible layer into one, leaving hidden layers as they are.
    /// Returns false when fewer than two layers are visible.
    @discardableResult
    public mutating func mergeVisible() -> Bool {
        let visible = layers.indices.filter { !layers[$0].isGroup && isEffectivelyVisible($0) }
        guard visible.count >= 2, let lowest = visible.first else { return false }
        let flat = flattenedBitmap()
        let removed = Set(visible)
        var kept = [Layer]()
        var position = 0
        for i in layers.indices where !removed.contains(i) {
            if i < lowest { position += 1 }
            kept.append(layers[i])
        }
        // Groups left with no members go too.
        var changed = true
        while changed {
            changed = false
            for i in kept.indices.reversed() where kept[i].isGroup {
                let id = kept[i].id
                if !kept.contains(where: { $0.parentID == id }) {
                    kept.remove(at: i)
                    if i < position { position -= 1 }
                    changed = true
                }
            }
        }
        // The merged layer is top-level, so it must not land inside a remaining group's run of members.
        func insideGroup(_ p: Int) -> Bool {
            p > 0 && p < kept.count && kept[p - 1].parentID != nil
        }
        while insideGroup(position) { position -= 1 }
        var merged = Layer(name: "Merged", bitmap: flat)
        merged.id = newID()
        kept.insert(merged, at: position)
        layers = kept
        activeIndex = position
        fixStructure()
        return true
    }
}

extension Mask {
    /// Coverage taken from an image's transparency: opaque pixels are fully selected.
    public init(alphaOf bitmap: Bitmap) {
        self.init(width: bitmap.width, height: bitmap.height)
        let count = width * height
        bitmap.data.withUnsafeBufferPointer { src in
            for i in 0..<count { data[i] = src[i * 4 + 3] }
        }
    }
}
