import Foundation

public struct BrushSettings: Equatable {
    /// Diameter in pixels.
    public var size: Double
    /// 0 = fully soft edge, 1 = hard edge.
    public var hardness: Double
    /// Maximum opacity of the whole stroke (overlapping dabs within one stroke do not build up).
    public var opacity: Double
    /// Distance between dabs as a fraction of the size.
    public var spacing: Double
    /// When false the dab has a hard, aliased edge (pencil).
    public var antialiased: Bool
    /// Pen pressure scales the brush size (light pressure draws a thinner line).
    public var pressureSize: Bool
    /// Pen pressure scales how strongly each dab covers.
    public var pressureOpacity: Bool

    public init(size: Double = 20, hardness: Double = 0.8, opacity: Double = 1, spacing: Double = 0.1, antialiased: Bool = true,
                pressureSize: Bool = false, pressureOpacity: Bool = false) {
        self.size = size; self.hardness = hardness; self.opacity = opacity
        self.spacing = spacing; self.antialiased = antialiased
        self.pressureSize = pressureSize; self.pressureOpacity = pressureOpacity
    }
}

public enum StrokeKind: Equatable {
    case paint(RGBA)
    case erase
    /// Paints pixels sampled from the layer at an offset (clone stamp).
    case clone(dx: Int, dy: Int)
    /// Lightens what is already there (exposure 0...1).
    case dodge(exposure: Double)
    /// Darkens what is already there (exposure 0...1).
    case burn(exposure: Double)
}

/// One continuous brush stroke. Accumulates dab coverage, then re-renders the affected
/// region of the layer from the pre-stroke snapshot, so stroke opacity behaves uniformly.
public struct StrokeSession {
    public let base: Bitmap
    public let settings: BrushSettings
    public let kind: StrokeKind
    public private(set) var coverage: Mask
    private var last: (x: Double, y: Double)?
    private var lastPressure: Double = 1
    private var distanceToNextDab: Double = 0

    public init(base: Bitmap, settings: BrushSettings, kind: StrokeKind) {
        self.base = base
        self.settings = settings
        self.kind = kind
        self.coverage = Mask(width: base.width, height: base.height)
    }

    /// Brush radius at a pen pressure (0...1).
    private func radius(_ pressure: Double) -> Double {
        let scale = settings.pressureSize ? max(0.08, clamp01(pressure)) : 1
        return max(0.5, settings.size * scale / 2)
    }

    private func step(_ pressure: Double) -> Double {
        max(0.5, radius(pressure) * 2 * max(0.02, settings.spacing))
    }

    /// Starts the stroke; returns the rectangle whose coverage changed. `pressure` is 1 for a mouse.
    public mutating func begin(x: Double, y: Double, pressure: Double = 1) -> IntRect {
        last = (x, y)
        lastPressure = pressure
        distanceToNextDab = step(pressure)
        return dab(x: x, y: y, pressure: pressure)
    }

    /// Extends the stroke to a new point; returns the rectangle whose coverage changed.
    public mutating func move(toX x: Double, y: Double, pressure: Double = 1) -> IntRect {
        guard let from = last else { return begin(x: x, y: y, pressure: pressure) }
        let dx = x - from.x, dy = y - from.y
        let dist = (dx * dx + dy * dy).squareRoot()
        var dirty = IntRect.zero
        if dist <= 0 { return dirty }
        let startPressure = lastPressure
        var travelled = distanceToNextDab
        while travelled <= dist {
            let t = travelled / dist
            // Pressure changes smoothly along the segment.
            let p = startPressure + (pressure - startPressure) * t
            dirty = dirty.union(dab(x: from.x + dx * t, y: from.y + dy * t, pressure: p))
            travelled += step(p)
        }
        distanceToNextDab = travelled - dist
        last = (x, y)
        lastPressure = pressure
        return dirty
    }

    private mutating func dab(x cx: Double, y cy: Double, pressure: Double) -> IntRect {
        let r = radius(pressure)
        let flow = settings.pressureOpacity ? clamp01(pressure) : 1
        let w = coverage.width, h = coverage.height
        let box = IntRect(x0: cx - r - 1, y0: cy - r - 1, x1: cx + r + 1, y1: cy + r + 1)
            .intersection(IntRect(x: 0, y: 0, width: w, height: h))
        if box.isEmpty { return box }
        let hard = clamp01(settings.hardness)
        let inner = r * hard
        let falloff = max(r - inner, 1e-6)
        let aa = settings.antialiased
        coverage.data.withUnsafeMutableBufferPointer { m in
            for y in box.y..<box.maxY {
                let py = Double(y) + 0.5 - cy
                for x in box.x..<box.maxX {
                    let px = Double(x) + 0.5 - cx
                    let d = (px * px + py * py).squareRoot()
                    var c: Double
                    if !aa {
                        c = d <= r ? 1 : 0
                    } else {
                        // Hard core, smooth falloff to the rim, and a 1px antialiased edge.
                        let edge = clamp01(r + 0.5 - d)
                        if d <= inner {
                            c = edge
                        } else {
                            let t = clamp01((r - d) / falloff)
                            c = min(edge, hard >= 0.999 ? 1 : t * t * (3 - 2 * t))
                        }
                    }
                    c *= flow
                    if c <= 0 { continue }
                    let v = UInt8((c * 255).rounded())
                    if v > m[y * w + x] { m[y * w + x] = v }
                }
            }
        }
        return box
    }

