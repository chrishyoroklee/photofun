import Foundation

/// 8-bit RGBA colour with straight (non-premultiplied) alpha.
public struct RGBA: Equatable, Codable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public var a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
    public static let black = RGBA(r: 0, g: 0, b: 0)
    public static let white = RGBA(r: 255, g: 255, b: 255)
}

/// Blends a straight-alpha source colour over a straight-alpha destination pixel.
@inline(__always)
func blendNormal(_ dst: UnsafeMutablePointer<UInt8>, _ sr: Int, _ sg: Int, _ sb: Int, _ sa: Int) {
    if sa <= 0 { return }
    let da = Int(dst[3])
    if sa >= 255 || da == 0 {
        dst[0] = UInt8(truncatingIfNeeded: sr); dst[1] = UInt8(truncatingIfNeeded: sg)
        dst[2] = UInt8(truncatingIfNeeded: sb); dst[3] = UInt8(truncatingIfNeeded: min(255, sa))
        return
    }
    let sw = sa * 255
    let dw = da * (255 - sa)
    let total = sw + dw
    let half = total / 2
    dst[0] = UInt8(truncatingIfNeeded: (sr * sw + Int(dst[0]) * dw + half) / total)
    dst[1] = UInt8(truncatingIfNeeded: (sg * sw + Int(dst[1]) * dw + half) / total)
    dst[2] = UInt8(truncatingIfNeeded: (sb * sw + Int(dst[2]) * dw + half) / total)
    dst[3] = UInt8(truncatingIfNeeded: (total + 127) / 255)
}

