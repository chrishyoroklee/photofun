import XCTest
@testable import PhotoFunCore

/// Packed layer storage, clipping masks, shape strokes and path editing, pen pressure,
/// quick selection and edge refinement.
final class StudioTests: XCTestCase {
    let red = RGBA(r: 255, g: 0, b: 0), green = RGBA(r: 0, g: 255, b: 0), blue = RGBA(r: 0, g: 0, b: 255)

    func solid(_ w: Int, _ h: Int, _ c: RGBA, in rect: IntRect) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        b.fill(c, mask: Mask.rect(width: w, height: h, rect: rect))
        return b
    }

    func maxDifference(_ a: Bitmap, _ b: Bitmap) -> Int {
        guard a.data.count == b.data.count else { return 255 }
        var worst = 0
        for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
        return worst
    }

    // MARK: Packed storage

    func testPackingKeepsPixelsAndFreesMemory() {
        let original = solid(200, 100, red, in: IntRect(x: 20, y: 30, width: 40, height: 10))
        var layer = Layer(name: "small", bitmap: original)
        XCTAssertFalse(layer.isPacked)
        XCTAssertEqual(layer.storedPixelBytes, 200 * 100 * 4)
        layer.pack()
        XCTAssertTrue(layer.isPacked)
        XCTAssertEqual(layer.storedPixelBytes, 40 * 10 * 4)
        XCTAssertEqual(layer.bitmap, original)
        XCTAssertEqual(layer.pixelBounds, IntRect(x: 20, y: 30, width: 40, height: 10))
        XCTAssertEqual(layer, Layer(name: "small", bitmap: original), "packed and unpacked layers with the same pixels are equal")
        XCTAssertEqual(layer.croppedPixels(to: IntRect(x: 10, y: 25, width: 30, height: 10)),
                       original.cropped(to: IntRect(x: 10, y: 25, width: 30, height: 10)))
    }

    func testEditingUnpacksAndLargeContentStaysUnpacked() {
        var layer = Layer(name: "small", bitmap: solid(100, 100, red, in: IntRect(x: 0, y: 0, width: 10, height: 10)))
        layer.pack()
        XCTAssertTrue(layer.isPacked)
        layer.bitmap[90, 90] = blue
        XCTAssertFalse(layer.isPacked)
        XCTAssertEqual(layer.bitmap[5, 5], red); XCTAssertEqual(layer.bitmap[90, 90], blue)
        layer.pack()
        XCTAssertFalse(layer.isPacked, "content spanning most of the canvas is not worth packing")

        var empty = Layer(name: "empty", bitmap: Bitmap(width: 50, height: 50))
        empty.pack()
        XCTAssertTrue(empty.isPacked)
        XCTAssertEqual(empty.storedPixelBytes, 0)
        XCTAssertNil(empty.pixelBounds)
        XCTAssertEqual(empty.bitmap, Bitmap(width: 50, height: 50))
    }

    /// A document exercising styles, masks, groups, adjustments and clipping.
    func richDocument() -> Document {
        var doc = Document(width: 160, height: 120)
        doc.layers[0].bitmap.drawGradient(from: .white, to: RGBA(r: 40, g: 60, b: 90), x0: 0, y0: 0, x1: 160, y1: 120)
        var a = doc.addLayer(bitmap: solid(160, 120, red, in: IntRect(x: 20, y: 20, width: 50, height: 40)))
        var style = LayerStyle()
        style.dropShadow = DropShadow()
        style.stroke = StrokeStyle()
        doc.layers[a].style = style
        a = doc.addLayer(bitmap: solid(160, 120, blue, in: IntRect(x: 50, y: 40, width: 60, height: 50)))
        doc.layers[a].opacity = 0.7
        doc.layers[a].blendMode = .multiply
        doc.layers[a].mask = Mask.ellipse(width: 160, height: 120, rect: IntRect(x: 55, y: 45, width: 50, height: 40))
        _ = doc.groupLayer(at: a)
        if let g = doc.layers.firstIndex(where: { $0.isGroup }) { doc.layers[g].opacity = 0.8 }
        doc.activeIndex = doc.layers.count - 1
        a = doc.addLayer(bitmap: solid(160, 120, green, in: IntRect(x: 100, y: 10, width: 40, height: 40)))
        let c = doc.addLayer(bitmap: solid(160, 120, RGBA(r: 255, g: 255, b: 0), in: IntRect(x: 90, y: 20, width: 30, height: 60)))
        XCTAssertTrue(doc.setClipped(true, at: c))
        return doc
    }

    func testCompositeIsIdenticalWhenLayersArePacked() {
        var doc = richDocument()
        let expected = doc.flattenedBitmap()
        doc.activeIndex = 0
        doc.packInactiveLayers()
        XCTAssertTrue(doc.layers.dropFirst().filter { !$0.isGroup }.allSatisfy { $0.isPacked })
        XCTAssertEqual(doc.flattenedBitmap(), expected)
        // A partial update gives the same pixels as a full one.
        var partial = Bitmap(width: 160, height: 120)
        doc.composite(into: &partial)
        var cleared = partial
        let dirty = IntRect(x: 30, y: 15, width: 90, height: 70)
        for y in dirty.y..<dirty.maxY { for x in dirty.x..<dirty.maxX { cleared[x, y] = RGBA(r: 1, g: 2, b: 3) } }
        doc.composite(into: &cleared, rect: dirty)
        XCTAssertEqual(cleared, expected)
    }

    func testManySmallLayersOnALargeCanvasAreCheap() throws {
        var doc = Document(width: 1200, height: 900)
        for i in 0..<20 {
            doc.addLayer(bitmap: solid(1200, 900, red, in: IntRect(x: 40 * i, y: 30 * i, width: 60, height: 60)))
        }
        let full = doc.pixelBytes
        XCTAssertEqual(full, 21 * 1200 * 900 * 4)
        let picture = doc.flattenedBitmap()
        doc.packInactiveLayers()
        // The background and the active layer stay canvas-sized; the other 19 shrink to 60×60.
        XCTAssertEqual(doc.pixelBytes, 2 * 1200 * 900 * 4 + 19 * 60 * 60 * 4)
        XCTAssertEqual(doc.flattenedBitmap(), picture)

        let history = History(initial: doc)
        XCTAssertEqual(history.storedBytes, doc.pixelBytes)

        let loaded = try DocumentFile.decode(DocumentFile.encode(doc))
        XCTAssertEqual(loaded, doc)
        XCTAssertEqual(loaded.flattenedBitmap(), picture)
        XCTAssertLessThan(loaded.pixelBytes, full / 5, "documents are packed when opened")
    }

    func testOperationsOnPackedLayers() {
        var doc = Document(width: 100, height: 80)
        let i = doc.addLayer(bitmap: solid(100, 80, red, in: IntRect(x: 10, y: 10, width: 20, height: 20)))
        doc.activeIndex = 0
        doc.packInactiveLayers()
        XCTAssertTrue(doc.layers[i].isPacked)
        XCTAssertEqual(doc.contentBounds(at: i), IntRect(x: 10, y: 10, width: 20, height: 20))
        doc.moveLayerContent(at: i, dx: 30, dy: 5)
        XCTAssertEqual(doc.contentBounds(at: i), IntRect(x: 40, y: 15, width: 20, height: 20))
        XCTAssertEqual(doc.flattenedBitmap()[45, 20], red)
        XCTAssertEqual(doc.flattenedBitmap()[15, 15], .white)
        doc.activeIndex = i
        doc.modifyActiveLayer { $0.fill(self.blue, mask: Mask.rect(width: 100, height: 80, rect: IntRect(x: 0, y: 0, width: 5, height: 5))) }
        XCTAssertEqual(doc.flattenedBitmap()[2, 2], blue)
        XCTAssertEqual(doc.flattenedBitmap()[45, 20], red)
    }

    // MARK: Clipping masks

    func clippedDocument() -> Document {
        var doc = Document(width: 60, height: 40)
        doc.addLayer(bitmap: solid(60, 40, red, in: IntRect(x: 10, y: 10, width: 20, height: 20)))
        doc.addLayer(bitmap: Bitmap(width: 60, height: 40, fill: blue))
        return doc
    }

    func testClippedLayerShowsOnlyInsideTheLayerBelow() {
        var doc = clippedDocument()
        XCTAssertEqual(doc.flattenedBitmap()[40, 30], blue)
        XCTAssertTrue(doc.canClip(at: 2))
        XCTAssertFalse(doc.canClip(at: 0), "the bottom layer has nothing to clip to")
        XCTAssertFalse(doc.setClipped(true, at: 0))
        XCTAssertTrue(doc.setClipped(true, at: 2))
        XCTAssertEqual(doc.clipBase(of: 2), 1)
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[15, 15], blue)
        XCTAssertEqual(flat[40, 30], .white)
        XCTAssertEqual(flat[9, 15], .white)

        // The base layer's opacity and visibility apply to the whole stack.
        doc.layers[1].opacity = 0.5
        let half = doc.flattenedBitmap()[15, 15]
        XCTAssertEqual(Int(half.b), 255); XCTAssertTrue(abs(Int(half.r) - 128) <= 1, "\(half)")
        doc.layers[1].opacity = 1
        doc.layers[1].visible = false
        XCTAssertEqual(doc.flattenedBitmap()[15, 15], .white)
        doc.layers[1].visible = true

        // A partly transparent clipped layer mixes with the base.
        doc.layers[2].opacity = 0.5
        let mixed = doc.flattenedBitmap()[15, 15]
        XCTAssertTrue(abs(Int(mixed.r) - 128) <= 1 && abs(Int(mixed.b) - 128) <= 1 && mixed.a == 255, "\(mixed)")
        doc.layers[2].opacity = 1

        XCTAssertTrue(doc.setClipped(false, at: 2))
        XCTAssertEqual(doc.flattenedBitmap()[40, 30], blue)
    }

    func testSeveralLayersAndAnAdjustmentCanClipToOneBase() {
        var doc = clippedDocument()
        doc.setClipped(true, at: 2)
        doc.activeIndex = 2
        let top = doc.addLayer(bitmap: solid(60, 40, green, in: IntRect(x: 0, y: 0, width: 60, height: 15)))
        XCTAssertTrue(doc.setClipped(true, at: top))
        XCTAssertEqual(doc.clipBase(of: top), 1)
        var flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[15, 12], green); XCTAssertEqual(flat[15, 25], blue); XCTAssertEqual(flat[40, 12], .white)

        let adj = doc.addAdjustmentLayer(Adjustment(kind: .invert))
        XCTAssertTrue(doc.setClipped(true, at: adj))
        flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[15, 25], RGBA(r: 255, g: 255, b: 0), "the clipped adjustment recolours the stack")
        XCTAssertEqual(flat[40, 30], .white, "and leaves everything outside the base alone")

        doc.setClipped(false, at: adj)
        XCTAssertEqual(doc.flattenedBitmap()[40, 30], .black)
    }

    func testClippingKeepsTheBaseLayersEffectsAndMask() {
        var doc = clippedDocument()
        var style = LayerStyle()
        var stroke = StrokeStyle()
        stroke.color = .black
        stroke.size = 3
        style.stroke = stroke
        doc.layers[1].style = style
        doc.layers[1].mask = Mask.rect(width: 60, height: 40, rect: IntRect(x: 10, y: 10, width: 10, height: 20))
        doc.setClipped(true, at: 2)
        let flat = doc.flattenedBitmap()
        XCTAssertEqual(flat[15, 15], blue)
        XCTAssertEqual(flat[25, 15], .white, "the base layer's mask also limits the clipped layer")
        XCTAssertEqual(flat[8, 15], .black, "the base layer's stroke is still drawn")
        // Partial update equals a full one.
        var partial = flat
        for y in 5..<25 { for x in 5..<22 { partial[x, y] = green } }
        doc.composite(into: &partial, rect: IntRect(x: 5, y: 5, width: 17, height: 20))
        XCTAssertEqual(partial, flat)
    }

    func testClippingSurvivesTheFileFormats() throws {
        var doc = clippedDocument()
        doc.setClipped(true, at: 2)
        let flat = doc.flattenedBitmap()
        let native = try DocumentFile.decode(DocumentFile.encode(doc))
        XCTAssertTrue(native.layers[2].clipped)
        XCTAssertEqual(native.flattenedBitmap(), flat)
        let psd = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(psd.layers.count, 3)
        XCTAssertTrue(psd.layers[2].clipped); XCTAssertFalse(psd.layers[1].clipped)
        XCTAssertEqual(psd.flattenedBitmap(), flat)
    }

    // MARK: Shape strokes and path editing

    func testShapeStroke() throws {
        var shape = ShapeContent.rectangle(x0: 20, y0: 20, x1: 60, y1: 50, fill: red)
        XCTAssertEqual(shape.effectiveStrokeWidth, 0)
        shape.stroke = blue
        shape.strokeWidth = 6
        let drawn = shape.rasterized(width: 80, height: 70)
        XCTAssertEqual(drawn[40, 35], red)
        XCTAssertEqual(drawn[40, 20], blue); XCTAssertEqual(drawn[40, 18], blue); XCTAssertEqual(drawn[21, 35], blue)
        XCTAssertEqual(drawn[40, 15].a, 0)
        XCTAssertEqual(drawn[40, 25], red)

        shape.fill = RGBA(r: 0, g: 0, b: 0, a: 0)
        let ring = shape.rasterized(width: 80, height: 70)
        XCTAssertEqual(ring[40, 35].a, 0); XCTAssertEqual(ring[40, 20], blue)

        let data = try JSONEncoder().encode(shape)
        XCTAssertEqual(try JSONDecoder().decode(ShapeContent.self, from: data), shape)
        // Files written before strokes existed still open.
        let old = #"{"anchors":[],"closed":true,"fill":{"r":1,"g":2,"b":3,"a":255}}"#
        let decoded = try JSONDecoder().decode(ShapeContent.self, from: Data(old.utf8))
        XCTAssertNil(decoded.stroke); XCTAssertEqual(decoded.fill, RGBA(r: 1, g: 2, b: 3))

        var doc = Document(width: 80, height: 70)
        shape.fill = red
        let i = doc.addShapeLayer(shape)
        XCTAssertEqual(doc.flattenedBitmap()[40, 20], blue)
        doc.transformLayer(at: i, by: Affine.translation(10, 0))
        XCTAssertEqual(doc.layers[i].shape?.stroke, blue)
        XCTAssertEqual(doc.flattenedBitmap()[50, 20], blue)
        let reloaded = try DocumentFile.decode(DocumentFile.encode(doc))
        XCTAssertEqual(reloaded.layers[i].shape?.strokeWidth, 6)
    }

    func testPathEditing() {
        var shape = ShapeContent.rectangle(x0: 10, y0: 10, x1: 50, y1: 40, fill: red)
        XCTAssertEqual(shape.anchorIndex(nearX: 51, y: 11, radius: 4), 1)
        XCTAssertNil(shape.anchorIndex(nearX: 30, y: 25, radius: 4))
        shape.moveAnchor(1, toX: 70, y: 10)
        XCTAssertEqual(shape.rasterized(width: 80, height: 50)[60, 12], red)
        XCTAssertEqual(shape.rasterized(width: 80, height: 50)[60, 38].a, 0)

        // Adding a point on the outline does not change the outline.
        let before = shape.rasterized(width: 80, height: 50)
        let hit = shape.nearestOutlinePoint(toX: 30, y: 41, tolerance: 3)
        XCTAssertEqual(hit?.segment, 2)
        let added = shape.insertAnchor(segment: hit!.segment, t: hit!.t)
        XCTAssertEqual(added, 3); XCTAssertEqual(shape.anchors.count, 5)
        XCTAssertEqual(shape.anchors[3].outX, shape.anchors[3].x, "a point added on a straight edge is a corner")
        XCTAssertEqual(shape.anchors[3].inY, shape.anchors[3].y)
        XCTAssertLessThanOrEqual(maxDifference(shape.rasterized(width: 80, height: 50), before), 1)

        // Same on a curve.
        var circle = ShapeContent.ellipse(x0: 10, y0: 10, x1: 70, y1: 70, fill: red)
        let round = circle.rasterized(width: 80, height: 80)
        XCTAssertNotNil(circle.insertAnchor(segment: 0, t: 0.3))
        XCTAssertEqual(circle.anchors.count, 5)
        // The curve is the same; only the antialiasing of a few edge pixels shifts with the new subdivision.
        XCTAssertLessThanOrEqual(maxDifference(circle.rasterized(width: 80, height: 80), round), 12)

        // Handles: mirrored by default.
        circle.moveHandle(0, outgoing: true, toX: 60, y: 0)
        XCTAssertEqual(circle.anchors[0].inX, 2 * circle.anchors[0].x - 60)
        circle.moveHandle(0, outgoing: false, toX: 5, y: 5, mirrored: false)
        XCTAssertEqual(circle.anchors[0].outX, 60)

        // Corner ↔ smooth.
        shape.toggleSmooth(0)
        XCTAssertNotEqual(shape.anchors[0].outX, shape.anchors[0].x)
        shape.toggleSmooth(0)
        XCTAssertEqual(shape.anchors[0].outX, shape.anchors[0].x); XCTAssertEqual(shape.anchors[0].inY, shape.anchors[0].y)

        // Removing stops at a triangle.
        XCTAssertTrue(shape.removeAnchor(3)); XCTAssertTrue(shape.removeAnchor(0))
        XCTAssertEqual(shape.anchors.count, 3)
        XCTAssertFalse(shape.removeAnchor(0))
    }

    // MARK: Pen pressure

    func testPressureChangesSizeAndOpacity() {
        let base = Bitmap(width: 200, height: 60)
        func strokeCoverage(_ settings: BrushSettings, pressure: Double) -> Mask {
            var s = StrokeSession(base: base, settings: settings, kind: .paint(.black))
            _ = s.begin(x: 20, y: 30, pressure: pressure)
            _ = s.move(toX: 180, y: 30, pressure: pressure)
            return s.coverage
        }
        func columnHeight(_ m: Mask) -> Int { (0..<60).filter { m[100, $0] >= 128 }.count }

        let plain = BrushSettings(size: 30, hardness: 1)
        XCTAssertEqual(strokeCoverage(plain, pressure: 0.2), strokeCoverage(plain, pressure: 1), "pressure is ignored unless enabled")

        let sized = BrushSettings(size: 30, hardness: 1, pressureSize: true)
        let heavy = columnHeight(strokeCoverage(sized, pressure: 1)), light = columnHeight(strokeCoverage(sized, pressure: 0.3))
        XCTAssertTrue(abs(heavy - 30) <= 1, "\(heavy)")
        XCTAssertTrue(abs(light - 9) <= 1, "\(light)")

        let faded = BrushSettings(size: 30, hardness: 1, pressureOpacity: true)
        XCTAssertEqual(strokeCoverage(faded, pressure: 1)[100, 30], 255)
        XCTAssertTrue(abs(Int(strokeCoverage(faded, pressure: 0.4)[100, 30]) - 102) <= 1)

        // Pressure ramps smoothly along a stroke.
        var ramp = StrokeSession(base: base, settings: sized, kind: .paint(.black))
        _ = ramp.begin(x: 20, y: 30, pressure: 0.1)
        _ = ramp.move(toX: 180, y: 30, pressure: 1)
        let early = (0..<60).filter { ramp.coverage[40, $0] >= 128 }.count
        let late = (0..<60).filter { ramp.coverage[160, $0] >= 128 }.count
        XCTAssertGreaterThan(late, early + 10)
    }

    // MARK: Quick selection and edge refinement

    /// A noisy red disc on a noisy blue background.
    func discImage(_ size: Int, radius: Double) -> Bitmap {
        var image = Bitmap(width: size, height: size)
        var seed: UInt32 = 12345
        func noise() -> Int { seed = seed &* 1664525 &+ 1013904223; return Int(seed >> 24) % 21 - 10 }
        let c = Double(size) / 2
        for y in 0..<size {
            for x in 0..<size {
                let inside = hypot(Double(x) + 0.5 - c, Double(y) + 0.5 - c) <= radius
                let n = noise()
                image[x, y] = inside ? RGBA(r: UInt8(215 + n), g: UInt8(40 + n), b: UInt8(40 + n))
                    : RGBA(r: UInt8(40 + n), g: UInt8(60 + n), b: UInt8(200 + n))
            }
        }
        return image
    }

    func testQuickSelectionGrowsToTheObject() {
        let image = discImage(120, radius: 40)
        var session = StrokeSession(base: image, settings: BrushSettings(size: 10, hardness: 1), kind: .paint(.black))
        _ = session.begin(x: 55, y: 60)
        _ = session.move(toX: 65, y: 60)
        let selection = image.quickSelection(seeds: session.coverage, tolerance: 24)
        var wrong = 0
        for y in 0..<120 {
            for x in 0..<120 {
                let inside = hypot(Double(x) + 0.5 - 60, Double(y) + 0.5 - 60) <= 40
                if (selection[x, y] >= 128) != inside { wrong += 1 }
            }
        }
        XCTAssertEqual(wrong, 0, "a short stroke inside the disc selects exactly the disc")
        XCTAssertEqual(image.quickSelection(seeds: Mask(width: 120, height: 120), tolerance: 24).bounds(), nil)

        // Brushing the background selects the background instead.
        var outside = StrokeSession(base: image, settings: BrushSettings(size: 6, hardness: 1), kind: .paint(.black))
        _ = outside.begin(x: 8, y: 8)
        let background = image.quickSelection(seeds: outside.coverage, tolerance: 24)
        XCTAssertEqual(background[5, 110], 255); XCTAssertEqual(background[60, 60], 0)
    }

    func testRefineEdgeSmoothShiftAndFeather() {
        let square = Mask.rect(width: 80, height: 80, rect: IntRect(x: 20, y: 20, width: 40, height: 40))
        XCTAssertEqual(square.refined(EdgeRefinement(), image: nil), square)

        let smooth = square.refined(EdgeRefinement(smooth: 4), image: nil)
        XCTAssertLessThan(smooth[20, 20], 64, "corners are rounded off")
        XCTAssertEqual(smooth[40, 40], 255); XCTAssertGreaterThan(smooth[40, 21], 200, "straight edges stay where they were")

        let grown = square.refined(EdgeRefinement(shift: 5), image: nil)
        XCTAssertEqual(grown[17, 40], 255); XCTAssertEqual(grown[12, 40], 0)
        let shrunk = square.refined(EdgeRefinement(shift: -5), image: nil)
        XCTAssertEqual(shrunk[22, 40], 0); XCTAssertEqual(shrunk[27, 40], 255)

        let soft = square.refined(EdgeRefinement(feather: 3), image: nil)
        XCTAssertTrue(soft[20, 40] > 60 && soft[20, 40] < 200)
        XCTAssertEqual(soft[40, 40], 255)
    }

    func testRefineEdgeFollowsTheImage() {
        let image = discImage(120, radius: 40)
        // A rough selection: an octagon-ish polygon that misses the disc's edge by several pixels both ways.
        var rough = Mask(width: 120, height: 120)
        for y in 0..<120 {
            for x in 0..<120 where abs(x - 60) + abs(y - 60) <= 54 && abs(x - 60) <= 42 && abs(y - 60) <= 42 { rough[x, y] = 255 }
        }
        func errors(_ m: Mask) -> Int {
            var wrong = 0
            for y in 0..<120 {
                for x in 0..<120 {
                    let inside = hypot(Double(x) + 0.5 - 60, Double(y) + 0.5 - 60) <= 40
                    if (m[x, y] >= 128) != inside { wrong += 1 }
                }
            }
            return wrong
        }
        let before = errors(rough)
        let refined = rough.refined(EdgeRefinement(edgeRadius: 8), image: image)
        let after = errors(refined)
        XCTAssertGreaterThan(before, 300)
        XCTAssertLessThan(after, before / 8, "edge detection pulls the selection onto the disc (\(before) → \(after))")
        XCTAssertEqual(refined[60, 60], 255); XCTAssertEqual(refined[5, 5], 0)
    }
}