    /// Re-renders `rect` of the target layer from the base snapshot plus the stroke so far.
    public func apply(to target: inout Bitmap, rect: IntRect, selection: Mask?) {
        precondition(target.width == base.width && target.height == base.height, "stroke target size mismatch")
        let r = rect.intersection(base.bounds)
        if r.isEmpty { return }
        let w = base.width, h = base.height
        let op = Int((clamp01(settings.opacity) * 255).rounded())
        let sel = selection
        target.data.withUnsafeMutableBufferPointer { t in
            let tbase = t.baseAddress!
            base.data.withUnsafeBufferPointer { b in
                coverage.data.withUnsafeBufferPointer { cov in
                    for y in r.y..<r.maxY {
                        for x in r.x..<r.maxX {
                            let pi = y * w + x
                            let i = pi * 4
                            // Start from the untouched pixel.
                            t[i] = b[i]; t[i + 1] = b[i + 1]; t[i + 2] = b[i + 2]; t[i + 3] = b[i + 3]
                            var c = Int(cov[pi])
                            if c == 0 { continue }
                            c = (c * op + 127) / 255
                            if let s = sel { c = (c * Int(s.data[pi]) + 127) / 255 }
                            if c == 0 { continue }
                            switch kind {
                            case .paint(let color):
                                blendNormal(tbase + i, Int(color.r), Int(color.g), Int(color.b), (c * Int(color.a) + 127) / 255)
                            case .erase:
                                let a = (Int(b[i + 3]) * (255 - c) + 127) / 255
                                t[i + 3] = UInt8(a)
                                if a == 0 { t[i] = 0; t[i + 1] = 0; t[i + 2] = 0 }
                            case .clone(let dx, let dy):
                                let sx = x + dx, sy = y + dy
                                if sx < 0 || sy < 0 || sx >= w || sy >= h { continue }
                                let si = (sy * w + sx) * 4
                                blendNormal(tbase + i, Int(b[si]), Int(b[si + 1]), Int(b[si + 2]), (c * Int(b[si + 3]) + 127) / 255)
                            case .dodge(let exposure):
                                let k: Int = Int((clamp01(exposure) * Double(c)).rounded())
                                for ch in 0..<3 {
                                    let v: Int = Int(b[i + ch])
                                    let gain: Int = (255 - v) * k / 510
                                    t[i + ch] = UInt8(min(255, v + gain))
                                }
                            case .burn(let exposure):
                                let k: Int = Int((clamp01(exposure) * Double(c)).rounded())
                                for ch in 0..<3 {
                                    let v: Int = Int(b[i + ch])
                                    let loss: Int = v * k / 510
                                    t[i + ch] = UInt8(max(0, v - loss))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

public enum GradientShape {
    case linear, radial
}

extension Bitmap {
    /// Draws a two-colour gradient over the bitmap between two points.
    public mutating func drawGradient(from start: RGBA, to end: RGBA, x0: Double, y0: Double, x1: Double, y1: Double,
                                      shape: GradientShape = .linear, opacity: Double = 1, mask: Mask? = nil) {
        let w = width, h = height
        let dx = x1 - x0, dy = y1 - y0
        let lenSq = dx * dx + dy * dy
        let len = lenSq.squareRoot()
        let op = clamp01(opacity)
        let sr = Double(start.r), sg = Double(start.g), sb = Double(start.b), sa = Double(start.a)
        let er = Double(end.r), eg = Double(end.g), eb = Double(end.b), ea = Double(end.a)
        data.withUnsafeMutableBufferPointer { p in
            let base = p.baseAddress!
            for y in 0..<h {
                for x in 0..<w {
                    let cov = mask == nil ? 255 : Int(mask!.data[y * w + x])
                    if cov == 0 { continue }
                    let px = Double(x) + 0.5 - x0, py = Double(y) + 0.5 - y0
                    let t: Double
                    switch shape {
                    case .linear: t = lenSq > 0 ? clamp01((px * dx + py * dy) / lenSq) : 0
                    case .radial: t = len > 0 ? clamp01((px * px + py * py).squareRoot() / len) : 1
                    }
                    // Interpolate premultiplied so fades to transparent keep their hue.
                    let a = sa + (ea - sa) * t
                    if a <= 0 { continue }
                    let r = (sr * sa + (er * ea - sr * sa) * t) / a
                    let g = (sg * sa + (eg * ea - sg * sa) * t) / a
                    let b = (sb * sa + (eb * ea - sb * sa) * t) / a
                    let alpha = Int((a * op * Double(cov) / 255).rounded())
                    blendNormal(base + (y * w + x) * 4, Int(r.rounded()), Int(g.rounded()), Int(b.rounded()), alpha)
                }
            }
        }
    }
}

public enum ShapeKind {
    case rectangle, ellipse, line
}

extension Mask {
    /// Coverage for a filled or outlined shape dragged out between two corner points.
    public static func shape(_ kind: ShapeKind, width: Int, height: Int, x0: Double, y0: Double, x1: Double, y1: Double,
                             filled: Bool, strokeWidth: Double) -> Mask {
        switch kind {
        case .line:
            return .line(width: width, height: height, x0: x0, y0: y0, x1: x1, y1: y1, thickness: max(1, strokeWidth))
        case .rectangle, .ellipse:
            let rect = IntRect(x0: x0.rounded(), y0: y0.rounded(), x1: x1.rounded(), y1: y1.rounded())
            let outer = kind == .rectangle ? Mask.rect(width: width, height: height, rect: rect)
                : Mask.ellipse(width: width, height: height, rect: rect)
            if filled { return outer }
            let s = max(1, Int(strokeWidth.rounded()))
            let innerRect = rect.insetBy(s)
            if innerRect.isEmpty { return outer }
            let inner = kind == .rectangle ? Mask.rect(width: width, height: height, rect: innerRect)
                : Mask.ellipse(width: width, height: height, rect: innerRect)
            return outer.combined(with: inner, mode: .subtract)
        }
    }
}
