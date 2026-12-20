import Foundation

public enum BlendMode: String, CaseIterable, Codable {
    case normal, multiply, screen, overlay, darken, lighten
    case colorDodge, colorBurn, hardLight, softLight, difference, exclusion, add

    public var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .multiply: return "Multiply"
        case .screen: return "Screen"
        case .overlay: return "Overlay"
        case .darken: return "Darken"
        case .lighten: return "Lighten"
        case .colorDodge: return "Color Dodge"
        case .colorBurn: return "Color Burn"
        case .hardLight: return "Hard Light"
        case .softLight: return "Soft Light"
        case .difference: return "Difference"
        case .exclusion: return "Exclusion"
        case .add: return "Linear Dodge (Add)"
        }
    }

    /// Separable blend function on normalised channel values (backdrop, source).
    @inline(__always)
    func apply(_ b: Float, _ s: Float) -> Float {
        switch self {
        case .normal: return s
        case .multiply: return b * s
        case .screen: return b + s - b * s
        case .overlay: return b <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)
        case .darken: return min(b, s)
        case .lighten: return max(b, s)
        case .colorDodge: return b <= 0 ? 0 : (s >= 1 ? 1 : min(1, b / (1 - s)))
        case .colorBurn: return b >= 1 ? 1 : (s <= 0 ? 0 : 1 - min(1, (1 - b) / s))
        case .hardLight: return s <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)
        case .softLight:
            if s <= 0.5 { return b - (1 - 2 * s) * b * (1 - b) }
            let d: Float = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : b.squareRoot()
            return b + (2 * s - 1) * (d - b)
        case .difference: return abs(b - s)
        case .exclusion: return b + s - 2 * b * s
        case .add: return min(1, b + s)
        }
    }
}

/// A non-destructive colour adjustment, used by adjustment layers.
public struct Adjustment: Equatable, Codable {
    public enum Kind: String, Codable, CaseIterable {
        case brightnessContrast, levels, curves, hueSaturation, colorBalance, threshold, posterize, invert, desaturate

        public var displayName: String {
            switch self {
            case .brightnessContrast: return "Brightness/Contrast"
            case .levels: return "Levels"
            case .curves: return "Curves"
            case .hueSaturation: return "Hue/Saturation"
            case .colorBalance: return "Color Balance"
            case .threshold: return "Threshold"
            case .posterize: return "Posterize"
            case .invert: return "Invert"
            case .desaturate: return "Desaturate"
            }
        }
    }

    public var kind: Kind
    public var values: [Double]

    public init(kind: Kind, values: [Double] = []) {
        self.kind = kind
        self.values = values
    }

    /// Curves adjustment from control points (0...255) for the combined RGB curve and each channel.
    public static func curves(master: [CurvePoint], red: [CurvePoint] = [], green: [CurvePoint] = [],
                              blue: [CurvePoint] = []) -> Adjustment {
        var values = [Double]()
        for channel in [master, red, green, blue] {
            values.append(Double(channel.count))
            for p in channel { values.append(p.x); values.append(p.y) }
        }
        return Adjustment(kind: .curves, values: values)
    }

    /// Curves adjustment from four point lists (master, red, green, blue).
    public static func curves(channels: [[CurvePoint]]) -> Adjustment {
        func channel(_ i: Int) -> [CurvePoint] { i < channels.count ? channels[i] : [] }
        return curves(master: channel(0), red: channel(1), green: channel(2), blue: channel(3))
    }

    /// The four point lists of a curves adjustment (master, red, green, blue).
    public var curveChannels: [[CurvePoint]] {
        var out = [[CurvePoint]]()
        var i = 0
        while out.count < 4 {
            var points = [CurvePoint]()
            if i < values.count {
                let n = max(0, Int(values[i]))
                i += 1
                for _ in 0..<n where i + 1 < values.count {
                    points.append(CurvePoint(x: values[i], y: values[i + 1]))
                    i += 2
                }
            }
            out.append(points)
        }
        return out
    }

    public func apply(to bitmap: inout Bitmap) {
        func v(_ i: Int, _ fallback: Double) -> Double { i < values.count ? values[i] : fallback }
        switch kind {
        case .brightnessContrast: bitmap.adjustBrightnessContrast(brightness: v(0, 0), contrast: v(1, 0))
        case .levels: bitmap.adjustLevels(black: v(0, 0), white: v(1, 255), gamma: v(2, 1))
        case .curves:
            let c = curveChannels
            bitmap.adjustCurves(master: c[0], red: c[1], green: c[2], blue: c[3])
        case .hueSaturation: bitmap.adjustHueSaturation(hue: v(0, 0), saturation: v(1, 0), lightness: v(2, 0))
        case .colorBalance: bitmap.adjustColorBalance(red: v(0, 0), green: v(1, 0), blue: v(2, 0))
        case .threshold: bitmap.threshold(level: v(0, 128))
        case .posterize: bitmap.posterize(levels: Int(v(0, 4)))
        case .invert: bitmap.invert()
        case .desaturate: bitmap.desaturate()
        }
    }
}

