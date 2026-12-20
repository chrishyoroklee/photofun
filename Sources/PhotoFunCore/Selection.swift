import Foundation

extension Bitmap {
    /// Grows a selection from brushed pixels to everything connected to them with similar colours
    /// (the quick-selection brush). `seeds` marks the brushed pixels; `tolerance` is 0...255.
    public func quickSelection(seeds: Mask, tolerance: Int) -> Mask {
        precondition(seeds.width == width && seeds.height == height, "seed mask size mismatch")
        let w = width, h = height
        var out = Mask(width: w, height: h)
        guard w > 0, h > 0, let seedBox = seeds.bounds() else { return out }

        // Colours under the brush, as occupied cells of a coarse 16×16×16 colour cube (plus one
        // cell for transparent pixels), widened by the tolerance.
        let side = 16, cells = side * side * side
        var occupied = [Bool](repeating: false, count: cells + 1)
        @inline(__always) func cell(_ i: Int, _ p: UnsafeBufferPointer<UInt8>) -> Int {
            if p[i + 3] < 16 { return cells }
            return (Int(p[i]) >> 4) * side * side + (Int(p[i + 1]) >> 4) * side + (Int(p[i + 2]) >> 4)
        }
        var queue = [Int32]()
        data.withUnsafeBufferPointer { p in
            for y in seedBox.y..<seedBox.maxY {
                for x in seedBox.x..<seedBox.maxX where seeds.data[y * w + x] >= 128 {
                    occupied[cell((y * w + x) * 4, p)] = true
                    queue.append(Int32(y * w + x))
                }
            }
        }
        if queue.isEmpty { return out }
        let reach = max(0, min(side - 1, Int((Double(tolerance) / 16).rounded())))
        var allowed = occupied
        if reach > 0 {
            for r in 0..<side {
                for g in 0..<side {
                    for b in 0..<side where occupied[r * side * side + g * side + b] {
                        for rr in max(0, r - reach)...min(side - 1, r + reach) {
                            for gg in max(0, g - reach)...min(side - 1, g + reach) {
                                for bb in max(0, b - reach)...min(side - 1, b + reach) {
                                    allowed[rr * side * side + gg * side + bb] = true
                                }
                            }
                        }
                    }
                }
            }
        }

        data.withUnsafeBufferPointer { p in
            out.data.withUnsafeMutableBufferPointer { o in
                for i in queue { o[Int(i)] = 255 }
                var head = 0
                while head < queue.count {
                    let i = Int(queue[head])
                    head += 1
                    let x = i % w, y = i / w
                    @inline(__always) func visit(_ j: Int) {
                        if o[j] == 0 && allowed[cell(j * 4, p)] {
                            o[j] = 255
                            queue.append(Int32(j))
                        }
                    }
                    if x > 0 { visit(i - 1) }
                    if x < w - 1 { visit(i + 1) }
                    if y > 0 { visit(i - w) }
                    if y < h - 1 { visit(i + w) }
                }
            }
        }
        return out
    }
}

/// Settings for Refine Edge.
public struct EdgeRefinement: Equatable {
    /// Rounds off jagged outlines (pixels).
    public var smooth: Double
    /// Softens the edge (pixels).
    public var feather: Double
    /// Moves the edge outwards (positive) or inwards (negative), in pixels.
    public var shift: Int
    /// Width of the band around the edge where the image decides what is in or out, which
    /// picks up fine detail such as hair. Zero leaves the edge as drawn.
    public var edgeRadius: Int

    public init(smooth: Double = 0, feather: Double = 0, shift: Int = 0, edgeRadius: Int = 0) {
        self.smooth = smooth; self.feather = feather; self.shift = shift; self.edgeRadius = edgeRadius
    }
}

extension Mask {
    /// Refines a selection's edge. `image` is what the selection was made on (used by `edgeRadius`).
    public func refined(_ settings: EdgeRefinement, image: Bitmap?) -> Mask {
        var m = self
        let w = width, h = height
        let n = w * h
        if n == 0 { return m }

        if settings.smooth > 0 {
            // Blur, then steepen the edge again: corners round off but the edge stays crisp.
            var plane = m.data.map { Float($0) }
            gaussianBlur(&plane, width: w, height: h, channels: 1, sigma: settings.smooth)
            for i in 0..<n { m.data[i] = clampByte((plane[i] - 127.5) * 4 + 127.5) }
        }
        if settings.shift != 0 { m = m.expanded(by: settings.shift) }

        if settings.edgeRadius > 0, let image = image, image.width == w, image.height == h {
            let radius = settings.edgeRadius
            let sureIn = m.expanded(by: -radius), sureOut = m.expanded(by: radius)
            // Average colour of the certain foreground and background near each pixel.
            var fg = [Float](repeating: 0, count: n * 4), bg = [Float](repeating: 0, count: n * 4)
            for i in 0..<n {
                let r = Float(image.data[i * 4]), g = Float(image.data[i * 4 + 1]), b = Float(image.data[i * 4 + 2])
                if sureIn.data[i] >= 128 {
                    fg[i * 4] = r; fg[i * 4 + 1] = g; fg[i * 4 + 2] = b; fg[i * 4 + 3] = 1
                } else if sureOut.data[i] < 128 {
                    bg[i * 4] = r; bg[i * 4 + 1] = g; bg[i * 4 + 2] = b; bg[i * 4 + 3] = 1
                }
            }
            for _ in 0..<2 {
                boxBlur(&fg, width: w, height: h, channels: 4, radius: radius * 2)
                boxBlur(&bg, width: w, height: h, channels: 4, radius: radius * 2)
            }
            for i in 0..<n {
                if sureIn.data[i] >= 128 { m.data[i] = 255; continue }
                if sureOut.data[i] < 128 { m.data[i] = 0; continue }
                let fw = fg[i * 4 + 3], bw = bg[i * 4 + 3]
                if fw < 1e-4 || bw < 1e-4 { continue }
                var dot: Float = 0, lengthSq: Float = 0
                for c in 0..<3 {
                    let f = fg[i * 4 + c] / fw, b = bg[i * 4 + c] / bw
                    let v = Float(image.data[i * 4 + c])
                    dot += (v - b) * (f - b)
                    lengthSq += (f - b) * (f - b)
                }
                // Foreground and background too alike to tell apart: keep the drawn edge.
                if lengthSq < 100 { continue }
                m.data[i] = clampByte(clamp01(dot / lengthSq) * 255)
            }
        }

        if settings.feather > 0 { m = m.feathered(radius: settings.feather) }
        return m
    }
}
