import Foundation

extension Document {
    /// Draws a layer that has effects: shadow and stroke underneath, then the (optionally recoloured) pixels.
    static func renderStyled(_ layer: Layer, onto out: inout Bitmap, rect r: IntRect) {
        let w = layer.canvasWidth
        let mask = layer.activeMask
        // The pixels may be stored cropped to their content.
        let pixels = layer.stored
        let fx = pixels.frame?.x ?? 0, fy = pixels.frame?.y ?? 0
        let fw = pixels.bitmap.width, fh = pixels.bitmap.height

        /// Layer coverage (alpha × mask, 0...255) at a canvas position; zero outside the stored pixels.
        @inline(__always) func coverage(_ x: Int, _ y: Int) -> Int {
            let lx = x - fx, ly = y - fy
            if lx < 0 || ly < 0 || lx >= fw || ly >= fh { return 0 }
            let a = Int(pixels.bitmap.data[(ly * fw + lx) * 4 + 3])
            guard let m = mask else { return a }
            return (a * Int(m.data[y * w + x]) + 127) / 255
        }

        if let shadow = layer.style.dropShadow, shadow.opacity > 0 {
            let pad = Int((shadow.blur * 3).rounded(.up)) + 1
            let area = r.insetBy(-pad)
            let (dx, dy) = shadow.offset
            var plane = [Float](repeating: 0, count: area.width * area.height)
            for y in 0..<area.height {
                for x in 0..<area.width {
                    plane[y * area.width + x] = Float(coverage(area.x + x - dx, area.y + y - dy))
                }
            }
            if shadow.blur > 0 {
                gaussianBlur(&plane, width: area.width, height: area.height, channels: 1, sigma: shadow.blur)
            }
            var effect = Bitmap(width: r.width, height: r.height)
            let strength = Float(clamp01(shadow.opacity)) * Float(shadow.color.a) / 255
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let a = plane[(y + pad) * area.width + x + pad] * strength
                    if a < 0.5 { continue }
                    effect[x, y] = RGBA(r: shadow.color.r, g: shadow.color.g, b: shadow.color.b, a: clampByte(a))
                }
            }
            blend(effect, origin: (r.x, r.y), onto: &out, rect: r, opacity: layer.opacity, mode: .normal)
        }

        if let stroke = layer.style.stroke, stroke.size > 0, stroke.opacity > 0 {
            let pad = Int(stroke.size.rounded(.up)) + 2
            let area = r.insetBy(-pad)
            var inside = [Bool](repeating: false, count: area.width * area.height)
            for y in 0..<area.height {
                for x in 0..<area.width {
                    inside[y * area.width + x] = coverage(area.x + x, area.y + y) >= 128
                }
            }
            let distance = distanceTransform(inside, width: area.width, height: area.height)
            var effect = Bitmap(width: r.width, height: r.height)
            let strength = clamp01(stroke.opacity) * Double(stroke.color.a) / 255
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let d = Double(distance[(y + pad) * area.width + x + pad])
                    // `d` is measured between pixel centres, so a pixel's near edge is d - 0.5 from the shape.
                    var c = clamp01(stroke.size + 1 - d)
                    if c <= 0 { continue }
                    // Only outside the shape: fade the stroke out underneath the layer's own pixels.
                    c *= 1 - Double(coverage(r.x + x, r.y + y)) / 255
                    let a = (c * strength * 255).rounded()
                    if a < 1 { continue }
                    effect[x, y] = RGBA(r: stroke.color.r, g: stroke.color.g, b: stroke.color.b, a: UInt8(min(255, a)))
                }
            }
            blend(effect, origin: (r.x, r.y), onto: &out, rect: r, opacity: layer.opacity, mode: .normal)
        }

        if let overlay = layer.style.colorOverlay, overlay.opacity > 0 {
            var content = layer.croppedPixels(to: r)
            let t = Int((clamp01(overlay.opacity) * Double(overlay.color.a)).rounded())
            let target = [Int(overlay.color.r), Int(overlay.color.g), Int(overlay.color.b)]
            let n = r.width * r.height
            content.data.withUnsafeMutableBufferPointer { p in
                for i in 0..<n where p[i * 4 + 3] != 0 {
                    for c in 0..<3 {
                        let from: Int = Int(p[i * 4 + c]) * (255 - t)
                        let to: Int = target[c] * t
                        p[i * 4 + c] = UInt8((from + to + 127) / 255)
                    }
                }
            }
            // The mask is canvas-sized, so apply it to the cropped copy by hand.
            if let m = mask {
                content.data.withUnsafeMutableBufferPointer { p in
                    for y in 0..<r.height {
                        for x in 0..<r.width {
                            let i = (y * r.width + x) * 4 + 3
                            p[i] = UInt8((Int(p[i]) * Int(m.data[(r.y + y) * w + r.x + x]) + 127) / 255)
                        }
                    }
                }
            }
            blend(content, origin: (r.x, r.y), onto: &out, rect: r, opacity: layer.opacity, mode: layer.blendMode)
        } else {
            blendPixels(of: layer, onto: &out, rect: r, opacity: layer.opacity, mode: layer.blendMode, mask: mask)
        }
    }
}

/// Exact Euclidean distance from every cell to the nearest `true` cell (Felzenszwalb & Huttenlocher).
func distanceTransform(_ inside: [Bool], width w: Int, height h: Int) -> [Float] {
    let inf: Float = 1e18
    var grid = inside.map { $0 ? Float(0) : inf }
    if w == 0 || h == 0 { return grid }
    let n = max(w, h)
    var f = [Float](repeating: 0, count: n)
    var d = [Float](repeating: 0, count: n)
    var v = [Int](repeating: 0, count: n)
    var z = [Float](repeating: 0, count: n + 1)

    func pass(_ count: Int) {
        var k = 0
        v[0] = 0
        z[0] = -inf
        z[1] = inf
        for q in 1..<max(1, count) {
            var s: Float = 0
            while true {
                let p = v[k]
                s = ((f[q] + Float(q * q)) - (f[p] + Float(p * p))) / Float(2 * q - 2 * p)
                if s <= z[k] && k > 0 { k -= 1 } else { break }
            }
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = inf
        }
        k = 0
        for q in 0..<count {
            while z[k + 1] < Float(q) { k += 1 }
            let p = v[k]
            d[q] = Float((q - p) * (q - p)) + f[p]
        }
    }

    for x in 0..<w {
        for y in 0..<h { f[y] = grid[y * w + x] }
        pass(h)
        for y in 0..<h { grid[y * w + x] = d[y] }
    }
    for y in 0..<h {
        for x in 0..<w { f[x] = grid[y * w + x] }
        pass(w)
        for x in 0..<w { grid[y * w + x] = d[x] }
    }
    return grid.map { $0 >= inf / 2 ? 1e9 : $0.squareRoot() }
}