public struct DropShadow: Equatable, Codable {
    public var color = RGBA.black
    public var opacity: Double = 0.6
    /// Direction the shadow falls, in degrees clockwise from "to the right".
    public var angle: Double = 45
    public var distance: Double = 8
    public var blur: Double = 6
    public init() {}

    var offset: (dx: Int, dy: Int) {
        let rad = angle * Double.pi / 180
        return (Int((cos(rad) * distance).rounded()), Int((sin(rad) * distance).rounded()))
    }
}

public struct StrokeStyle: Equatable, Codable {
    public var color = RGBA.black
    public var size: Double = 3
    public var opacity: Double = 1
    public init() {}
}

public struct ColorOverlay: Equatable, Codable {
    public var color = RGBA(r: 255, g: 0, b: 0)
    public var opacity: Double = 1
    public init() {}
}

/// Live effects rendered from a layer's shape every time it is composited.
public struct LayerStyle: Equatable, Codable {
    public var dropShadow: DropShadow?
    public var stroke: StrokeStyle?
    public var colorOverlay: ColorOverlay?
    public init() {}

    public var isEmpty: Bool { dropShadow == nil && stroke == nil && colorOverlay == nil }

    /// How far outside the layer's own pixels the effects can reach.
    public var margin: Int {
        var m = 0
        if let s = dropShadow { m = max(m, Int(s.distance.rounded(.up)) + Int((s.blur * 3).rounded(.up)) + 2) }
        if let s = stroke { m = max(m, Int(s.size.rounded(.up)) + 2) }
        return m
    }
}

/// What a text layer was rendered from, so it can be edited again later.
public struct TextContent: Equatable, Codable {
    public var string: String
    public var fontName: String?
    public var fontSize: Double
    public var color: RGBA
    /// Top-left corner of the text block in canvas coordinates.
    public var x: Double
    public var y: Double
    /// Styled text (RTF) when the layer mixes fonts, sizes or colours; `string` is its plain form.
    public var rtf: Data?
    /// Width the text wraps to; nil for a single unwrapped block.
    public var boxWidth: Double?
    /// 0 left, 1 centre, 2 right, 3 justified.
    public var alignment: Int?
    public var lineSpacing: Double?

    public init(string: String, fontName: String? = nil, fontSize: Double, color: RGBA, x: Double, y: Double,
                rtf: Data? = nil, boxWidth: Double? = nil, alignment: Int? = nil, lineSpacing: Double? = nil) {
        self.string = string; self.fontName = fontName; self.fontSize = fontSize
        self.color = color; self.x = x; self.y = y
        self.rtf = rtf; self.boxWidth = boxWidth; self.alignment = alignment; self.lineSpacing = lineSpacing
    }
}

/// The whole of a layer's content when part of it has been moved off the canvas.
public struct OffCanvasContent: Equatable {
    public var bitmap: Bitmap
    public var x: Int
    public var y: Int
}

/// A layer's pixels: canvas-sized while they are being edited, or cropped to their content
/// ("packed") to save memory. A layer holding a small object on a large canvas then costs
/// only the object's area.
struct PixelStore: Equatable {
    /// Canvas-sized when `frame` is nil, otherwise the size of `frame`.
    var bitmap: Bitmap
    /// Where `bitmap` sits on the canvas when packed.
    var frame: IntRect?
    var canvasWidth: Int
    var canvasHeight: Int
    /// Set once packing was found not worthwhile, so unchanged pixels are not scanned again.
    var packAttempted = false

    init(full: Bitmap) {
        bitmap = full
        canvasWidth = full.width
        canvasHeight = full.height
    }

    init(cropped: Bitmap, frame: IntRect, canvasWidth: Int, canvasHeight: Int) {
        precondition(cropped.width == frame.width && cropped.height == frame.height, "packed pixels do not match their frame")
        bitmap = cropped
        self.frame = frame
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
    }

