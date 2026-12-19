import XCTest
@testable import PhotoFunCore

final class LayerFeatureTests: XCTestCase {
    let red = RGBA(r: 255, g: 0, b: 0)
    let blue = RGBA(r: 0, g: 0, b: 255)

    func rect(_ w: Int, _ h: Int, _ x: Int, _ y: Int, _ rw: Int, _ rh: Int) -> Mask {
        Mask.rect(width: w, height: h, rect: IntRect(x: x, y: y, width: rw, height: rh))
    }

    // MARK: Layer masks

    func testLayerMaskHidesAndCanBeDisabled() {
        var doc = Document(width: 4, height: 1, background: .white)
        doc.addLayer(bitmap: Bitmap(width: 4, height: 1, fill: red))
        doc.layers[1].mask = rect(4, 1, 0, 0, 2, 1)
        var flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[0, 0], red)
        XCTAssertEqual(flat[3, 0], .white)
        doc.layers[1].maskEnabled = false
        XCTAssertEqual(doc.flattenedBitmap()[3, 0], red)
        doc.layers[1].maskEnabled = true
        doc.layers[1].mask?[3, 0] = 128
        flat = doc.flattenedBitmap()
        XCTAssertEqual(Int(flat[3, 0].g), 127, accuracy: 2, "grey mask values are partial opacity")
        XCTAssertEqual(doc.layers[1].bitmap[3, 0], red, "the mask never touches the pixels")
    }

    func testMaskWithBlendMode() {
        var doc = Document(width: 2, height: 1, background: RGBA(r: 128, g: 128, b: 128))
        doc.addLayer(bitmap: Bitmap(width: 2, height: 1, fill: RGBA(r: 128, g: 128, b: 128)))
        doc.layers[1].blendMode = .multiply
        doc.layers[1].mask = rect(2, 1, 0, 0, 1, 1)
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(Int(flat[0, 0].r), 64, accuracy: 1)
        XCTAssertEqual(flat[1, 0].r, 128)
    }

    func testMaskBitmapBridge() {
        var mask = Mask(width: 3, height: 1)
        mask.data = [0, 100, 255]
        XCTAssertEqual(Mask(bitmap: mask.bitmap), mask)
        var painted = mask.bitmap
        painted[0, 0] = .white
        painted[2, 0] = .clear
        mask.assign(from: painted, rect: IntRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(mask.data, [255, 100, 255], "only the given rect is updated")
        mask.assign(from: painted, rect: IntRect(x: 0, y: 0, width: 3, height: 1))
        XCTAssertEqual(mask.data, [255, 100, 0], "erased mask pixels hide")
    }

    func testModifyActiveMaskRespectsSelection() {
        var doc = Document(width: 4, height: 1, background: .white)
        doc.layers[0].mask = Mask(width: 4, height: 1, fill: 255)
        doc.selection = rect(4, 1, 0, 0, 2, 1)
        doc.modifyActiveMask { $0.fill(.black) }
        XCTAssertEqual(doc.layers[0].mask?.data, [0, 0, 255, 255])
        XCTAssertEqual(doc.flattenedBitmap()[0, 0].a, 0)
        XCTAssertEqual(doc.flattenedBitmap()[3, 0], .white)
    }

    func testMasksFollowCanvasGeometry() {
        var doc = Document(width: 4, height: 2, background: .white)
        doc.layers[0].mask = rect(4, 2, 0, 0, 1, 1)
        doc.rotate(quarterTurns: 1)
        XCTAssertEqual(doc.layers[0].mask?.width, 2)
        XCTAssertEqual(doc.layers[0].mask?[1, 0], 255)
        XCTAssertEqual(doc.layers[0].mask?.data.filter { $0 == 255 }.count, 1)
        doc.flipHorizontally()
        XCTAssertEqual(doc.layers[0].mask?[0, 0], 255)
        doc.resizeImage(width: 4, height: 8)
        XCTAssertEqual(doc.layers[0].mask?.width, 4)
        XCTAssertEqual(doc.layers[0].mask?[0, 0], 255)
        XCTAssertEqual(doc.layers[0].mask?[3, 7], 0)
        doc.crop(to: IntRect(x: 0, y: 0, width: 2, height: 2))
        XCTAssertEqual(doc.layers[0].mask?.height, 2)
    }

    // MARK: Adjustment layers

    func testAdjustmentLayerRecoloursBelowOnly() {
        var doc = Document(width: 2, height: 1, background: .white)
        doc.addAdjustmentLayer(Adjustment(kind: .invert))
        doc.addLayer()
        doc.layers[2].bitmap[1, 0] = red
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[0, 0], .black, "the background is inverted")
        XCTAssertEqual(flat[1, 0], red, "layers above the adjustment are untouched")
        XCTAssertEqual(doc.layers[0].bitmap[0, 0], .white, "nothing is baked into the pixels")
        doc.layers[1].visible = false
        XCTAssertEqual(doc.flattenedBitmap()[0, 0], .white)
    }

    func testAdjustmentLayerOpacityAndMask() {
        var doc = Document(width: 2, height: 1, background: .white)
        doc.addAdjustmentLayer(Adjustment(kind: .invert))
        doc.layers[1].opacity = 0.5
        XCTAssertEqual(Int(doc.flattenedBitmap()[0, 0].r), 127, accuracy: 2)
        doc.layers[1].opacity = 1
        doc.layers[1].mask = rect(2, 1, 0, 0, 1, 1)
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[0, 0], .black)
        XCTAssertEqual(flat[1, 0], .white)
    }

    func testAdjustmentKindsMatchDirectCalls() {
        let source = Bitmap(width: 1, height: 1, fill: RGBA(r: 180, g: 90, b: 40))
        let cases: [(Adjustment, (inout Bitmap) -> Void)] = [
            (Adjustment(kind: .brightnessContrast, values: [20, 30]), { $0.adjustBrightnessContrast(brightness: 20, contrast: 30) }),
            (Adjustment(kind: .levels, values: [10, 200, 1.5]), { $0.adjustLevels(black: 10, white: 200, gamma: 1.5) }),
            (Adjustment(kind: .hueSaturation, values: [40, -20, 10]), { $0.adjustHueSaturation(hue: 40, saturation: -20, lightness: 10) }),
            (Adjustment(kind: .colorBalance, values: [10, -10, 30]), { $0.adjustColorBalance(red: 10, green: -10, blue: 30) }),
            (Adjustment(kind: .threshold, values: [100]), { $0.threshold(level: 100) }),
            (Adjustment(kind: .posterize, values: [3]), { $0.posterize(levels: 3) }),
            (Adjustment(kind: .invert), { $0.invert() }),
            (Adjustment.curves(master: [CurvePoint(x: 0, y: 20), CurvePoint(x: 255, y: 230)]),
             { $0.adjustCurves(master: [CurvePoint(x: 0, y: 20), CurvePoint(x: 255, y: 230)]) }),
            (Adjustment(kind: .desaturate), { $0.desaturate() }),
        ]
        XCTAssertEqual(cases.count, Adjustment.Kind.allCases.count)
        for (adjustment, direct) in cases {
            var doc = Document(bitmap: source)
            doc.addAdjustmentLayer(adjustment)
            var expected = source
            direct(&expected)
            XCTAssertEqual(doc.flattenedBitmap(), expected, "\(adjustment.kind)")
            XCTAssertNotEqual(expected, source, "\(adjustment.kind) changes the test colour")
        }
    }

    func testAdjustmentLayerPartialCompositeMatchesFull() {
        var doc = Document(width: 12, height: 12, background: .white)
        doc.layers[0].bitmap.drawGradient(from: red, to: blue, x0: 0, y0: 0, x1: 12, y1: 12)
        doc.addAdjustmentLayer(Adjustment(kind: .hueSaturation, values: [90, 0, 0]))
        doc.layers[1].mask = Mask.ellipse(width: 12, height: 12, rect: IntRect(x: 2, y: 2, width: 8, height: 8))
        let full = doc.flattenedBitmap()
        var partial = full
        partial.fill(.black)
        let r = IntRect(x: 3, y: 4, width: 5, height: 6)
        doc.composite(into: &partial, rect: r)
        XCTAssertEqual(partial.cropped(to: r), full.cropped(to: r))
    }

    func testMergeDownBakesAdjustmentAndMask() {
        var doc = Document(width: 2, height: 1, background: .white)
        doc.addAdjustmentLayer(Adjustment(kind: .invert))
        doc.layers[1].mask = rect(2, 1, 0, 0, 1, 1)
        let before = doc.flattenedBitmap()
        XCTAssertTrue(doc.mergeDown(at: 1))
        XCTAssertEqual(doc.layers.count, 1)
        XCTAssertNil(doc.layers[0].adjustment)
        XCTAssertEqual(doc.layers[0].bitmap, before)

        var blocked = Document(width: 2, height: 1, background: .white)
        blocked.addAdjustmentLayer(Adjustment(kind: .invert))
        blocked.addLayer()
        XCTAssertFalse(blocked.mergeDown(at: 2), "nothing can be merged into an adjustment layer")
    }

    // MARK: Layer effects

    func shapeDocument() -> Document {
        var doc = Document(width: 60, height: 60, background: .white)
        doc.addLayer()
        doc.layers[1].bitmap.fill(red, mask: rect(60, 60, 20, 20, 20, 20))
        return doc
    }

    func testDropShadow() {
        var doc = shapeDocument()
        var shadow = DropShadow()
        shadow.angle = 0; shadow.distance = 10; shadow.blur = 0; shadow.opacity = 1
        doc.layers[1].style.dropShadow = shadow
        var flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[45, 30], .black, "hard shadow falls 10px to the right")
        XCTAssertEqual(flat[30, 30], red, "the layer covers its own shadow")
        XCTAssertEqual(flat[15, 30], .white)
        XCTAssertEqual(flat[51, 30], .white)

        shadow.blur = 4; shadow.opacity = 0.5; shadow.angle = 90
        doc.layers[1].style.dropShadow = shadow
        flat = doc.flattenedBitmap()
        XCTAssertEqual(Int(flat[30, 45].r), 141, accuracy: 8, "soft shadow at half opacity, 5px inside its edge")
        XCTAssertTrue(flat[30, 53].r > flat[30, 49].r, "blurred shadow fades out")
        XCTAssertEqual(flat[30, 12], .white)
        XCTAssertEqual(doc.layers[1].bitmap[45, 30].a, 0, "effects are not baked into the pixels")
    }

    func testStrokeEffect() {
        var doc = shapeDocument()
        var stroke = StrokeStyle()
        stroke.color = blue; stroke.size = 3
        doc.layers[1].style.stroke = stroke
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[18, 30], blue)
        XCTAssertEqual(flat[41, 30], blue)
        XCTAssertEqual(flat[30, 17], blue)
        XCTAssertEqual(flat[30, 30], red)
        XCTAssertEqual(flat[14, 30], .white)
        XCTAssertEqual(flat[16, 16], .white, "corners are rounded: 4·√2 px away is outside a 3px stroke")
        XCTAssertEqual(flat[18, 18], blue)
    }

    func testColorOverlayAndMaskedEffects() {
        var doc = shapeDocument()
        var overlay = ColorOverlay()
        overlay.color = blue
        doc.layers[1].style.colorOverlay = overlay
        XCTAssertEqual(doc.flattenedBitmap()[30, 30], blue)
        overlay.opacity = 0.5
        doc.layers[1].style.colorOverlay = overlay
        XCTAssertEqual(Int(doc.flattenedBitmap()[30, 30].r), 127, accuracy: 2)

        // Effects follow the masked shape, not the raw pixels.
        doc.layers[1].style = LayerStyle()
        var stroke = StrokeStyle()
        stroke.color = blue; stroke.size = 2
        doc.layers[1].style.stroke = stroke
        doc.layers[1].mask = rect(60, 60, 0, 0, 30, 60)
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[31, 30], blue, "stroke hugs the mask edge")
        XCTAssertEqual(flat[35, 30], .white, "masked-out pixels are gone")
    }

    func testStyledPartialCompositeMatchesFull() {
        var doc = shapeDocument()
        doc.layers[1].style.dropShadow = DropShadow()
        var stroke = StrokeStyle()
        stroke.color = blue
        doc.layers[1].style.stroke = stroke
        doc.layers[1].style.colorOverlay = ColorOverlay()
        doc.layers[1].opacity = 0.8
        let full = doc.flattenedBitmap()
        for r in [IntRect(x: 15, y: 15, width: 10, height: 10), IntRect(x: 36, y: 38, width: 20, height: 18),
                  IntRect(x: 0, y: 0, width: 60, height: 5), IntRect(x: 55, y: 30, width: 5, height: 30)] {
            var partial = Bitmap(width: 60, height: 60)
            doc.composite(into: &partial, rect: r)
            var worst = 0
            let a = partial.cropped(to: r), b = full.cropped(to: r)
            for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
            XCTAssertTrue(worst <= 1, "region \(r) differs by \(worst)")
        }
        XCTAssertEqual(doc.affectedRect(forChange: IntRect(x: 30, y: 30, width: 1, height: 1), inLayer: 1).width,
                       1 + 2 * doc.layers[1].style.margin)
    }

    func testRasterizeLayerKeepsAppearance() {
        var doc = shapeDocument()
        doc.layers[1].style.dropShadow = DropShadow()
        doc.layers[1].mask = rect(60, 60, 0, 0, 35, 60)
        let before = doc.flattenedBitmap()
        doc.rasterizeLayer(at: 1)
        XCTAssertTrue(doc.layers[1].style.isEmpty)
        XCTAssertNil(doc.layers[1].mask)
        XCTAssertEqual(doc.flattenedBitmap(), before)
    }

    func testDistanceTransform() {
        var inside = [Bool](repeating: false, count: 25)
        inside[12] = true  // centre of a 5×5 grid
        let d = distanceTransform(inside, width: 5, height: 5)
        XCTAssertEqual(d[12], 0)
        XCTAssertEqual(d[13], 1)
        XCTAssertEqual(d[0], Float(8).squareRoot(), accuracy: 0.001)
        XCTAssertEqual(d[14], 2)
        XCTAssertTrue(distanceTransform([false, false], width: 2, height: 1)[0] > 1000)
    }

    // MARK: Text metadata and off-canvas pixels

    func testEditingPixelsRasterisesText() {
        var layer = Layer(name: "T", bitmap: Bitmap(width: 4, height: 4))
        layer.text = TextContent(string: "Hi", fontSize: 12, color: .black, x: 1, y: 2)
        layer.opacity = 0.5
        layer.name = "Renamed"
        XCTAssertNotNil(layer.text, "non-pixel changes keep the text editable")
        layer.bitmap[0, 0] = red
        XCTAssertNil(layer.text)
    }

    func testMoveKeepsOffCanvasPixels() {
        var layer = Layer(name: "L", bitmap: Bitmap(width: 10, height: 10))
        layer.bitmap.fill(red, mask: rect(10, 10, 6, 4, 4, 2))
        layer.text = TextContent(string: "x", fontSize: 10, color: red, x: 6, y: 4)
        let original = layer
        let away = layer.repositioned(dx: 8, dy: 0)
        XCTAssertNil(away.bitmap.contentBounds(), "everything is past the right edge")
        XCTAssertNotNil(away.offCanvas)
        XCTAssertEqual(away.text?.x, 14)
        let back = away.repositioned(dx: -8, dy: 0)
        XCTAssertEqual(back.bitmap, original.bitmap, "moving back restores every pixel")
        XCTAssertNil(back.offCanvas)
        XCTAssertEqual(back.text, original.text)

        var edited = away
        edited.bitmap[0, 0] = blue
        XCTAssertNil(edited.offCanvas, "painting commits the layer to what is on the canvas")
        XCTAssertEqual(layer.repositioned(dx: 0, dy: 0), layer)
        XCTAssertEqual(layer.repositioned(dx: -1, dy: 1).offCanvas, nil)
    }

    func testCanvasResizeRevealsOffCanvasPixels() {
        var doc = Document(width: 10, height: 10, background: nil)
        doc.layers[0].bitmap.fill(red, mask: rect(10, 10, 6, 4, 4, 2))
        doc.layers[0].mask = Mask(width: 10, height: 10, fill: 255)
        doc.layers[0] = doc.layers[0].repositioned(dx: 3, dy: 0)
        XCTAssertEqual(doc.layers[0].bitmap.contentBounds(), IntRect(x: 9, y: 4, width: 1, height: 2))
        doc.resizeCanvas(width: 14, height: 10, anchor: .left)
        XCTAssertEqual(doc.width, 14)
        XCTAssertEqual(doc.layers[0].bitmap.contentBounds(), IntRect(x: 9, y: 4, width: 4, height: 2))
        XCTAssertEqual(doc.layers[0].mask?.width, 14)
        XCTAssertEqual(doc.layers[0].mask?[13, 9], 255, "a reveal-all mask stays reveal-all")
        XCTAssertEqual(doc.flattenedBitmap()[12, 5], red)
    }

    // MARK: Native file format

    func fullFeaturedDocument() -> Document {
        var doc = Document(width: 24, height: 16, background: .white)
        doc.addLayer(name: "Shape")
        doc.layers[1].bitmap.fill(red, mask: Mask.ellipse(width: 24, height: 16, rect: IntRect(x: 4, y: 3, width: 14, height: 10)))
        doc.layers[1].mask = rect(24, 16, 0, 0, 12, 16)
        doc.layers[1].maskEnabled = false
        doc.layers[1].style.dropShadow = DropShadow()
        var stroke = StrokeStyle()
        stroke.color = blue; stroke.size = 2
        doc.layers[1].style.stroke = stroke
        doc.addAdjustmentLayer(Adjustment(kind: .levels, values: [10, 240, 1.2]))
        doc.addLayer(name: "Caption")
        doc.layers[3].bitmap.fill(.black, mask: rect(24, 16, 2, 12, 8, 2))
        doc.layers[3].text = TextContent(string: "Hé ✓", fontName: "Helvetica", fontSize: 9, color: .black, x: 2, y: 12)
        return doc
    }

    func testDocumentFileRoundTripsNewFeatures() throws {
        let doc = fullFeaturedDocument()
        let loaded = try DocumentFile.decode(try DocumentFile.encode(doc))
        XCTAssertEqual(loaded.layers, doc.layers)
        XCTAssertEqual(loaded.flattenedBitmap(), doc.flattenedBitmap())
        XCTAssertEqual(loaded.layers[3].text?.string, "Hé ✓")
    }

    func testReadsVersion1Files() throws {
        // A version 1 file is the same layout without the optional header fields or mask blocks.
        var doc = Document(width: 5, height: 3, background: red)
        doc.addLayer()
        var data = try DocumentFile.encode(doc)
        data[4] = 1
        let loaded = try DocumentFile.decode(data)
        XCTAssertEqual(loaded.layers, doc.layers)
    }

    // MARK: PSD

    func testPSDRoundTrip() throws {
        var doc = Document(width: 30, height: 20, background: .white)
        doc.addLayer(name: "Ünï ✓ layer")
        doc.layers[1].bitmap.drawGradient(from: red, to: RGBA(r: 0, g: 0, b: 255, a: 0), x0: 5, y0: 0, x1: 25, y1: 0,
                                          mask: rect(30, 20, 5, 4, 20, 10))
        doc.layers[1].opacity = 0.6
        doc.layers[1].blendMode = .multiply
        doc.layers[1].mask = Mask.ellipse(width: 30, height: 20, rect: IntRect(x: 3, y: 3, width: 20, height: 12))
        doc.addLayer(name: "hidden")
        doc.layers[2].bitmap[29, 19] = blue
        doc.layers[2].visible = false
        doc.addLayer(name: "empty")
        doc.layers[3].blendMode = .screen
        doc.layers[3].maskEnabled = false
        doc.layers[3].mask = Mask(width: 30, height: 20, fill: 255)

        let loaded = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(loaded.width, 30); XCTAssertEqual(loaded.height, 20)
        XCTAssertEqual(loaded.layers.count, 4)
        for (a, b) in zip(loaded.layers, doc.layers) {
            XCTAssertEqual(a.name, b.name)
            XCTAssertEqual(a.bitmap, b.bitmap, a.name)
            XCTAssertEqual(a.opacity, b.opacity, accuracy: 0.003)
            XCTAssertEqual(a.blendMode, b.blendMode)
            XCTAssertEqual(a.visible, b.visible)
            XCTAssertEqual(a.mask, b.mask, a.name)
            XCTAssertEqual(a.maskEnabled, b.maskEnabled)
        }
    }

    func testPSDWithEmbeddedProfile() throws {
        let doc = Document(width: 5, height: 4, background: red)
        for profile in [Data([1, 2, 3]), Data([1, 2, 3, 4])] {  // odd lengths are padded
            let data = PSDFile.encode(doc, iccProfile: profile)
            XCTAssertEqual(data.count - PSDFile.encode(doc).count, 16)
            XCTAssertEqual(try PSDFile.decode(data).flattenedBitmap(), doc.flattenedBitmap())
        }
    }

    func testPSDKeepsEveryBlendMode() throws {
        var doc = Document(width: 2, height: 2, background: .white)
        for mode in BlendMode.allCases {
            doc.addLayer(name: mode.rawValue)
            doc.layers[doc.activeIndex].blendMode = mode
        }
        let loaded = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(loaded.layers.dropFirst().map { $0.blendMode }, BlendMode.allCases)
    }

    func testPSDExportBakesEffectsAndAdjustments() throws {
        let doc = fullFeaturedDocument()
        let loaded = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(loaded.layers.map { $0.name }, ["Merged (Levels)", "Caption"])
        var worst = 0
        let a = loaded.flattenedBitmap(), b = doc.flattenedBitmap()
        for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
        XCTAssertTrue(worst <= 3, "exported layers reproduce the image (off by \(worst))")
    }

    func testPSDCompositeFallbackAndErrors() throws {
        var doc = Document(width: 9, height: 7, background: nil)
        doc.layers[0].bitmap.fill(red, mask: rect(9, 7, 2, 2, 4, 3))
        var bytes = [UInt8](PSDFile.encode(doc))
        // Declare an empty layer section: readers must fall back to the merged image.
        let layerSectionOffset = 26 + 4 + 4
        let length = Int(bytes[layerSectionOffset]) << 24 | Int(bytes[layerSectionOffset + 1]) << 16
            | Int(bytes[layerSectionOffset + 2]) << 8 | Int(bytes[layerSectionOffset + 3])
        bytes.replaceSubrange(layerSectionOffset..<(layerSectionOffset + 4 + length), with: [0, 0, 0, 0])
        let flat = try PSDFile.decode(Data(bytes))
        XCTAssertEqual(flat.layers.count, 1)
        XCTAssertEqual(flat.layers[0].bitmap, doc.flattenedBitmap(), "merged image keeps transparency")

        XCTAssertThrowsError(try PSDFile.decode(Data([1, 2, 3, 4]))) { XCTAssertEqual($0 as? PSDFile.PSDError, .notPSD) }
        var sixteen = [UInt8](PSDFile.encode(doc))
        sixteen[23] = 16
        XCTAssertThrowsError(try PSDFile.decode(Data(sixteen))) {
            XCTAssertEqual($0 as? PSDFile.PSDError, .unsupported("16-bit channels"))
        }
        let truncated = PSDFile.encode(doc).prefix(60)
        XCTAssertThrowsError(try PSDFile.decode(truncated))
    }

    /// Writes sample PSDs for the cross-check against an independent reader (see scripts/check-psd.py),
    /// and reads back a file that reader produced when one is present.
    func testPSDInteropFiles() throws {
        guard let dir = ProcessInfo.processInfo.environment["PHOTOFUN_PSD_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        var doc = Document(width: 40, height: 30, background: RGBA(r: 240, g: 240, b: 200))
        doc.addLayer(name: "Red box")
        doc.layers[1].bitmap.fill(red, mask: rect(40, 30, 5, 6, 12, 10))
        doc.layers[1].opacity = 0.5
        doc.addLayer(name: "Blue ellipse ✓")
        doc.layers[2].bitmap.fill(blue, mask: Mask.ellipse(width: 40, height: 30, rect: IntRect(x: 18, y: 8, width: 18, height: 16)))
        doc.layers[2].blendMode = .multiply
        doc.layers[2].mask = rect(40, 30, 0, 0, 28, 30)
        doc.addLayer(name: "Hidden")
        doc.layers[3].bitmap.fill(.black)
        doc.layers[3].visible = false
        try PSDFile.encode(doc).write(to: url.appendingPathComponent("from-photofun.psd"))
        let flat = doc.flattenedBitmap()
        try Data(flat.data).write(to: url.appendingPathComponent("from-photofun.rgba"))

        let foreign = url.appendingPathComponent("from-psd-tools.psd")
        if FileManager.default.fileExists(atPath: foreign.path) {
            let loaded = try PSDFile.decode(try Data(contentsOf: foreign))
            XCTAssertEqual(loaded.width, 32); XCTAssertEqual(loaded.height, 24)
            XCTAssertEqual(loaded.layers.map { $0.name }, ["Background", "Green square", "Half red"])
            XCTAssertEqual(loaded.layers[0].bitmap[0, 0], RGBA(r: 10, g: 20, b: 30))
            XCTAssertEqual(loaded.layers[1].bitmap[10, 10], RGBA(r: 0, g: 200, b: 0))
            XCTAssertEqual(loaded.layers[1].bitmap[2, 2].a, 0)
            // psd-tools stores an RGBA layer's alpha as a layer mask rather than as transparency.
            XCTAssertEqual(loaded.layers[2].bitmap[20, 12], RGBA(r: 255, g: 0, b: 0))
            XCTAssertEqual(loaded.layers[2].mask?[20, 12], 128)
            XCTAssertEqual(loaded.layers[2].mask?[2, 2], 0, "outside the mask rectangle takes its default colour")
            XCTAssertEqual(loaded.layers[1].mask?[10, 10], 255)
            XCTAssertEqual(loaded.layers[2].opacity, 0.5, accuracy: 0.01)
            XCTAssertEqual(loaded.layers[2].blendMode, .screen)
            print("PSD-INTEROP read psd-tools file OK")
        }
    }
}
