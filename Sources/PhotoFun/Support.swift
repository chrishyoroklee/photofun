import AppKit
import PhotoFunCore

// MARK: Closure-based controls

final class ClosureSlider: NSSlider {
    var onChange: ((Double) -> Void)?

    convenience init(min: Double, max: Double, value: Double, onChange: @escaping (Double) -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 120, height: 20))
        minValue = min
        maxValue = max
        doubleValue = value
        isContinuous = true
        controlSize = .small
        self.onChange = onChange
        target = self
        action = #selector(valueChanged)
    }

    @objc private func valueChanged() { onChange?(doubleValue) }
}

final class ClosureButton: NSButton {
    var onClick: (() -> Void)?

    convenience init(title: String, onClick: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .small
        font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        self.onClick = onClick
        target = self
        action = #selector(buttonClicked)
    }

    convenience init(checkboxTitle: String, checked: Bool, onClick: @escaping () -> Void) {
        self.init(frame: .zero)
        setButtonType(.switch)
        title = checkboxTitle
        controlSize = .small
        font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        state = checked ? .on : .off
        self.onClick = onClick
        target = self
        action = #selector(buttonClicked)
    }

    @objc private func buttonClicked() { onClick?() }
}

final class ClosurePopUp: NSPopUpButton {
    var onSelect: ((Int) -> Void)?

    convenience init(items: [String], selected: Int, onSelect: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        controlSize = .small
        font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        addItems(withTitles: items)
        if selected >= 0 && selected < items.count { selectItem(at: selected) }
        self.onSelect = onSelect
        target = self
        action = #selector(selectionChanged)
    }

    @objc private func selectionChanged() { onSelect?(indexOfSelectedItem) }
}

func makeLabel(_ text: String, size: CGFloat = NSFont.smallSystemFontSize, color: NSColor = .labelColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = NSFont.systemFont(ofSize: size)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    return label
}

// MARK: Colour conversion

extension RGBA {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }

    init(nsColor: NSColor) {
        let c = nsColor.usingColorSpace(.sRGB) ?? NSColor.black
        func byte(_ v: CGFloat) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        self.init(r: byte(c.redComponent), g: byte(c.greenComponent), b: byte(c.blueComponent), a: byte(c.alphaComponent))
    }
}

extension IntRect {
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

// MARK: Simple modal prompts

enum Prompt {
    /// Shows labelled text fields; returns the entered strings, or nil if cancelled.
    static func fields(title: String, message: String = "", fields: [(label: String, value: String)],
                       accessory extra: NSView? = nil, okTitle: String = "OK") -> [String]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: okTitle)
        alert.addButton(withTitle: "Cancel")