    /// Equal when they show the same pixels, however they are stored.
    static func == (a: PixelStore, b: PixelStore) -> Bool {
        guard a.canvasWidth == b.canvasWidth, a.canvasHeight == b.canvasHeight else { return false }
        if a.frame == b.frame { return a.bitmap == b.bitmap }
        return a.full == b.full
    }

    /// The canvas-sized pixels.
    var full: Bitmap {
        guard let f = frame else { return bitmap }
        var out = Bitmap(width: canvasWidth, height: canvasHeight)
        let area = f.intersection(IntRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
        if area.isEmpty { return out }
        let cw = canvasWidth, fw = f.width
        out.data.withUnsafeMutableBufferPointer { o in
            bitmap.data.withUnsafeBufferPointer { s in
                for y in area.y..<area.maxY {
                    let si = ((y - f.y) * fw + (area.x - f.x)) * 4
                    let di = (y * cw + area.x) * 4
                    for k in 0..<(area.width * 4) { o[di + k] = s[si + k] }
                }
            }
        }
        return out
    }

    mutating func unpack() {
        if frame != nil {
            bitmap = full
            frame = nil
        }
        packAttempted = false
    }

    /// Crops the storage to the non-transparent content when that frees at least half of it.
    mutating func pack() {
        guard frame == nil, !packAttempted else { return }
        packAttempted = true
        let box = bitmap.contentBounds() ?? IntRect.zero
        guard box.width * box.height * 2 <= canvasWidth * canvasHeight else { return }
        bitmap = bitmap.cropped(to: box)
        frame = box
    }

    /// The pixels inside `area` (canvas coordinates) as a bitmap of that size.
    func cropped(to area: IntRect) -> Bitmap {
        guard let f = frame else { return bitmap.cropped(to: area) }
        return bitmap.cropped(to: IntRect(x: area.x - f.x, y: area.y - f.y, width: area.width, height: area.height))
    }

    var contentBounds: IntRect? {
        guard let f = frame else { return bitmap.contentBounds() }
        guard let b = bitmap.contentBounds() else { return nil }
        return IntRect(x: b.x + f.x, y: b.y + f.y, width: b.width, height: b.height)
    }
}

public struct Layer: Equatable {
    public var name: String
    private var store: PixelStore
    /// Canvas-sized pixels. Editing them rasterises text, shapes and placed images, and discards
    /// any off-canvas remainder.
    public var bitmap: Bitmap {
        get { store.full }
        // Modified in place: an observer here would copy the whole bitmap on every brush update.
        _modify {
            store.unpack()
            yield &store.bitmap
            contentEdited()
        }
        set {
            store = PixelStore(full: newValue)
            contentEdited()
        }
    }

    /// True when the pixels are stored cropped to their content.
    public var isPacked: Bool { store.frame != nil }
    /// Stores the pixels cropped to their content if that saves memory. Editing unpacks them again.
    public mutating func pack() { store.pack() }
    /// Bytes of pixel data this layer holds.
    public var storedPixelBytes: Int { store.bitmap.data.count }
    /// Bounds of the non-transparent pixels, without unpacking.
    public var pixelBounds: IntRect? { store.contentBounds }
    public var canvasWidth: Int { store.canvasWidth }
    public var canvasHeight: Int { store.canvasHeight }

    /// A small point-sampled preview of the layer, made without unpacking it.
    public func thumbnail(maxSide: Int) -> Bitmap {
        let cw = store.canvasWidth, ch = store.canvasHeight
        guard cw > 0, ch > 0, maxSide > 0 else { return Bitmap(width: 1, height: 1) }
        let scale = min(1, Double(maxSide) / Double(max(cw, ch)))
        let tw = max(1, Int((Double(cw) * scale).rounded())), th = max(1, Int((Double(ch) * scale).rounded()))
        var out = Bitmap(width: tw, height: th)
        let fx = store.frame?.x ?? 0, fy = store.frame?.y ?? 0
        let sw = store.bitmap.width, sh = store.bitmap.height
        for ty in 0..<th {
            let ly = min(ch - 1, Int((Double(ty) + 0.5) * Double(ch) / Double(th))) - fy
            if ly < 0 || ly >= sh { continue }
            for tx in 0..<tw {
                let lx = min(cw - 1, Int((Double(tx) + 0.5) * Double(cw) / Double(tw))) - fx
                if lx < 0 || lx >= sw { continue }
                let si = (ly * sw + lx) * 4, di = (ty * tw + tx) * 4
                for k in 0..<4 { out.data[di + k] = store.bitmap.data[si + k] }
            }
        }
        return out
    }

