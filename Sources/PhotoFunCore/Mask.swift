import Foundation

public enum SelectionMode {
    case replace, add, subtract, intersect
}

/// A straight line piece of a selection outline, in document pixel-corner coordinates.
public struct OutlineSegment: Equatable {
    public var x0: Int, y0: Int, x1: Int, y1: Int
}

/// 8-bit coverage mask the size of the document. Used for selections, shapes and brush coverage.
public struct Mask: Equatable {
    public private(set) var width: Int
    public private(set) var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.data = [UInt8](repeating: fill, count: self.width * self.height)
    }

    public subscript(x: Int, y: Int) -> UInt8 {
        get { (x >= 0 && y >= 0 && x < width && y < height) ? data[y * width + x] : 0 }
        set { if x >= 0 && y >= 0 && x < width && y < height { data[y * width + x] = newValue } }
    }

    public var isEmpty: Bool { !data.contains { $0 != 0 } }

    /// Bounding box of non-zero coverage.
    public func bounds() -> IntRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        let w = width, h = height
        data.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let row = y * w
                var first = -1, last = -1
                for x in 0..<w where p[row + x] != 0 {
                    if first < 0 { first = x }
                    last = x
                }
                if first >= 0 {
                    if first < minX { minX = first }
                    if last > maxX { maxX = last }
                    if y < minY { minY = y }
                    maxY = y
                }
            }
        }
        if maxX < 0 { return nil }
        return IntRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    // MARK: Shape constructors

    public static func rect(width: Int, height: Int, rect: IntRect) -> Mask {
        var m = Mask(width: width, height: height)
        let r = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX { m.data[y * width + x] = 255 }
        }
        return m
    }

    /// Antialiased ellipse inscribed in `rect`.
    public static func ellipse(width: Int, height: Int, rect: IntRect) -> Mask {
        var m = Mask(width: width, height: height)
        if rect.isEmpty { return m }
        let rx = Double(rect.width) / 2, ry = Double(rect.height) / 2
        let cx = Double(rect.x) + rx, cy = Double(rect.y) + ry
        let r = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX {
                let nx = (Double(x) + 0.5 - cx) / rx, ny = (Double(y) + 0.5 - cy) / ry
                let len = (nx * nx + ny * ny).squareRoot()
                if len < 1e-9 { m.data[y * width + x] = 255; continue }
                // Approximate signed distance in pixels using the gradient of the implicit function.
                let gx = nx / rx / len, gy = ny / ry / len
                let grad = (gx * gx + gy * gy).squareRoot()
                let dist = (len - 1) / max(grad, 1e-9)
                m.data[y * width + x] = UInt8((clamp01(0.5 - dist) * 255).rounded())
            }
        }
        return m
    }

    /// Antialiased even-odd polygon fill (used by the lasso).
    public static func polygon(width: Int, height: Int, points: [(x: Double, y: Double)]) -> Mask {
        var m = Mask(width: width, height: height)
        guard points.count >= 3, width > 0, height > 0 else { return m }
        let minY = max(0, Int(floor(points.map { $0.y }.min()!)))
        let maxY = min(height - 1, Int(ceil(points.map { $0.y }.max()!)))
        if maxY < minY { return m }
        let sub = 4
        var acc = [Float](repeating: 0, count: width)
        var xs = [Double]()
        for y in minY...maxY {
            for i in 0..<width { acc[i] = 0 }
            for s in 0..<sub {
                let sy = Double(y) + (Double(s) + 0.5) / Double(sub)
                xs.removeAll(keepingCapacity: true)
                var j = points.count - 1
                for i in 0..<points.count {
                    let a = points[i], b = points[j]
                    if (a.y <= sy && b.y > sy) || (b.y <= sy && a.y > sy) {
                        xs.append(a.x + (sy - a.y) / (b.y - a.y) * (b.x - a.x))
                    }
                    j = i
                }
                xs.sort()
                var k = 0
                while k + 1 < xs.count {
                    let x0 = max(0, xs[k]), x1 = min(Double(width), xs[k + 1])
                    k += 2
                    if x1 <= x0 { continue }
                    let ix0 = Int(floor(x0)), ix1 = min(width - 1, Int(floor(x1)))
                    if ix0 == ix1 {
                        acc[ix0] += Float(x1 - x0)
                    } else {
                        acc[ix0] += Float(Double(ix0 + 1) - x0)
                        if ix1 > ix0 + 1 { for x in (ix0 + 1)..<ix1 { acc[x] += 1 } }
                        acc[ix1] += Float(x1 - Double(ix1))
                    }
                }
            }
            for x in 0..<width where acc[x] > 0 {
                m.data[y * width + x] = clampByte(acc[x] / Float(sub) * 255)
            }
        }
        return m
    }

    /// Antialiased line with round caps.
    public static func line(width: Int, height: Int, x0: Double, y0: Double, x1: Double, y1: Double, thickness: Double) -> Mask {
        var m = Mask(width: width, height: height)
        let r = max(0.5, thickness / 2)
        let box = IntRect(x0: min(x0, x1) - r - 1, y0: min(y0, y1) - r - 1, x1: max(x0, x1) + r + 1, y1: max(y0, y1) + r + 1)
            .intersection(IntRect(x: 0, y: 0, width: width, height: height))
        let dx = x1 - x0, dy = y1 - y0
        let lenSq = dx * dx + dy * dy
        for y in box.y..<box.maxY {
            for x in box.x..<box.maxX {
                let px = Double(x) + 0.5 - x0, py = Double(y) + 0.5 - y0
                let t = lenSq > 0 ? clamp01((px * dx + py * dy) / lenSq) : 0
                let ex = px - t * dx, ey = py - t * dy
                let d = (ex * ex + ey * ey).squareRoot()
                m.data[y * width + x] = UInt8((clamp01(r + 0.5 - d) * 255).rounded())
            }
        }
        return m
    }

    /// Coverage of a line of the given thickness through `points` (round joins and ends).
    public static func polyline(width: Int, height: Int, points: [(x: Double, y: Double)], closed: Bool, thickness: Double) -> Mask {
        var m = Mask(width: width, height: height)
        guard points.count >= 2, width > 0, height > 0 else { return m }
        let r = max(0.5, thickness / 2)
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        var path = points
        if closed, let first = points.first { path.append(first) }
        m.data.withUnsafeMutableBufferPointer { p in
            for s in 1..<path.count {
                let x0 = path[s - 1].x, y0 = path[s - 1].y, x1 = path[s].x, y1 = path[s].y
                let box = IntRect(x0: min(x0, x1) - r - 1, y0: min(y0, y1) - r - 1, x1: max(x0, x1) + r + 1, y1: max(y0, y1) + r + 1)
                    .intersection(canvas)
                if box.isEmpty { continue }
                let dx = x1 - x0, dy = y1 - y0
                let lenSq = dx * dx + dy * dy
                for y in box.y..<box.maxY {
                    for x in box.x..<box.maxX {
                        let px = Double(x) + 0.5 - x0, py = Double(y) + 0.5 - y0
                        let t = lenSq > 0 ? clamp01((px * dx + py * dy) / lenSq) : 0
                        let ex = px - t * dx, ey = py - t * dy
                        let c = clamp01(r + 0.5 - (ex * ex + ey * ey).squareRoot())
                        if c <= 0 { continue }
                        let v = UInt8((c * 255).rounded())
                        if v > p[y * width + x] { p[y * width + x] = v }
                    }
                }
            }
        }
        return m
    }

    // MARK: Combining

    public func combined(with other: Mask, mode: SelectionMode) -> Mask {
        precondition(other.width == width && other.height == height, "mask size mismatch")
        if mode == .replace { return other }
        var out = self
        let n = data.count
        out.data.withUnsafeMutableBufferPointer { p in
            other.data.withUnsafeBufferPointer { q in
                for i in 0..<n {
                    let a = Int(p[i]), b = Int(q[i])
                    switch mode {
                    case .add: p[i] = UInt8(max(a, b))
                    case .subtract: p[i] = UInt8(min(a, 255 - b))
                    case .intersect: p[i] = UInt8(min(a, b))
                    case .replace: break
                    }
                }
            }
        }
        return out
    }

    public func inverted() -> Mask {
        var out = self
        for i in 0..<out.data.count { out.data[i] = 255 - out.data[i] }
        return out
    }

    /// Softens the edge with a gaussian of the given radius.
    public func feathered(radius: Double) -> Mask {
        if radius <= 0 { return self }
        var f = data.map { Float($0) }
        gaussianBlur(&f, width: width, height: height, channels: 1, sigma: radius)
        var out = self
        for i in 0..<f.count { out.data[i] = clampByte(f[i]) }
        return out
    }

    /// Grows (positive) or shrinks (negative) the selection by a number of pixels.
    public func expanded(by pixels: Int) -> Mask {
        if pixels == 0 { return self }
        let r = abs(pixels)
        // Blur a hard version and re-threshold: cheap, and round at the corners.
        var f = data.map { Float($0 >= 128 ? 255 : 0) }
        boxBlur(&f, width: width, height: height, channels: 1, radius: r)
        let window = Float((2 * r + 1) * (2 * r + 1))
        var out = self
        for i in 0..<f.count {
            // Grow: any covered pixel in the window. Shrink: the whole window must be covered.
            let covered = f[i] / 255 * window
            out.data[i] = pixels > 0 ? (covered >= 0.5 ? 255 : 0) : (covered >= window - 0.5 ? 255 : 0)
        }
        return out
    }

    public func translated(dx: Int, dy: Int, fill: UInt8 = 0) -> Mask {
        if dx == 0 && dy == 0 { return self }
        var out = Mask(width: width, height: height, fill: fill)
        for y in 0..<height {
            let sy = y - dy
            if sy < 0 || sy >= height { continue }
            for x in 0..<width {
                let sx = x - dx
                if sx < 0 || sx >= width { continue }
                out.data[y * width + x] = data[sy * width + sx]
            }
        }
        return out
    }

    public func cropped(to rect: IntRect) -> Mask {
        var out = Mask(width: rect.width, height: rect.height)
        let src = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        for y in src.y..<src.maxY {
            for x in src.x..<src.maxX {
                out.data[(y - rect.y) * out.width + (x - rect.x)] = data[y * width + x]
            }
        }
        return out
    }

    // MARK: Outline ("marching ants")

    /// Boundary between selected (>= 50%) and unselected pixels as merged axis-aligned segments.
    public func outlineSegments() -> [OutlineSegment] {
        var segs = [OutlineSegment]()
        let w = width, h = height
        if w == 0 || h == 0 { return segs }
        data.withUnsafeBufferPointer { p in
            @inline(__always) func inside(_ x: Int, _ y: Int) -> Bool {
                x >= 0 && y >= 0 && x < w && y < h && p[y * w + x] >= 128
            }
            // Horizontal edges lie on the line between row y-1 and row y.
            for y in 0...h {
                var start = -1
                for x in 0...w {
                    let edge = x < w && inside(x, y - 1) != inside(x, y)
                    if edge {
                        if start < 0 { start = x }
                    } else if start >= 0 {
                        segs.append(OutlineSegment(x0: start, y0: y, x1: x, y1: y))
                        start = -1
                    }
                }
            }
            // Vertical edges lie between column x-1 and column x.
            for x in 0...w {
                var start = -1
                for y in 0...h {
                    let edge = y < h && inside(x - 1, y) != inside(x, y)
                    if edge {
                        if start < 0 { start = y }
                    } else if start >= 0 {
                        segs.append(OutlineSegment(x0: x, y0: start, x1: x, y1: y))
                        start = -1
                    }
                }
            }
        }
        return segs
    }
}