/// A raster image: RGBA, 8 bits per channel, straight alpha, row-major, top-left origin.
/// Value type — copies are cheap until mutated, which is what makes snapshot-based undo affordable.
public struct Bitmap: Equatable {
    public private(set) var width: Int
    public private(set) var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.data = [UInt8](repeating: 0, count: self.width * self.height * 4)
    }

    public init(width: Int, height: Int, fill: RGBA) {
        self.init(width: width, height: height)
        if fill.a != 0 { self.fill(fill) }
    }

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height * 4, "Bitmap data size mismatch")
        self.width = width; self.height = height; self.data = data
    }

    public var bounds: IntRect { IntRect(x: 0, y: 0, width: width, height: height) }

    private static let blankLock = NSLock()
    private static var blankCache: Bitmap?

    /// A fully transparent bitmap that shares its storage with other blanks of the same size
    /// (for layers that have no pixels of their own, such as groups and adjustment layers).
    public static func blank(width: Int, height: Int) -> Bitmap {
        blankLock.lock()
        defer { blankLock.unlock() }
        if let cached = blankCache, cached.width == width, cached.height == height { return cached }
        let fresh = Bitmap(width: width, height: height)
        blankCache = fresh
        return fresh
    }

    public subscript(x: Int, y: Int) -> RGBA {
        get {
            guard x >= 0, y >= 0, x < width, y < height else { return .clear }
            let i = (y * width + x) * 4
            return RGBA(r: data[i], g: data[i + 1], b: data[i + 2], a: data[i + 3])
        }
        set {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            let i = (y * width + x) * 4
            data[i] = newValue.r; data[i + 1] = newValue.g; data[i + 2] = newValue.b; data[i + 3] = newValue.a
        }
    }

    // MARK: Filling and clearing

    /// Replaces every pixel with `color`.
    public mutating func fill(_ color: RGBA) {
        let n = width * height
        data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n {
                p[i * 4] = color.r; p[i * 4 + 1] = color.g; p[i * 4 + 2] = color.b; p[i * 4 + 3] = color.a
            }
        }
    }

    /// Paints `color` over the bitmap with per-pixel coverage from `mask` (nil = everywhere).
    public mutating func fill(_ color: RGBA, mask: Mask?, opacity: Double = 1) {
        let w = width, h = height
        let op = Int((clamp01(opacity) * Double(color.a)).rounded())
        if op <= 0 { return }
        if let m = mask { precondition(m.width == w && m.height == h, "mask size mismatch") }
        let region = mask == nil ? bounds : (mask!.bounds() ?? .zero)
        if region.isEmpty { return }
        let r = Int(color.r), g = Int(color.g), b = Int(color.b)
        data.withUnsafeMutableBufferPointer { p in
            let base = p.baseAddress!
            for y in region.y..<region.maxY {
                for x in region.x..<region.maxX {
                    let i = y * w + x
                    let cov = mask == nil ? 255 : Int(mask!.data[i])
                    if cov == 0 { continue }
                    blendNormal(base + i * 4, r, g, b, (op * cov + 127) / 255)
                }
            }
        }
        _ = h
    }

    /// Erases pixels (reduces alpha) by the mask coverage; nil clears everything.
    public mutating func clear(mask: Mask?) {
        guard let m = mask else {
            data = [UInt8](repeating: 0, count: data.count)
            return
        }
        precondition(m.width == width && m.height == height, "mask size mismatch")
        let n = width * height
        data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n {
                let cov = Int(m.data[i])
                if cov == 0 { continue }
                let a = Int(p[i * 4 + 3]) * (255 - cov)
                p[i * 4 + 3] = UInt8((a + 127) / 255)
                if p[i * 4 + 3] == 0 { p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0 }
            }
        }
    }

    /// Copy of this bitmap keeping only what the mask covers (alpha multiplied by coverage).
    public func masked(by m: Mask) -> Bitmap {
        precondition(m.width == width && m.height == height, "mask size mismatch")
        var out = self
        let n = width * height
        out.data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n {
                let cov = Int(m.data[i])
                if cov == 255 { continue }
                let a = (Int(p[i * 4 + 3]) * cov + 127) / 255
                p[i * 4 + 3] = UInt8(a)
                if a == 0 { p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0 }
            }
        }
        return out
    }

    /// Per-pixel mix: where the mask is 0 keep `original`, where 255 take `result`.
    public static func mix(original: Bitmap, result: Bitmap, mask: Mask?) -> Bitmap {
        guard let m = mask else { return result }
        precondition(original.width == result.width && original.height == result.height)
        precondition(m.width == original.width && m.height == original.height)
        var out = original
        let n = original.width * original.height
        out.data.withUnsafeMutableBufferPointer { p in
            result.data.withUnsafeBufferPointer { q in
                for i in 0..<n {
                    let cov = Int(m.data[i])
                    if cov == 0 { continue }
                    let o = i * 4
                    if cov == 255 {
                        p[o] = q[o]; p[o + 1] = q[o + 1]; p[o + 2] = q[o + 2]; p[o + 3] = q[o + 3]
                        continue
                    }
                    // Interpolate in premultiplied space so transparent pixels don't bleed colour.
                    let a0 = Int(p[o + 3]), a1 = Int(q[o + 3])
                    let w0 = a0 * (255 - cov), w1 = a1 * cov
                    let total = w0 + w1
                    if total == 0 { p[o] = 0; p[o + 1] = 0; p[o + 2] = 0; p[o + 3] = 0; continue }
                    for c in 0..<3 {
                        p[o + c] = UInt8((Int(p[o + c]) * w0 + Int(q[o + c]) * w1 + total / 2) / total)
                    }
                    p[o + 3] = UInt8((total + 127) / 255)
                }
            }
        }
        return out
    }

    // MARK: Copying regions

    /// Returns the given rect as a new bitmap; areas outside this bitmap are transparent.
    public func cropped(to rect: IntRect) -> Bitmap {
        var out = Bitmap(width: rect.width, height: rect.height)
        let src = rect.intersection(bounds)
        if src.isEmpty { return out }
        let w = width, ow = out.width
        out.data.withUnsafeMutableBufferPointer { o in
            data.withUnsafeBufferPointer { s in
                for y in src.y..<src.maxY {
                    let si = (y * w + src.x) * 4
                    let di = ((y - rect.y) * ow + (src.x - rect.x)) * 4
                    for k in 0..<(src.width * 4) { o[di + k] = s[si + k] }
                }
            }
        }
        return out
    }

    /// Draws `src` over this bitmap (normal blending) with its top-left corner at (x, y).
    public mutating func draw(_ src: Bitmap, atX ox: Int, y oy: Int, opacity: Double = 1) {
        let target = IntRect(x: ox, y: oy, width: src.width, height: src.height).intersection(bounds)
        if target.isEmpty { return }
        let op = Int((clamp01(opacity) * 255).rounded())
        if op == 0 { return }
        let w = width, sw = src.width
        data.withUnsafeMutableBufferPointer { d in
            let base = d.baseAddress!
            src.data.withUnsafeBufferPointer { s in
                for y in target.y..<target.maxY {
                    for x in target.x..<target.maxX {
                        let si = ((y - oy) * sw + (x - ox)) * 4
                        let sa = Int(s[si + 3])
                        if sa == 0 { continue }
                        blendNormal(base + (y * w + x) * 4, Int(s[si]), Int(s[si + 1]), Int(s[si + 2]),
                                    op == 255 ? sa : (sa * op + 127) / 255)
                    }
                }
            }
        }
    }

    /// Same-size copy shifted by (dx, dy); pixels moved off the edge are dropped.
    public func translated(dx: Int, dy: Int) -> Bitmap {
        if dx == 0 && dy == 0 { return self }
        return cropped(to: IntRect(x: -dx, y: -dy, width: width, height: height))
    }

    /// Bounding box of all non-transparent pixels, or nil if fully transparent.
    public func contentBounds() -> IntRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        let w = width, h = height
        data.withUnsafeBufferPointer { p in
            for y in 0..<h {
                for x in 0..<w where p[(y * w + x) * 4 + 3] != 0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        if maxX < 0 { return nil }
        return IntRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    // MARK: Premultiplied float conversion (used by resampling and blurs)

    func premultipliedFloats() -> [Float] {
        var out = [Float](repeating: 0, count: data.count)
        let n = width * height
        data.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { op in
                let o = SharedBuffer(base: op.baseAddress!)
                parallelRanges(n, workPerItem: 4) { range in
                    for i in range {
                        let a = Float(p[i * 4 + 3]) / 255
                        o[i * 4] = Float(p[i * 4]) * a
                        o[i * 4 + 1] = Float(p[i * 4 + 1]) * a
                        o[i * 4 + 2] = Float(p[i * 4 + 2]) * a
                        o[i * 4 + 3] = Float(p[i * 4 + 3])
                    }
                }
            }
        }
        return out
    }

    init(premultiplied f: [Float], width: Int, height: Int) {
        self.init(width: width, height: height)
        let n = width * height
        data.withUnsafeMutableBufferPointer { pp in
            f.withUnsafeBufferPointer { s in
                let p = SharedBuffer(base: pp.baseAddress!)
                parallelRanges(n, workPerItem: 4) { range in
                    for i in range {
                        let a = s[i * 4 + 3]
                        if a < 0.5 { continue }
                        let inv = 255 / a
                        p[i * 4] = clampByte(s[i * 4] * inv)
                        p[i * 4 + 1] = clampByte(s[i * 4 + 1] * inv)
                        p[i * 4 + 2] = clampByte(s[i * 4 + 2] * inv)
                        p[i * 4 + 3] = clampByte(a)
                    }
                }
            }
        }
    }

    // MARK: Geometric transforms

    public func flippedHorizontally() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        let w = width, h = height
        out.data.withUnsafeMutableBufferPointer { o in
            data.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    for x in 0..<w {
                        let si = (y * w + x) * 4, di = (y * w + (w - 1 - x)) * 4
                        o[di] = s[si]; o[di + 1] = s[si + 1]; o[di + 2] = s[si + 2]; o[di + 3] = s[si + 3]
                    }
                }
            }
        }
        return out
    }

    public func flippedVertically() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        let rowBytes = width * 4, h = height
        out.data.withUnsafeMutableBufferPointer { o in
            data.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    let si = y * rowBytes, di = (h - 1 - y) * rowBytes
                    for k in 0..<rowBytes { o[di + k] = s[si + k] }
                }
            }
        }
        return out
    }

    /// Rotates by a multiple of 90° clockwise (1 = 90° CW, 2 = 180°, 3 = 90° CCW).
    public func rotated(quarterTurns: Int) -> Bitmap {
        let q = ((quarterTurns % 4) + 4) % 4
        if q == 0 { return self }
        let w = width, h = height
        let ow = q == 2 ? w : h, oh = q == 2 ? h : w
        var out = Bitmap(width: ow, height: oh)
        out.data.withUnsafeMutableBufferPointer { o in
            data.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    for x in 0..<w {
                        let dx: Int, dy: Int
                        switch q {
                        case 1: dx = h - 1 - y; dy = x
                        case 2: dx = w - 1 - x; dy = h - 1 - y
                        default: dx = y; dy = w - 1 - x
                        }
                        let si = (y * w + x) * 4, di = (dy * ow + dx) * 4
                        o[di] = s[si]; o[di + 1] = s[si + 1]; o[di + 2] = s[si + 2]; o[di + 3] = s[si + 3]
                    }
                }
            }
        }
        return out
    }

    /// High-quality resample to a new size (tent filter, widened when downscaling).
    public func resized(toWidth nw: Int, height nh: Int) -> Bitmap {
        let nw = max(1, nw), nh = max(1, nh)
        if nw == width && nh == height { return self }
        if width == 0 || height == 0 { return Bitmap(width: nw, height: nh) }
        let src = premultipliedFloats()
        let horizontal = Bitmap.resampleAxis(src, srcCount: width, dstCount: nw, lines: height, horizontal: true)
        let both = Bitmap.resampleAxis(horizontal, srcCount: height, dstCount: nh, lines: nw, horizontal: false)
        return Bitmap(premultiplied: both, width: nw, height: nh)
    }

    private static func resampleAxis(_ src: [Float], srcCount: Int, dstCount: Int, lines: Int, horizontal: Bool) -> [Float] {
        if srcCount == dstCount { return src }
        let scale = Double(srcCount) / Double(dstCount)
        let support = max(1.0, scale)
        // Precompute contributing source indices and weights for each destination index.
        var starts = [Int](repeating: 0, count: dstCount)
        var weights = [[Float]](repeating: [], count: dstCount)
        for i in 0..<dstCount {
            let center = (Double(i) + 0.5) * scale
            let lo = max(0, Int(floor(center - support)))
            let hi = min(srcCount - 1, Int(ceil(center + support)))
            var ws = [Float]()
            var sum: Float = 0
            if hi >= lo {
                for j in lo...hi {
                    let d = abs(Double(j) + 0.5 - center) / support
                    let wgt = Float(max(0, 1 - d))
                    ws.append(wgt); sum += wgt
                }
            }
            if sum <= 0 {
                let nearest = min(srcCount - 1, max(0, Int(center)))
                starts[i] = nearest; weights[i] = [1]
            } else {
                starts[i] = lo; weights[i] = ws.map { $0 / sum }
            }
        }
        var out = [Float](repeating: 0, count: dstCount * lines * 4)
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for line in 0..<lines {
                    for i in 0..<dstCount {
                        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                        let ws = weights[i]
                        let start = starts[i]
                        for k in 0..<ws.count {
                            let j = start + k
                            let si = horizontal ? (line * srcCount + j) * 4 : (j * lines + line) * 4
                            let wgt = ws[k]
                            r += s[si] * wgt; g += s[si + 1] * wgt; b += s[si + 2] * wgt; a += s[si + 3] * wgt
                        }
                        let di = horizontal ? (line * dstCount + i) * 4 : (i * lines + line) * 4
                        o[di] = r; o[di + 1] = g; o[di + 2] = b; o[di + 3] = a
                    }
                }
            }
        }
        return out
    }

    /// Scales and rotates the content about a pivot, keeping the canvas size (bilinear sampling).
    public func transformed(scaleX: Double, scaleY: Double, degrees: Double, pivotX: Double, pivotY: Double,
                            offsetX: Double = 0, offsetY: Double = 0) -> Bitmap {
        let w = width, h = height
        guard w > 0, h > 0, abs(scaleX) > 1e-6, abs(scaleY) > 1e-6 else { return Bitmap(width: w, height: h) }
        let src = premultipliedFloats()
        var out = [Float](repeating: 0, count: src.count)
        let rad = degrees * Double.pi / 180
        let cosA = cos(rad), sinA = sin(rad)
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        // Inverse map: destination pixel centre -> source position.
                        let dx = Double(x) + 0.5 - pivotX - offsetX
                        let dy = Double(y) + 0.5 - pivotY - offsetY
                        let rx = (dx * cosA + dy * sinA) / scaleX
                        let ry = (-dx * sinA + dy * cosA) / scaleY
                        let sx = rx + pivotX - 0.5, sy = ry + pivotY - 0.5
                        if sx <= -1 || sy <= -1 || sx >= Double(w) || sy >= Double(h) { continue }
                        let x0 = Int(floor(sx)), y0 = Int(floor(sy))
                        let fx = Float(sx - Double(x0)), fy = Float(sy - Double(y0))
                        let di = (y * w + x) * 4
                        for (px, py, wgt) in [(x0, y0, (1 - fx) * (1 - fy)), (x0 + 1, y0, fx * (1 - fy)),
                                              (x0, y0 + 1, (1 - fx) * fy), (x0 + 1, y0 + 1, fx * fy)] {
                            if px < 0 || py < 0 || px >= w || py >= h || wgt == 0 { continue }
                            let si = (py * w + px) * 4
                            o[di] += s[si] * wgt; o[di + 1] += s[si + 1] * wgt
                            o[di + 2] += s[si + 2] * wgt; o[di + 3] += s[si + 3] * wgt
                        }
                    }
                }
            }
        }
        return Bitmap(premultiplied: out, width: w, height: h)
    }
}