        let rowHeight: CGFloat = 28
        let extraHeight = extra.map { $0.frame.height + 8 } ?? 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: CGFloat(fields.count) * rowHeight + extraHeight))
        var inputs = [NSTextField]()
        for (i, field) in fields.enumerated() {
            let y = container.frame.height - CGFloat(i + 1) * rowHeight + 3
            let label = makeLabel(field.label, size: NSFont.systemFontSize)
            label.alignment = .right
            label.frame = NSRect(x: 0, y: y, width: 110, height: 20)
            let input = NSTextField(string: field.value)
            input.frame = NSRect(x: 118, y: y - 2, width: 180, height: 22)
            container.addSubview(label)
            container.addSubview(input)
            inputs.append(input)
        }
        for i in 0..<inputs.count { inputs[i].nextKeyView = inputs[(i + 1) % inputs.count] }
        if let extra = extra {
            extra.setFrameOrigin(NSPoint(x: 0, y: 0))
            container.addSubview(extra)
        }
        alert.accessoryView = container
        alert.window.initialFirstResponder = inputs.first
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return inputs.map { $0.stringValue }
    }

    static func message(_ title: String, _ text: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

struct SliderParam {
    var name: String
    var min: Double
    var max: Double
    var value: Double
    var integer: Bool = false
}

/// Modal dialog with sliders and a live-preview callback.
final class SliderDialog: NSObject {
    private var params: [SliderParam]
    private var valueLabels = [NSTextField]()
    private var sliders = [ClosureSlider]()
    private let onChange: ([Double]) -> Void
    private var pending: DispatchWorkItem?

    init(params: [SliderParam], onChange: @escaping ([Double]) -> Void) {
        self.params = params
        self.onChange = onChange
    }

    var values: [Double] { params.map { $0.integer ? $0.value.rounded() : $0.value } }

    private func format(_ p: SliderParam) -> String {
        p.integer || abs(p.max - p.min) >= 50 ? String(Int(p.value.rounded())) : String(format: "%.2f", p.value)
    }

    /// Returns the chosen values, or nil if cancelled.
    func run(title: String) -> [Double]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let rowHeight: CGFloat = 30
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: CGFloat(params.count) * rowHeight))
        for (i, p) in params.enumerated() {
            let y = container.frame.height - CGFloat(i + 1) * rowHeight + 5
            let label = makeLabel(p.name, size: NSFont.systemFontSize)
            label.alignment = .right
            label.frame = NSRect(x: 0, y: y, width: 100, height: 20)
            let valueLabel = makeLabel(format(p), size: NSFont.systemFontSize)
            valueLabel.frame = NSRect(x: 312, y: y, width: 48, height: 20)
            let slider = ClosureSlider(min: p.min, max: p.max, value: p.value) { [weak self] v in
                self?.sliderChanged(index: i, value: v)
            }
            slider.controlSize = .regular
            slider.frame = NSRect(x: 108, y: y, width: 196, height: 20)
            container.addSubview(label)
            container.addSubview(slider)
            container.addSubview(valueLabel)
            valueLabels.append(valueLabel)
            sliders.append(slider)
        }
        alert.accessoryView = container
        onChange(values)
        let response = alert.runModal()
        pending?.cancel()
        return response == .alertFirstButtonReturn ? values : nil
    }

    private func sliderChanged(index: Int, value: Double) {
        params[index].value = value
        valueLabels[index].stringValue = format(params[index])
        // Coalesce rapid slider movement so heavy filters stay responsive.
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.onChange(self.values)
        }
        pending = item
        RunLoop.main.perform(inModes: [.modalPanel, .default, .eventTracking]) {
            if !item.isCancelled { item.perform() }
        }
    }
}

final class ClosureColorWell: NSColorWell {
    var onChange: ((NSColor) -> Void)?

    convenience init(color: NSColor, onChange: @escaping (NSColor) -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 44, height: 22))
        self.color = color
        self.onChange = onChange
        target = self
        action = #selector(colorChanged)
    }

    @objc private func colorChanged() { onChange?(color) }

    // Opens the app's own colour picker (with hex, RGB and HSB fields) rather than the system panel.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let picked = ColorPickerDialog(initial: RGBA(nsColor: color)).run(title: "Choose a Colour") {
            color = picked.nsColor
            onChange?(color)
        }
    }
}

/// Layer effects editor with live preview: drop shadow, stroke and colour overlay.
final class LayerStyleDialog: NSObject {
    private var shadow: DropShadow
    private var stroke: StrokeStyle
    private var overlay: ColorOverlay
    private var shadowOn: Bool
    private var strokeOn: Bool
    private var overlayOn: Bool
    private let onChange: (LayerStyle) -> Void

    init(style: LayerStyle, defaultColor: RGBA, onChange: @escaping (LayerStyle) -> Void) {
        shadowOn = style.dropShadow != nil
        strokeOn = style.stroke != nil
        overlayOn = style.colorOverlay != nil
        shadow = style.dropShadow ?? DropShadow()
        var newStroke = StrokeStyle()
        newStroke.color = defaultColor
        stroke = style.stroke ?? newStroke
        var newOverlay = ColorOverlay()
        newOverlay.color = defaultColor
        overlay = style.colorOverlay ?? newOverlay
        self.onChange = onChange
    }

    var style: LayerStyle {
        var s = LayerStyle()
        if shadowOn { s.dropShadow = shadow }
        if strokeOn { s.stroke = stroke }
        if overlayOn { s.colorOverlay = overlay }
        return s
    }