extension Bitmap {
    /// Mask of pixels similar to the one at (x, y) — the basis of the magic wand and paint bucket.
    public func floodMask(x sx: Int, y sy: Int, tolerance: Int, contiguous: Bool = true) -> Mask {
        let w = width, h = height
        var mask = Mask(width: w, height: h)
        guard sx >= 0, sy >= 0, sx < w, sy < h else { return mask }
        let target = self[sx, sy]
        let tr = Int(target.r), tg = Int(target.g), tb = Int(target.b), ta = Int(target.a)
        let tol = max(0, min(255, tolerance))
        data.withUnsafeBufferPointer { p in
            mask.data.withUnsafeMutableBufferPointer { m in
                @inline(__always) func matches(_ i: Int) -> Bool {
                    let a = Int(p[i * 4 + 3])
                    if a == 0 && ta == 0 { return true }
                    if abs(a - ta) > tol { return false }
                    // Compare colour weighted by alpha so near-transparent pixels compare mostly by alpha.
                    return abs(Int(p[i * 4]) - tr) <= tol && abs(Int(p[i * 4 + 1]) - tg) <= tol
                        && abs(Int(p[i * 4 + 2]) - tb) <= tol
                }
                if !contiguous {
                    for i in 0..<(w * h) where matches(i) { m[i] = 255 }
                    return
                }
                // Scanline flood fill.
                var stack = [(Int, Int)]()
                stack.append((sx, sy))
                while let (x, y) = stack.popLast() {
                    if m[y * w + x] != 0 || !matches(y * w + x) { continue }
                    var left = x, right = x
                    while left > 0 && m[y * w + left - 1] == 0 && matches(y * w + left - 1) { left -= 1 }
                    while right < w - 1 && m[y * w + right + 1] == 0 && matches(y * w + right + 1) { right += 1 }
                    for i in left...right { m[y * w + i] = 255 }
                    for ny in [y - 1, y + 1] where ny >= 0 && ny < h {
                        var i = left
                        while i <= right {
                            if m[ny * w + i] == 0 && matches(ny * w + i) {
                                stack.append((i, ny))
                                // Skip the rest of this run; the pop will expand it.
                                while i <= right && m[ny * w + i] == 0 && matches(ny * w + i) { i += 1 }
                            } else {
                                i += 1
                            }
                        }
                    }
                }
            }
        }
        return mask
    }
}

