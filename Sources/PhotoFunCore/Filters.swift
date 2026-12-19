import Foundation

extension Bitmap {
    /// Gaussian blur; `radius` is the standard deviation in pixels.
    public mutating func gaussianBlur(radius: Double) {
        if radius <= 0 || width == 0 || height == 0 { return }
        var f = premultipliedFloats()
        PhotoFunCore.gaussianBlur(&f, width: width, height: height, channels: 4, sigma: radius)
        self = Bitmap(premultiplied: f, width: width, height: height)
    }

    /// Unsharp mask: amount 0...5 (1 = 100%), radius in pixels.
    public mutating func unsharpMask(amount: Double, radius: Double) {
        if amount <= 0 || radius <= 0 { return }
        var blurred = self
        blurred.gaussianBlur(radius: radius)
        let n = width * height
        let amt = Float(amount)
        data.withUnsafeMutableBufferPointer { p in
            blurred.data.withUnsafeBufferPointer { q in
                for i in 0..<n where p[i * 4 + 3] != 0 {
                    for c in 0..<3 {
                        let o = Float(p[i * 4 + c])
                        p[i * 4 + c] = clampByte(o + (o - Float(q[i * 4 + c])) * amt)
                    }
                }
            }
        }
    }

    /// Blur along a direction. `distance` in pixels, `angle` in degrees.
    public mutating func motionBlur(distance: Double, angle: Double) {
        let steps = Int(distance.rounded())
        if steps < 1 || width == 0 || height == 0 { return }
        let w = width, h = height
        let src = premultipliedFloats()
        var out = [Float](repeating: 0, count: src.count)
        let rad = angle * Double.pi / 180
        let dx = cos(rad), dy = -sin(rad)
        let offsets: [(Int, Int)] = (-steps...steps).map { (Int((Double($0) * dx / 2).rounded()), Int((Double($0) * dy / 2).rounded())) }
        let norm = 1 / Float(offsets.count)
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                        for (ox, oy) in offsets {
                            let si = (min(h - 1, max(0, y + oy)) * w + min(w - 1, max(0, x + ox))) * 4
                            r += s[si]; g += s[si + 1]; b += s[si + 2]; a += s[si + 3]
                        }
                        let di = (y * w + x) * 4
                        o[di] = r * norm; o[di + 1] = g * norm; o[di + 2] = b * norm; o[di + 3] = a * norm
                    }
                }
            }
        }
        self = Bitmap(premultiplied: out, width: w, height: h)
    }

    /// Adds random noise. `amount` is 0...100 (percent of full range).
    public mutating func addNoise(amount: Double, monochrome: Bool, seed: UInt64 = 0x9E3779B97F4A7C15) {
        let range = Float(max(0, min(100, amount)) / 100 * 255)
        if range <= 0 { return }
        var state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        @inline(__always) func next() -> Float {
            // xorshift64*, mapped to -1...1
            state ^= state >> 12; state ^= state << 25; state ^= state >> 27
            let v = (state &* 2685821657736338717) >> 40
            return Float(v) / Float(1 << 23) - 1
        }
        let n = width * height
        data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n where p[i * 4 + 3] != 0 {
                if monochrome {
                    let d = next() * range
                    for c in 0..<3 { p[i * 4 + c] = clampByte(Float(p[i * 4 + c]) + d) }
                } else {
                    for c in 0..<3 { p[i * 4 + c] = clampByte(Float(p[i * 4 + c]) + next() * range) }
                }
            }
        }
    }

    /// Mosaic: averages square cells of the given size.
    public mutating func pixelate(cellSize: Int) {
        let cell = max(1, cellSize)
        if cell == 1 { return }
        let w = width, h = height
        var f = premultipliedFloats()
        f.withUnsafeMutableBufferPointer { p in
            var y0 = 0
            while y0 < h {
                var x0 = 0
                let y1 = min(h, y0 + cell)
                while x0 < w {
                    let x1 = min(w, x0 + cell)
                    var sum: (Float, Float, Float, Float) = (0, 0, 0, 0)
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let i = (y * w + x) * 4
                            sum.0 += p[i]; sum.1 += p[i + 1]; sum.2 += p[i + 2]; sum.3 += p[i + 3]
                        }
                    }
                    let inv = 1 / Float((y1 - y0) * (x1 - x0))
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let i = (y * w + x) * 4
                            p[i] = sum.0 * inv; p[i + 1] = sum.1 * inv; p[i + 2] = sum.2 * inv; p[i + 3] = sum.3 * inv
                        }
                    }
                    x0 += cell
                }
                y0 += cell
            }
        }
        self = Bitmap(premultiplied: f, width: w, height: h)
    }

    /// 3×3 convolution on the colour channels (edge-clamped). Alpha is preserved.
    public mutating func convolve3x3(_ k: [Float], divisor: Float = 1, bias: Float = 0) {
        precondition(k.count == 9)
        let w = width, h = height
        if w == 0 || h == 0 { return }
        let src = data
        let div = divisor == 0 ? 1 : divisor
        data.withUnsafeMutableBufferPointer { p in
            src.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    for x in 0..<w {
                        let di = (y * w + x) * 4
                        if s[di + 3] == 0 { continue }
                        var acc: (Float, Float, Float) = (0, 0, 0)
                        for ky in 0..<3 {
                            let sy = min(h - 1, max(0, y + ky - 1))
                            for kx in 0..<3 {
                                let sx = min(w - 1, max(0, x + kx - 1))
                                let si = (sy * w + sx) * 4
                                let wgt = k[ky * 3 + kx]
                                acc.0 += Float(s[si]) * wgt; acc.1 += Float(s[si + 1]) * wgt; acc.2 += Float(s[si + 2]) * wgt
                            }
                        }
                        p[di] = clampByte(acc.0 / div + bias)
                        p[di + 1] = clampByte(acc.1 / div + bias)
                        p[di + 2] = clampByte(acc.2 / div + bias)
                    }
                }
            }
        }
    }

    public mutating func sharpen() {
        convolve3x3([0, -1, 0, -1, 5, -1, 0, -1, 0])
    }

    public mutating func emboss() {
        convolve3x3([-2, -1, 0, -1, 1, 1, 0, 1, 2], divisor: 1, bias: 0)
    }

    /// Sobel edge magnitude per channel.
    public mutating func findEdges() {
        let w = width, h = height
        if w == 0 || h == 0 { return }
        let src = data
        data.withUnsafeMutableBufferPointer { p in
            src.withUnsafeBufferPointer { s in
                for y in 0..<h {
                    let ym = max(0, y - 1), yp = min(h - 1, y + 1)
                    for x in 0..<w {
                        let di = (y * w + x) * 4
                        if s[di + 3] == 0 { continue }
                        let xm = max(0, x - 1), xp = min(w - 1, x + 1)
                        for c in 0..<3 {
                            @inline(__always) func v(_ px: Int, _ py: Int) -> Float { Float(s[(py * w + px) * 4 + c]) }
                            let gx = -v(xm, ym) - 2 * v(xm, y) - v(xm, yp) + v(xp, ym) + 2 * v(xp, y) + v(xp, yp)
                            let gy = -v(xm, ym) - 2 * v(x, ym) - v(xp, ym) + v(xm, yp) + 2 * v(x, yp) + v(xp, yp)
                            p[di + c] = clampByte((gx * gx + gy * gy).squareRoot())
                        }
                    }
                }
            }
        }
    }

    /// Classic sepia tone.
    public mutating func sepia() {
        mapColors { r, g, b in
            (min(1, 0.393 * r + 0.769 * g + 0.189 * b),
             min(1, 0.349 * r + 0.686 * g + 0.168 * b),
             min(1, 0.272 * r + 0.534 * g + 0.131 * b))
        }
    }

    /// Darkens towards the corners. `amount` 0...100.
    public mutating func vignette(amount: Double) {
        let w = width, h = height
        let strength = Float(max(0, min(100, amount)) / 100)
        if strength <= 0 || w == 0 || h == 0 { return }
        let cx = Float(w) / 2, cy = Float(h) / 2
        let maxD = (cx * cx + cy * cy).squareRoot()
        data.withUnsafeMutableBufferPointer { p in
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    if p[i + 3] == 0 { continue }
                    let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                    let d = (dx * dx + dy * dy).squareRoot() / maxD
                    let f = 1 - strength * d * d
                    p[i] = clampByte(Float(p[i]) * f)
                    p[i + 1] = clampByte(Float(p[i + 1]) * f)
                    p[i + 2] = clampByte(Float(p[i + 2]) * f)
                }
            }
        }
    }
}