    private func changed() { onChange(style) }

    func makeView() -> NSView {
        let rowHeight: CGFloat = 26
        let rows = 10
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: CGFloat(rows) * rowHeight))
        var row = 0
        func y() -> CGFloat { view.frame.height - CGFloat(row + 1) * rowHeight + 3 }

        func header(_ title: String, on: Bool, color: RGBA, toggle: @escaping (Bool) -> Void, setColor: @escaping (RGBA) -> Void) {
            let box = ClosureButton(checkboxTitle: title, checked: on) {}
            box.onClick = { [unowned box, weak self] in
                toggle(box.state == .on)
                self?.changed()
            }
            box.controlSize = .regular
            box.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            box.frame = NSRect(x: 0, y: y(), width: 240, height: 20)
            let well = ClosureColorWell(color: color.nsColor) { [weak self] c in
                var picked = RGBA(nsColor: c)
                picked.a = 255
                setColor(picked)
                self?.changed()
            }
            well.frame = NSRect(x: 330, y: y() - 1, width: 44, height: 22)
            view.addSubview(box)
            view.addSubview(well)
            row += 1
        }

        func slider(_ title: String, min: Double, max: Double, value: Double, suffix: String = "", set: @escaping (Double) -> Void) {
            let label = makeLabel(title, size: NSFont.systemFontSize)
            label.alignment = .right
            label.frame = NSRect(x: 0, y: y(), width: 100, height: 20)
            let valueLabel = makeLabel("\(Int(value.rounded()))\(suffix)", size: NSFont.systemFontSize)
            valueLabel.frame = NSRect(x: 318, y: y(), width: 60, height: 20)
            let control = ClosureSlider(min: min, max: max, value: value) { [weak self] v in
                set(v)
                valueLabel.stringValue = "\(Int(v.rounded()))\(suffix)"
                self?.changed()
            }
            control.controlSize = .regular
            control.frame = NSRect(x: 108, y: y(), width: 200, height: 20)
            view.addSubview(label)
            view.addSubview(control)
            view.addSubview(valueLabel)
            row += 1
        }

        header("Drop Shadow", on: shadowOn, color: shadow.color, toggle: { [unowned self] in self.shadowOn = $0 },
               setColor: { [unowned self] in self.shadow.color = $0 })
        slider("Opacity", min: 0, max: 100, value: shadow.opacity * 100, suffix: "%") { [unowned self] in self.shadow.opacity = $0 / 100 }
        slider("Angle", min: -180, max: 180, value: shadow.angle, suffix: "°") { [unowned self] in self.shadow.angle = $0 }
        slider("Distance", min: 0, max: 100, value: shadow.distance, suffix: " px") { [unowned self] in self.shadow.distance = $0.rounded() }
        slider("Blur", min: 0, max: 50, value: shadow.blur, suffix: " px") { [unowned self] in self.shadow.blur = $0.rounded() }
        header("Stroke", on: strokeOn, color: stroke.color, toggle: { [unowned self] in self.strokeOn = $0 },
               setColor: { [unowned self] in self.stroke.color = $0 })
        slider("Size", min: 1, max: 50, value: stroke.size, suffix: " px") { [unowned self] in self.stroke.size = $0.rounded() }
        slider("Opacity", min: 0, max: 100, value: stroke.opacity * 100, suffix: "%") { [unowned self] in self.stroke.opacity = $0 / 100 }
        header("Color Overlay", on: overlayOn, color: overlay.color, toggle: { [unowned self] in self.overlayOn = $0 },
               setColor: { [unowned self] in self.overlay.color = $0 })
        slider("Opacity", min: 0, max: 100, value: overlay.opacity * 100, suffix: "%") { [unowned self] in self.overlay.opacity = $0 / 100 }
        return view
    }

    /// Returns the chosen style, or nil if cancelled.
    func run() -> LayerStyle? {
        let alert = NSAlert()
        alert.messageText = "Layer Style"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = makeView()
        let response = alert.runModal()
        NSColorPanel.shared.orderOut(nil)
        return response == .alertFirstButtonReturn ? style : nil
    }
}