// MARK: Bitmap bridging (layer masks are painted with the ordinary bitmap tools)

extension Mask {
    /// Opaque greyscale image of the mask: white reveals, black hides.
    public var bitmap: Bitmap {
        var out = Bitmap(width: width, height: height)
        let n = width * height
        out.data.withUnsafeMutableBufferPointer { p in
            data.withUnsafeBufferPointer { m in
                for i in 0..<n {
                    p[i * 4] = m[i]; p[i * 4 + 1] = m[i]; p[i * 4 + 2] = m[i]; p[i * 4 + 3] = 255
                }
            }
        }
        return out
    }

    /// Mask from the luminance of an image; transparent pixels count as black.
    public init(bitmap: Bitmap) {
        self.init(width: bitmap.width, height: bitmap.height)
        assign(from: bitmap, rect: IntRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
    }

    /// Updates part of the mask from the luminance of a same-sized image.
    public mutating func assign(from bitmap: Bitmap, rect: IntRect) {
        precondition(bitmap.width == width && bitmap.height == height, "mask size mismatch")
        let r = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        let w = width
        data.withUnsafeMutableBufferPointer { m in
            bitmap.data.withUnsafeBufferPointer { p in
                for y in r.y..<r.maxY {
                    for x in r.x..<r.maxX {
                        let i = y * w + x
                        let lum = (Int(p[i * 4]) * 77 + Int(p[i * 4 + 1]) * 150 + Int(p[i * 4 + 2]) * 29 + 128) >> 8
                        m[i] = UInt8((lum * Int(p[i * 4 + 3]) + 127) / 255)
                    }
                }
            }
        }
    }

    /// Runs a geometric bitmap operation (flip, rotate, resize, crop) on the mask.
    /// Areas the operation leaves empty become 0.
    public func mapped(_ f: (Bitmap) -> Bitmap) -> Mask {
        var carrier = Bitmap(width: width, height: height)
        let n = width * height
        for i in 0..<n {
            carrier.data[i * 4] = 255; carrier.data[i * 4 + 1] = 255; carrier.data[i * 4 + 2] = 255
            carrier.data[i * 4 + 3] = data[i]
        }
        let result = f(carrier)
        var out = Mask(width: result.width, height: result.height)
        for i in 0..<(result.width * result.height) { out.data[i] = result.data[i * 4 + 3] }
        return out
    }
}
