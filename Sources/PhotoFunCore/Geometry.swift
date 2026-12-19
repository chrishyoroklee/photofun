import Foundation

/// Integer rectangle in document pixel coordinates.
public struct IntRect: Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = max(0, width); self.height = max(0, height)
    }

    /// Smallest integer rect that contains the two (possibly fractional) corner points.
    public init(x0: Double, y0: Double, x1: Double, y1: Double) {
        let minX = Int(floor(min(x0, x1))), minY = Int(floor(min(y0, y1)))
        let maxX = Int(ceil(max(x0, x1))), maxY = Int(ceil(max(y0, y1)))
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static let zero = IntRect(x: 0, y: 0, width: 0, height: 0)

    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }

    public func intersection(_ o: IntRect) -> IntRect {
        let nx = max(x, o.x), ny = max(y, o.y)
        let mx = min(maxX, o.maxX), my = min(maxY, o.maxY)
        if mx <= nx || my <= ny { return .zero }
        return IntRect(x: nx, y: ny, width: mx - nx, height: my - ny)
    }

    public func union(_ o: IntRect) -> IntRect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let nx = min(x, o.x), ny = min(y, o.y)
        let mx = max(maxX, o.maxX), my = max(maxY, o.maxY)
        return IntRect(x: nx, y: ny, width: mx - nx, height: my - ny)
    }

    public func insetBy(_ d: Int) -> IntRect {
        IntRect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d)
    }

    public func contains(x px: Int, y py: Int) -> Bool {
        px >= x && py >= y && px < maxX && py < maxY
    }
}

@inline(__always) func clampByte(_ v: Int) -> UInt8 { UInt8(truncatingIfNeeded: min(255, max(0, v))) }
@inline(__always) func clampByte(_ v: Float) -> UInt8 {
    if !(v > 0) { return 0 }
    if v >= 255 { return 255 }
    return UInt8(v + 0.5)
}
@inline(__always) func clamp01(_ v: Float) -> Float { v < 0 ? 0 : (v > 1 ? 1 : v) }
@inline(__always) func clamp01(_ v: Double) -> Double { v < 0 ? 0 : (v > 1 ? 1 : v) }

/// Box-blurs an interleaved float buffer in place (edge-clamped). Used for gaussian approximation.
func boxBlur(_ buf: inout [Float], width w: Int, height h: Int, channels c: Int, radius r: Int) {
    if r <= 0 || w == 0 || h == 0 { return }
    var tmp = [Float](repeating: 0, count: buf.count)
    let norm = 1 / Float(2 * r + 1)
    buf.withUnsafeMutableBufferPointer { b in
        tmp.withUnsafeMutableBufferPointer { t in
            // Horizontal: b -> t
            for y in 0..<h {
                let row = y * w * c
                for ch in 0..<c {
                    var sum: Float = 0
                    for i in -r...r { sum += b[row + min(w - 1, max(0, i)) * c + ch] }
                    for x in 0..<w {
                        t[row + x * c + ch] = sum * norm
                        let add = min(w - 1, x + r + 1), sub = max(0, x - r)
                        sum += b[row + add * c + ch] - b[row + sub * c + ch]
                    }
                }
            }
            // Vertical: t -> b
            for x in 0..<w {
                for ch in 0..<c {
                    let col = x * c + ch
                    var sum: Float = 0
                    for i in -r...r { sum += t[min(h - 1, max(0, i)) * w * c + col] }
                    for y in 0..<h {
                        b[y * w * c + col] = sum * norm
                        let add = min(h - 1, y + r + 1), sub = max(0, y - r)
                        sum += t[add * w * c + col] - t[sub * w * c + col]
                    }
                }
            }
        }
    }
}

/// Three box radii whose successive application approximates a gaussian of the given sigma.
func boxRadii(sigma: Double) -> [Int] {
    if sigma <= 0 { return [] }
    let n = 3.0
    let wIdeal = (12 * sigma * sigma / n + 1).squareRoot()
    var wl = Int(floor(wIdeal))
    if wl % 2 == 0 { wl -= 1 }
    wl = max(1, wl)
    let wu = wl + 2
    let wlD = Double(wl)
    let mIdeal = (12 * sigma * sigma - n * wlD * wlD - 4 * n * wlD - 3 * n) / (-4 * wlD - 4)
    let m = Int(mIdeal.rounded())
    return (0..<3).map { (($0 < m ? wl : wu) - 1) / 2 }
}

func gaussianBlur(_ buf: inout [Float], width: Int, height: Int, channels: Int, sigma: Double) {
    for r in boxRadii(sigma: sigma) {
        boxBlur(&buf, width: width, height: height, channels: channels, radius: r)
    }
}
