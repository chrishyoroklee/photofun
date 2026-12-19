import Foundation

/// 2D affine map: x' = a·x + c·y + tx, y' = b·x + d·y + ty.
public struct Affine: Equatable, Codable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, tx: Double = 0, ty: Double = 0) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = Affine()
    public static func translation(_ x: Double, _ y: Double) -> Affine { Affine(tx: x, ty: y) }

    /// Scale then rotate (clockwise on screen, in degrees) about a pivot, then move by an offset.
    public static func scaleRotate(scaleX: Double, scaleY: Double, degrees: Double, pivotX: Double, pivotY: Double,
                                   offsetX: Double = 0, offsetY: Double = 0) -> Affine {
        let rad = degrees * Double.pi / 180
        let cosA = cos(rad), sinA = sin(rad)
        let a = scaleX * cosA, b = scaleX * sinA, c = -scaleY * sinA, d = scaleY * cosA
        return Affine(a: a, b: b, c: c, d: d,
                      tx: pivotX + offsetX - (a * pivotX + c * pivotY),
                      ty: pivotY + offsetY - (b * pivotX + d * pivotY))
    }

    @inline(__always)
    public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    /// The map "self, then `next`".
    public func concatenating(_ next: Affine) -> Affine {
        Affine(a: next.a * a + next.c * b, b: next.b * a + next.d * b,
               c: next.a * c + next.c * d, d: next.b * c + next.d * d,
               tx: next.a * tx + next.c * ty + next.tx, ty: next.b * tx + next.d * ty + next.ty)
    }

    public var determinant: Double { a * d - b * c }

    public func inverted() -> Affine? {
        let det = determinant
        if abs(det) < 1e-12 { return nil }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Affine(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }
}

/// One anchor of a Bézier path with its incoming and outgoing control points (absolute coordinates).
public struct PathAnchor: Equatable, Codable {
    public var x: Double, y: Double
    public var inX: Double, inY: Double
    public var outX: Double, outY: Double

    public init(x: Double, y: Double) {
        self.x = x; self.y = y; inX = x; inY = y; outX = x; outY = y
    }

    public init(x: Double, y: Double, inX: Double, inY: Double, outX: Double, outY: Double) {
        self.x = x; self.y = y; self.inX = inX; self.inY = inY; self.outX = outX; self.outY = outY
    }
}

/// A filled vector outline.
public struct ShapeContent: Equatable, Codable {
    public var anchors: [PathAnchor]
    public var closed: Bool
    public var fill: RGBA

    public init(anchors: [PathAnchor], closed: Bool = true, fill: RGBA) {
        self.anchors = anchors; self.closed = closed; self.fill = fill
    }

    public static func rectangle(x0: Double, y0: Double, x1: Double, y1: Double, fill: RGBA) -> ShapeContent {
        ShapeContent(anchors: [PathAnchor(x: x0, y: y0), PathAnchor(x: x1, y: y0),
                               PathAnchor(x: x1, y: y1), PathAnchor(x: x0, y: y1)], fill: fill)
    }

    public static func ellipse(x0: Double, y0: Double, x1: Double, y1: Double, fill: RGBA) -> ShapeContent {
        let cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, rx = abs(x1 - x0) / 2, ry = abs(y1 - y0) / 2
        let k = 0.5522847498  // control distance that best approximates a quarter circle
        return ShapeContent(anchors: [
            PathAnchor(x: cx, y: cy - ry, inX: cx - rx * k, inY: cy - ry, outX: cx + rx * k, outY: cy - ry),
            PathAnchor(x: cx + rx, y: cy, inX: cx + rx, inY: cy - ry * k, outX: cx + rx, outY: cy + ry * k),
            PathAnchor(x: cx, y: cy + ry, inX: cx + rx * k, inY: cy + ry, outX: cx - rx * k, outY: cy + ry),
            PathAnchor(x: cx - rx, y: cy, inX: cx - rx, inY: cy + ry * k, outX: cx - rx, outY: cy - ry * k),
        ], fill: fill)
    }

    public func transformed(by t: Affine) -> ShapeContent {
        var out = self
        out.anchors = anchors.map {
            let p = t.apply($0.x, $0.y), i = t.apply($0.inX, $0.inY), o = t.apply($0.outX, $0.outY)
            return PathAnchor(x: p.x, y: p.y, inX: i.x, inY: i.y, outX: o.x, outY: o.y)
        }
        return out
    }

    /// The outline as a polygon (curves subdivided finely enough to look smooth).
    public func flattened() -> [(x: Double, y: Double)] {
        guard let first = anchors.first else { return [] }
        var points: [(x: Double, y: Double)] = [(first.x, first.y)]
        let count = anchors.count
        let segments = closed ? count : count - 1
        if segments <= 0 { return points }
        for i in 0..<segments {
            let p0 = anchors[i], p3 = anchors[(i + 1) % count]
            let straight = p0.outX == p0.x && p0.outY == p0.y && p3.inX == p3.x && p3.inY == p3.y
            if straight {
                points.append((p3.x, p3.y))
                continue
            }
            let chord = hypot(p0.outX - p0.x, p0.outY - p0.y) + hypot(p3.inX - p0.outX, p3.inY - p0.outY)
                + hypot(p3.x - p3.inX, p3.y - p3.inY)
            let steps = min(200, max(8, Int(chord / 3)))
            for s in 1...steps {
                let t = Double(s) / Double(steps), u = 1 - t
                let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
                points.append((w0 * p0.x + w1 * p0.outX + w2 * p3.inX + w3 * p3.x,
                               w0 * p0.y + w1 * p0.outY + w2 * p3.inY + w3 * p3.y))
            }
        }
        return points
    }

