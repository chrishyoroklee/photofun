import AppKit
import PhotoFunCore

/// Foreground and background colours as two overlapping squares, with small controls to swap
/// them and to reset them to black and white. Clicking a square opens the colour picker.
final class ColorSwatchesView: NSView {
    var foreground = RGBA.black { didSet { needsDisplay = true } }
    var background = RGBA.white { didSet { needsDisplay = true } }
    /// Called with true for the background square, false for the foreground one.
    var onPick: ((Bool) -> Void)?
    var onSwap: (() -> Void)?
    var onReset: (() -> Void)?

    static let side: CGFloat = 66
    let foregroundRect = NSRect(x: 4, y: 4, width: 36, height: 36)
    let backgroundRect = NSRect(x: 24, y: 24, width: 36, height: 36)
    let swapRect = NSRect(x: 44, y: 2, width: 18, height: 18)
    let resetRect = NSRect(x: 2, y: 44, width: 18, height: 18)

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: ColorSwatchesView.side, height: ColorSwatchesView.side) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Click a square to choose the foreground or background colour. "
            + "The arrows swap them (X); the small squares reset to black and white (D)."
        setAccessibilityLabel("Foreground and background colours")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func drawSquare(_ rect: NSRect, _ color: RGBA) {
        color.nsColor.setFill()
        rect.fill()
        NSColor.white.setStroke()
        let inner = NSBezierPath(rect: rect.insetBy(dx: 1.5, dy: 1.5))
        inner.lineWidth = 1
        inner.stroke()
        NSColor(white: 0.1, alpha: 1).setStroke()
        let outer = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        outer.lineWidth = 1
        outer.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        drawSquare(backgroundRect, background)
        drawSquare(foregroundRect, foreground)

        // Reset: a small black square over a small white one.
        drawSquare(NSRect(x: resetRect.minX + 6, y: resetRect.minY + 6, width: 10, height: 10), .white)
        drawSquare(NSRect(x: resetRect.minX + 1, y: resetRect.minY + 1, width: 10, height: 10), .black)

        // Swap: a double-headed arrow.
        let symbol = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Swap colours")
        if let symbol = symbol {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            let image = symbol.withSymbolConfiguration(config) ?? symbol
            let tinted = NSImage(size: image.size, flipped: false) { rect in
                image.draw(in: rect)
                NSColor.labelColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let size = tinted.size
            tinted.draw(in: NSRect(x: swapRect.midX - size.width / 2, y: swapRect.midY - size.height / 2,
                                   width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let text = NSAttributedString(string: "⇄", attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                    .foregroundColor: NSColor.labelColor])
            text.draw(at: NSPoint(x: swapRect.minX + 2, y: swapRect.minY))
        }
    }

    /// What a click at `point` does; also used by the self-test.
    func click(at point: NSPoint) {
        if foregroundRect.contains(point) {
            onPick?(false)
        } else if backgroundRect.contains(point) {
            onPick?(true)
        } else if swapRect.contains(point) {
            onSwap?()
        } else if resetRect.contains(point) {
            onReset?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        click(at: convert(event.locationInWindow, from: nil))
    }
}

/// The square of the colour picker: saturation runs left to right, brightness bottom to top.
private final class SaturationBrightnessView: NSView {
    var hue = 0.0 { didSet { needsDisplay = true } }
    var saturation = 0.0 { didSet { needsDisplay = true } }
    var brightness = 0.0 { didSet { needsDisplay = true } }
    var onChange: ((Double, Double) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        RGBA(hue: hue, saturation: 1, brightness: 1).nsColor.setFill()
        bounds.fill()
        NSGradient(starting: .white, ending: NSColor.white.withAlphaComponent(0))?.draw(in: bounds, angle: 0)
        NSGradient(starting: .black, ending: NSColor.black.withAlphaComponent(0))?.draw(in: bounds, angle: 90)
        NSColor(white: 0.1, alpha: 1).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()

        let c = NSPoint(x: CGFloat(saturation) * bounds.width, y: CGFloat(brightness) * bounds.height)
        let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
        ring.lineWidth = 2
        NSColor.black.setStroke()
        ring.stroke()
        let inner = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
        inner.lineWidth = 1
        NSColor.white.setStroke()
        inner.stroke()
    }

    private func track(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onChange?(Double(min(1, max(0, p.x / bounds.width))), Double(min(1, max(0, p.y / bounds.height))))
    }

    override func mouseDown(with event: NSEvent) { track(event) }
    override func mouseDragged(with event: NSEvent) { track(event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The vertical hue strip of the colour picker (red at the bottom, around the wheel to red at the top).
private final class HueStripView: NSView {
    var hue = 0.0 { didSet { needsDisplay = true } }
    var onChange: ((Double) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let strip = bounds.insetBy(dx: 5, dy: 0)
        let colors = (0...6).map { RGBA(hue: Double($0) / 6, saturation: 1, brightness: 1).nsColor }
        NSGradient(colors: colors)?.draw(in: strip, angle: 90)
        NSColor(white: 0.1, alpha: 1).setStroke()
        NSBezierPath(rect: strip.insetBy(dx: 0.5, dy: 0.5)).stroke()

        // Pointers on both sides of the strip.
        let y = CGFloat(hue) * bounds.height
        NSColor.labelColor.setFill()
        for (x, direction) in [(bounds.minX, CGFloat(1)), (bounds.maxX, CGFloat(-1))] {
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: x, y: y - 4))
            arrow.line(to: NSPoint(x: x + 5 * direction, y: y))
            arrow.line(to: NSPoint(x: x, y: y + 4))
            arrow.close()
            arrow.fill()
        }
    }

    private func track(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Stop just short of 1 so the top of the strip does not wrap round to the bottom.
        onChange?(Double(min(0.9999, max(0, p.y / bounds.height))))
    }

    override func mouseDown(with event: NSEvent) { track(event) }
    override func mouseDragged(with event: NSEvent) { track(event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the colour being chosen above the one the dialog started with.
private final class ColorComparisonView: NSView {
    var new = RGBA.black { didSet { needsDisplay = true } }
    var current = RGBA.black
    var onRevert: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let half = bounds.height / 2
        new.nsColor.setFill()
        NSRect(x: 0, y: half, width: bounds.width, height: half).fill()
        current.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: half).fill()
        NSColor(white: 0.1, alpha: 1).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }

    // Clicking the lower half goes back to the starting colour.
    override func mouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).y < bounds.height / 2 { onRevert?() }
    }
}

/// Colour picker: a saturation/brightness square, a hue strip, and H S B, R G B and hex fields
/// that all stay in step.
final class ColorPickerDialog: NSObject, NSTextFieldDelegate {
    enum Field: Int, CaseIterable { case hue, saturation, brightness, red, green, blue, hex }

    let original: RGBA
    /// The colour currently chosen (always opaque).
    private(set) var color: RGBA
    // Hue and saturation are kept separately so they survive passing through grey or black.
    private var hue: Double
    private var saturation: Double
    private var brightness: Double

    private let square = SaturationBrightnessView()
    private let strip = HueStripView()
    private let comparison = ColorComparisonView()
    private var fields = [Field: NSTextField]()
    private(set) lazy var view: NSView = makeView()

    init(initial: RGBA) {
        var opaque = initial
        opaque.a = 255
        original = opaque
        color = opaque
        let v = opaque.hsb
        hue = v.h; saturation = v.s; brightness = v.b
        super.init()
    }

    // MARK: Changing the colour

    func setColor(_ new: RGBA, except: Field? = nil) {
        var opaque = new
        opaque.a = 255
        color = opaque
        let v = opaque.hsb
        brightness = v.b
        if v.b > 0 {
            saturation = v.s
            if v.s > 0 { hue = v.h }
        }
        refresh(except: except)
    }

    func setHSB(hue h: Double, saturation s: Double, brightness b: Double, except: Field? = nil) {
        hue = min(0.9999, max(0, h))
        saturation = min(1, max(0, s))
        brightness = min(1, max(0, b))
        color = RGBA(hue: hue, saturation: saturation, brightness: brightness)
        refresh(except: except)
    }

    /// Applies a typed hex code; false if it is not one.
    @discardableResult
    func setHex(_ text: String, except: Field? = nil) -> Bool {
        guard let parsed = RGBA(hex: text) else { return false }
        setColor(parsed, except: except)
        return true
    }

    /// The text a field shows for the current colour.
    func text(for field: Field) -> String {
        switch field {
        case .hue: return String(Int((hue * 360).rounded()) % 360)
        case .saturation: return String(Int((saturation * 100).rounded()))
        case .brightness: return String(Int((brightness * 100).rounded()))
        case .red: return String(color.r)
        case .green: return String(color.g)
        case .blue: return String(color.b)
        case .hex: return color.hex
        }
    }

    /// Applies what was typed into a field; false if it is not a usable value.
    @discardableResult
    func apply(_ text: String, to field: Field, keepingFieldText: Bool = false) -> Bool {
        let except: Field? = keepingFieldText ? field : nil
        if field == .hex { return setHex(text, except: except) }
        guard let number = Double(text.trimmingCharacters(in: .whitespaces)), number >= 0 else { return false }
        switch field {
        case .hue:
            guard number <= 360 else { return false }
            setHSB(hue: number / 360, saturation: saturation, brightness: brightness, except: except)
        case .saturation:
            guard number <= 100 else { return false }
            setHSB(hue: hue, saturation: number / 100, brightness: brightness, except: except)
        case .brightness:
            guard number <= 100 else { return false }
            setHSB(hue: hue, saturation: saturation, brightness: number / 100, except: except)
        case .red, .green, .blue:
            guard number <= 255 else { return false }
            var c = color
            let byte = UInt8(number.rounded())
            if field == .red { c.r = byte } else if field == .green { c.g = byte } else { c.b = byte }
            setColor(c, except: except)
        case .hex:
            break
        }
        return true
    }

    private func refresh(except: Field? = nil) {
        square.hue = hue
        square.saturation = saturation
        square.brightness = brightness
        strip.hue = hue
        comparison.new = color
        for (field, control) in fields where field != except {
            control.stringValue = text(for: field)
        }
    }

    // MARK: Text fields

    func controlTextDidChange(_ note: Notification) {
        guard let control = note.object as? NSTextField, let field = Field(rawValue: control.tag) else { return }
        // Follow the typing where it already makes sense, without rewriting the field under the cursor.
        apply(control.stringValue, to: field, keepingFieldText: true)
    }

    func controlTextDidEndEditing(_ note: Notification) {
        guard let control = note.object as? NSTextField, let field = Field(rawValue: control.tag) else { return }
        if !apply(control.stringValue, to: field) { control.stringValue = text(for: field) }
    }

    // MARK: Layout

    private func makeView() -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 250))
        square.frame = NSRect(x: 0, y: 0, width: 250, height: 250)
        strip.frame = NSRect(x: 262, y: 0, width: 30, height: 250)
        square.onChange = { [weak self] s, b in
            guard let self = self else { return }
            self.setHSB(hue: self.hue, saturation: s, brightness: b)
        }
        strip.onChange = { [weak self] h in
            guard let self = self else { return }
            self.setHSB(hue: h, saturation: self.saturation, brightness: self.brightness)
        }
        container.addSubview(square)
        container.addSubview(strip)

        let column: CGFloat = 310
        func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment = .left) {
            let l = makeLabel(text)
            l.alignment = alignment
            l.frame = NSRect(x: x, y: y, width: width, height: 17)
            container.addSubview(l)
        }
        label("new", x: column + 76, y: 228, width: 50)
        label("current", x: column + 76, y: 200, width: 50)
        comparison.frame = NSRect(x: column, y: 192, width: 70, height: 58)
        comparison.current = original
        comparison.toolTip = "Click the lower half to go back to the current colour"
        comparison.onRevert = { [weak self] in
            guard let self = self else { return }
            self.setColor(self.original)
        }
        container.addSubview(comparison)

        func field(_ kind: Field, title: String, suffix: String, y: CGFloat, width: CGFloat = 52) {
            label(title, x: column, y: y + 2, width: 16)
            let f = NSTextField(string: "")
            f.frame = NSRect(x: column + 18, y: y, width: width, height: 22)
            f.tag = kind.rawValue
            f.delegate = self
            f.alignment = kind == .hex ? .left : .right
            f.setAccessibilityLabel(title)
            container.addSubview(f)
            fields[kind] = f
            if !suffix.isEmpty { label(suffix, x: column + 22 + width, y: y + 2, width: 20) }
        }
        field(.hue, title: "H", suffix: "°", y: 158)
        field(.saturation, title: "S", suffix: "%", y: 132)
        field(.brightness, title: "B", suffix: "%", y: 106)
        field(.red, title: "R", suffix: "", y: 72)
        field(.green, title: "G", suffix: "", y: 46)
        field(.blue, title: "B", suffix: "", y: 20)
        field(.hex, title: "#", suffix: "", y: -8, width: 78)
        fields[.hex]?.toolTip = "Hex code, for example FF8800"
        fields[.hex]?.font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        // Tab moves down the column.
        let order: [Field] = [.hue, .saturation, .brightness, .red, .green, .blue, .hex]
        for (a, b) in zip(order, Array(order.dropFirst()) + [Field.hue]) { fields[a]?.nextKeyView = fields[b] }

        // The hex field sits a little below the square, so make room for it.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 262))
        container.frame.origin.y = 12
        host.addSubview(container)
        refresh()
        return host
    }

    /// Runs the dialog; nil if cancelled.
    func run(title: String) -> RGBA? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = view
        alert.window.initialFirstResponder = fields[.hex]
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        // Pick up a value typed just before pressing Return.
        if let editor = alert.window.firstResponder as? NSTextView, let control = editor.delegate as? NSTextField,
           let field = Field(rawValue: control.tag), fields[field] === control {
            apply(control.stringValue, to: field)
        }
        return color
    }
}
