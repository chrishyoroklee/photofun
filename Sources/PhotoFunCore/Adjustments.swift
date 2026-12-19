import Foundation

// Colour adjustments. All operate on the colour channels and leave alpha untouched.
extension Bitmap {
    /// Applies per-channel lookup tables.
    public mutating func applyLUT(r: [UInt8], g: [UInt8], b: [UInt8]) {
        precondition(r.count == 256 && g.count == 256 && b.count == 256)
        let n = width * height
        data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n where p[i * 4 + 3] != 0 {
                p[i * 4] = r[Int(p[i * 4])]
                p[i * 4 + 1] = g[Int(p[i * 4 + 1])]
                p[i * 4 + 2] = b[Int(p[i * 4 + 2])]
            }
        }
    }

    private mutating func applyLUT(_ f: (Double) -> Double) {
        let lut = (0..<256).map { clampByte(Float(f(Double($0) / 255) * 255)) }
        applyLUT(r: lut, g: lut, b: lut)
    }

    /// brightness and contrast are each -100...100.
    public mutating func adjustBrightnessContrast(brightness: Double, contrast: Double) {
        let c = max(-100, min(100, contrast)) * 2.55
        let factor = (259 * (c + 255)) / (255 * (259 - c))
        let offset = max(-100, min(100, brightness)) / 100 * 0.5
        applyLUT { (($0 - 0.5) * factor + 0.5) + offset }
    }

    /// Input black/white points are 0...255, gamma is the midtone exponent (1 = unchanged).
    public mutating func adjustLevels(black: Double, white: Double, gamma: Double) {
        let lo = max(0, min(254, black)) / 255
        let hi = max(lo + 1.0 / 255, min(255, white) / 255)
        let g = max(0.05, gamma)
        applyLUT { pow(clamp01(($0 - lo) / (hi - lo)), 1 / g) }
    }

    public mutating func invert() {
        applyLUT { 1 - $0 }
    }

    public mutating func posterize(levels: Int) {
        let n = Double(max(2, min(255, levels)))
        applyLUT { floor(min(0.9999, $0) * n) / (n - 1) }
    }

    /// Shifts each channel by -100...100.
    public mutating func adjustColorBalance(red: Double, green: Double, blue: Double) {
        func lut(_ shift: Double) -> [UInt8] {
            let s = max(-100, min(100, shift)) / 100 * 0.5
            return (0..<256).map { clampByte(Float((Double($0) / 255 + s) * 255)) }
        }
        applyLUT(r: lut(red), g: lut(green), b: lut(blue))
    }

    public mutating func desaturate() {
        mapColors { r, g, b in
            let l = 0.299 * r + 0.587 * g + 0.114 * b
            return (l, l, l)
        }
    }

    /// Pixels at or above the level (0...255 luminance) become white, others black.
    public mutating func threshold(level: Double) {
        let t = Float(level / 255)
        mapColors { r, g, b in
            let v: Float = (0.299 * r + 0.587 * g + 0.114 * b) >= t ? 1 : 0
            return (v, v, v)
        }
    }

    /// hue is -180...180 degrees; saturation and lightness are -100...100.
    public mutating func adjustHueSaturation(hue: Double, saturation: Double, lightness: Double) {
        let hShift = Float(hue / 360)
        let sat = Float(max(-100, min(100, saturation)) / 100)
        let light = Float(max(-100, min(100, lightness)) / 100)
        mapColors { r, g, b in
            var (h, s, l) = rgbToHSL(r, g, b)
            h += hShift
            h -= h.rounded(.down)
            s = sat >= 0 ? s + (1 - s) * sat : s * (1 + sat)
            var (nr, ng, nb) = hslToRGB(h, s, l)
            if light >= 0 {
                nr += (1 - nr) * light; ng += (1 - ng) * light; nb += (1 - nb) * light
            } else {
                nr *= 1 + light; ng *= 1 + light; nb *= 1 + light
            }
            return (nr, ng, nb)
        }
    }

    /// Runs a function over every non-transparent pixel's normalised RGB.
    mutating func mapColors(_ f: (Float, Float, Float) -> (Float, Float, Float)) {
        let n = width * height
        data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n where p[i * 4 + 3] != 0 {
                let (r, g, b) = f(Float(p[i * 4]) / 255, Float(p[i * 4 + 1]) / 255, Float(p[i * 4 + 2]) / 255)
                p[i * 4] = clampByte(r * 255)
                p[i * 4 + 1] = clampByte(g * 255)
                p[i * 4 + 2] = clampByte(b * 255)
            }
        }
    }
}

func rgbToHSL(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
    let mx = max(r, g, b), mn = min(r, g, b)
    let l = (mx + mn) / 2
    let d = mx - mn
    if d < 1e-6 { return (0, 0, l) }
    let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
    var h: Float
    if mx == r {
        h = (g - b) / d + (g < b ? 6 : 0)
    } else if mx == g {
        h = (b - r) / d + 2
    } else {
        h = (r - g) / d + 4
    }
    return (h / 6, s, l)
}

func hslToRGB(_ h: Float, _ s: Float, _ l: Float) -> (Float, Float, Float) {
    if s < 1e-6 { return (l, l, l) }
    let q = l < 0.5 ? l * (1 + s) : l + s - l * s
    let p = 2 * l - q
    func channel(_ tIn: Float) -> Float {
        var t = tIn
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6 { return p + (q - p) * 6 * t }
        if t < 0.5 { return q }
        if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
        return p
    }
    return (channel(h + 1.0 / 3), channel(h), channel(h - 1.0 / 3))
}