    public func coverage(width: Int, height: Int) -> Mask {
        Mask.polygon(width: width, height: height, points: flattened())
    }

    public func rasterized(width: Int, height: Int) -> Bitmap {
        var out = Bitmap(width: width, height: height)
        out.fill(fill, mask: coverage(width: width, height: height))
        return out
    }

    /// SVG path data ("M … C … Z").
    public var svgPath: String {
        guard let first = anchors.first else { return "" }
        func n(_ v: Double) -> String { String(format: "%.2f", v) }
        var d = "M\(n(first.x)) \(n(first.y))"
        let count = anchors.count
        let segments = closed ? count : count - 1
        if segments > 0 {
            for i in 0..<segments {
                let p0 = anchors[i], p3 = anchors[(i + 1) % count]
                d += " C\(n(p0.outX)) \(n(p0.outY)) \(n(p3.inX)) \(n(p3.inY)) \(n(p3.x)) \(n(p3.y))"
            }
        }
        return closed ? d + " Z" : d
    }
}

/// The untouched pixels of a placed image and where they currently sit on the canvas.
public struct SmartContent: Equatable {
    public var source: Bitmap
    /// Maps source pixel coordinates to canvas coordinates.
    public var transform: Affine

    public init(source: Bitmap, transform: Affine) {
        self.source = source; self.transform = transform
    }

    public func rendered(width: Int, height: Int) -> Bitmap {
        source.warped(by: transform, width: width, height: height)
    }
}

extension Bitmap {
    /// Draws this bitmap through an affine map onto a new transparent canvas (bilinear; large
    /// reductions are pre-shrunk so they stay smooth).
    public func warped(by transform: Affine, width w: Int, height h: Int) -> Bitmap {
        guard w > 0, h > 0, width > 0, height > 0, abs(transform.determinant) > 1e-9 else {
            return Bitmap(width: max(0, w), height: max(0, h))
        }
        var source = self
        var t = transform
        let scaleX = hypot(t.a, t.b), scaleY = hypot(t.c, t.d)
        if scaleX < 0.6 || scaleY < 0.6 {
            // Shrink by area averaging first so no source pixels are skipped.
            let fx = min(1, max(scaleX, 1.0 / Double(width))), fy = min(1, max(scaleY, 1.0 / Double(height)))
            let nw = max(1, Int((Double(width) * fx).rounded())), nh = max(1, Int((Double(height) * fy).rounded()))
            source = resized(toWidth: nw, height: nh)
            let pre = Affine(a: Double(width) / Double(nw), d: Double(height) / Double(nh))
            t = pre.concatenating(t)
        }
        guard let inv = t.inverted() else { return Bitmap(width: w, height: h) }
        let sw = source.width, sh = source.height
        // Only the destination rows and columns the source can reach need visiting.
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for (cx, cy) in [(0.0, 0.0), (Double(sw), 0.0), (0.0, Double(sh)), (Double(sw), Double(sh))] {
            let p = t.apply(cx, cy)
            minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let box = IntRect(x0: minX - 1, y0: minY - 1, x1: maxX + 1, y1: maxY + 1)
            .intersection(IntRect(x: 0, y: 0, width: w, height: h))
        var out = Bitmap(width: w, height: h)
        if box.isEmpty { return out }
        source.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { op in
                let o = SharedBuffer(base: op.baseAddress!)
                parallelRanges(box.height, workPerItem: box.width * 8) { rows in
                for y in (box.y + rows.lowerBound)..<(box.y + rows.upperBound) {
                    for x in box.x..<box.maxX {
                        let p = inv.apply(Double(x) + 0.5, Double(y) + 0.5)
                        let sx = p.x - 0.5, sy = p.y - 0.5
                        if sx <= -1 || sy <= -1 || sx >= Double(sw) || sy >= Double(sh) { continue }
                        let x0 = Int(floor(sx)), y0 = Int(floor(sy))
                        let fx = Float(sx - Double(x0)), fy = Float(sy - Double(y0))
                        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                        for k in 0..<4 {
                            let px = x0 + (k & 1), py = y0 + (k >> 1)
                            if px < 0 || py < 0 || px >= sw || py >= sh { continue }
                            let wgt: Float = ((k & 1) == 0 ? 1 - fx : fx) * ((k >> 1) == 0 ? 1 - fy : fy)
                            if wgt == 0 { continue }
                            let si = (py * sw + px) * 4
                            let alpha = Float(s[si + 3]) * wgt
                            r += Float(s[si]) * alpha; g += Float(s[si + 1]) * alpha; b += Float(s[si + 2]) * alpha
                            a += alpha
                        }
                        if a < 0.5 { continue }
                        let di = (y * w + x) * 4
                        o[di] = clampByte(r / a); o[di + 1] = clampByte(g / a); o[di + 2] = clampByte(b / a)
                        o[di + 3] = clampByte(a)
                    }
                }
                }
            }
        }
        return out
    }
}
