import Foundation
import PhotoFunCore

/// A pixel operation on the active layer, optionally with slider parameters and live preview.
struct LayerOperation {
    let name: String
    var params: [SliderParam] = []
    /// Set for colour adjustments, which can also be added as adjustment layers.
    var kind: Adjustment.Kind?
    let apply: (inout Bitmap, [Double]) -> Void

    var menuTitle: String { params.isEmpty && kind != .curves ? name : name + "…" }
}

enum Operations {
    static func params(for kind: Adjustment.Kind) -> [SliderParam] {
        switch kind {
        case .brightnessContrast:
            return [SliderParam(name: "Brightness", min: -100, max: 100, value: 0),
                    SliderParam(name: "Contrast", min: -100, max: 100, value: 0)]
        case .levels:
            return [SliderParam(name: "Black Point", min: 0, max: 254, value: 0),
                    SliderParam(name: "White Point", min: 1, max: 255, value: 255),
                    SliderParam(name: "Gamma", min: 0.1, max: 5, value: 1)]
        case .hueSaturation:
            return [SliderParam(name: "Hue", min: -180, max: 180, value: 0),
                    SliderParam(name: "Saturation", min: -100, max: 100, value: 0),
                    SliderParam(name: "Lightness", min: -100, max: 100, value: 0)]
        case .colorBalance:
            return [SliderParam(name: "Red", min: -100, max: 100, value: 0),
                    SliderParam(name: "Green", min: -100, max: 100, value: 0),
                    SliderParam(name: "Blue", min: -100, max: 100, value: 0)]
        case .threshold:
            return [SliderParam(name: "Level", min: 1, max: 255, value: 128)]
        case .posterize:
            return [SliderParam(name: "Levels", min: 2, max: 32, value: 4, integer: true)]
        case .invert, .desaturate, .curves:
            return []
        }
    }

    static let adjustments: [LayerOperation] = Adjustment.Kind.allCases.map { kind in
        LayerOperation(name: kind.displayName, params: params(for: kind), kind: kind) { bitmap, values in
            Adjustment(kind: kind, values: values).apply(to: &bitmap)
        }
    }

    static let filters: [LayerOperation] = [
        LayerOperation(name: "Gaussian Blur", params: [
            SliderParam(name: "Radius", min: 0.1, max: 40, value: 3),
        ]) { $0.gaussianBlur(radius: $1[0]) },
        LayerOperation(name: "Motion Blur", params: [
            SliderParam(name: "Distance", min: 1, max: 100, value: 12, integer: true),
            SliderParam(name: "Angle", min: -90, max: 90, value: 0),
        ]) { $0.motionBlur(distance: $1[0], angle: $1[1]) },
        LayerOperation(name: "Unsharp Mask", params: [
            SliderParam(name: "Amount", min: 0.1, max: 5, value: 1),
            SliderParam(name: "Radius", min: 0.1, max: 20, value: 2),
        ]) { $0.unsharpMask(amount: $1[0], radius: $1[1]) },
        LayerOperation(name: "Sharpen") { bitmap, _ in bitmap.sharpen() },
        LayerOperation(name: "Add Noise", params: [
            SliderParam(name: "Amount", min: 1, max: 100, value: 15),
            SliderParam(name: "Monochrome", min: 0, max: 1, value: 1, integer: true),
        ]) { $0.addNoise(amount: $1[0], monochrome: $1[1] >= 0.5) },
        LayerOperation(name: "Pixelate", params: [
            SliderParam(name: "Cell Size", min: 2, max: 64, value: 8, integer: true),
        ]) { $0.pixelate(cellSize: Int($1[0])) },
        LayerOperation(name: "Vignette", params: [
            SliderParam(name: "Amount", min: 1, max: 100, value: 50),
        ]) { $0.vignette(amount: $1[0]) },
        LayerOperation(name: "Emboss") { bitmap, _ in bitmap.emboss() },
        LayerOperation(name: "Find Edges") { bitmap, _ in bitmap.findEdges() },
        LayerOperation(name: "Sepia") { bitmap, _ in bitmap.sepia() },
    ]
}