    var stored: PixelStore { store }
    /// The pixels inside `area` of the canvas, without unpacking.
    public func croppedPixels(to area: IntRect) -> Bitmap { store.cropped(to: area) }
    /// Replaces the pixel storage without rasterising text, shapes or placed images.
    mutating func setStore(_ newStore: PixelStore) { store = newStore }

    private mutating func contentEdited() {
        if offCanvas != nil { offCanvas = nil }
        if text != nil { text = nil }
        if shape != nil { shape = nil }
        if smart != nil { smart = nil }
    }

    /// Unique within a document (assigned by the document).
    public internal(set) var id: Int = 0
    /// The group this layer belongs to. A group's members sit directly below its header layer.
    public internal(set) var parentID: Int?
    /// A group header: has no pixels of its own; its opacity, blend mode, mask and visibility apply to its members.
    public internal(set) var isGroup: Bool = false
    public var collapsed: Bool = false
    /// Vector outline this layer is drawn from, so it stays sharp when transformed.
    public internal(set) var shape: ShapeContent?
    /// Original pixels of a placed image, so repeated transforms do not degrade it.
    public internal(set) var smart: SmartContent?
    public var opacity: Double = 1
    public var blendMode: BlendMode = .normal
    public var visible: Bool = true
    public var locked: Bool = false
    /// Optional layer mask: 255 shows the layer, 0 hides it.
    public var mask: Mask?
    public var maskEnabled: Bool = true
    /// When set this is an adjustment layer: it recolours everything below and has no pixels of its own.
    public var adjustment: Adjustment?
    public var style = LayerStyle()
    public var text: TextContent?
    /// Pixels the move tool pushed past the canvas edge; kept until the layer is edited.
    public internal(set) var offCanvas: OffCanvasContent?

    /// Clipped to the layer below: shows only where that layer has pixels.
    public var clipped: Bool = false

    public init(name: String, bitmap: Bitmap) {
        self.name = name
        self.store = PixelStore(full: bitmap)
    }

    init(name: String, store: PixelStore) {
        self.name = name
        self.store = store
    }

    public var isAdjustment: Bool { adjustment != nil }
    var activeMask: Mask? { maskEnabled ? mask : nil }

    /// Moves the layer content by (dx, dy) onto a canvas of the given size (default: unchanged).
    /// Pixels pushed past the edge are remembered and come back if the layer is moved again.
    public func repositioned(dx: Int, dy: Int, canvasWidth: Int? = nil, canvasHeight: Int? = nil) -> Layer {
        let w = canvasWidth ?? bitmap.width, h = canvasHeight ?? bitmap.height
        if dx == 0 && dy == 0 && w == bitmap.width && h == bitmap.height { return self }
        var source: OffCanvasContent
        if let existing = offCanvas {
            source = existing
        } else if let box = bitmap.contentBounds() {
            source = OffCanvasContent(bitmap: bitmap.cropped(to: box), x: box.x, y: box.y)
        } else {
            source = OffCanvasContent(bitmap: Bitmap(width: 0, height: 0), x: 0, y: 0)
        }
        source.x += dx
        source.y += dy
        var out = self
        let savedText = text
        out.bitmap = source.bitmap.cropped(to: IntRect(x: -source.x, y: -source.y, width: w, height: h))
        let extent = IntRect(x: source.x, y: source.y, width: source.bitmap.width, height: source.bitmap.height)
        if !extent.isEmpty && extent.intersection(IntRect(x: 0, y: 0, width: w, height: h)) != extent {
            out.offCanvas = source
        }
        if var t = savedText {
            t.x += Double(dx); t.y += Double(dy)
            out.text = t
        }
        let move = Affine.translation(Double(dx), Double(dy))
        if let sh = shape { out.shape = sh.transformed(by: move) }
        if var sm = smart {
            sm.transform = sm.transform.concatenating(move)
            out.smart = sm
        }
        if let m = mask {
            // Newly exposed mask area takes the mask's corner value, so a "reveal all" mask stays one.
            let fill = m[0, 0]
            if w == m.width && h == m.height {
                out.mask = m.translated(dx: dx, dy: dy, fill: fill)
            } else {
                var grown = Mask(width: w, height: h, fill: fill)
                for y in 0..<h {
                    let sy = y - dy
                    if sy < 0 || sy >= m.height { continue }
                    for x in 0..<w {
                        let sx = x - dx
                        if sx >= 0 && sx < m.width { grown.data[y * w + x] = m.data[sy * m.width + sx] }
                    }
                }
                out.mask = grown
            }
        }
        return out
    }
}
