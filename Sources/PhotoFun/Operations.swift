import Foundation
import PhotoFunCore

/// A pixel operation on the active layer, optionally with slider parameters and live preview.
struct LayerOperation {
    let name: String
    var params: [SliderParam] = []
    let apply: (inout Bitmap, [Double]) -> Void

    var menuTitle: String { params.isEmpty ? name : name + "…" }
}

enum Operations {
    static let adjustments: [LayerOperation] = [
        LayerOperation(name: "Brightness/Contrast", params: [
            SliderParam(name: "Brightness", min: -100, max: 100, value: 0),
            SliderParam(name: "Contrast", min: -100, max: 100, value: 0),
        ]) { $0.adjustBrightnessContrast(brightness: $1[0], contrast: $1[1]) },
        LayerOperation(name: "Levels", params: [
            SliderParam(name: "Black Point", min: 0, max: 254, value: 0),
            SliderParam(name: "White Point", min: 1, max: 255, value: 255),
            SliderParam(name: "Gamma", min: 0.1, max: 5, value: 1),
        ]) { $0.adjustLevels(black: $1[0], white: $1[1], gamma: $1[2]) },
        LayerOperation(name: "Hue/Saturation", params: [
            SliderParam(name: "Hue", min: -180, max: 180, value: 0),
            SliderParam(name: "Saturation", min: -100, max: 100, value: 0),
            SliderParam(name: "Lightness", min: -100, max: 100, value: 0),
        ]) { $0.adjustHueSaturation(hue: $1[0], saturation: $1[1], lightness: $1[2]) },
        LayerOperation(name: "Color Balance", params: [
            SliderParam(name: "Red", min: -100, max: 100, value: 0),
            SliderParam(name: "Green", min: -100, max: 100, value: 0),
            SliderParam(name: "Blue", min: -100, max: 100, value: 0),
        ]) { $0.adjustColorBalance(red: $1[0], green: $1[1], blue: $1[2]) },
        LayerOperation(name: "Threshold", params: [
            SliderParam(name: "Level", min: 1, max: 255, value: 128),
        ]) { $0.threshold(level: $1[0]) },
        LayerOperation(name: "Posterize", params: [
            SliderParam(name: "Levels", min: 2, max: 32, value: 4, integer: true),
        ]) { $0.posterize(levels: Int($1[0])) },
        LayerOperation(name: "Invert") { bitmap, _ in bitmap.invert() },
        LayerOperation(name: "Desaturate") { bitmap, _ in bitmap.desaturate() },
    ]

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
