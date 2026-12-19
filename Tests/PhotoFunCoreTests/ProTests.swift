import XCTest
@testable import PhotoFunCore

final class ProTests: XCTestCase {
    let red = RGBA(r: 255, g: 0, b: 0), green = RGBA(r: 0, g: 255, b: 0), blue = RGBA(r: 0, g: 0, b: 255)

    func solid(_ w: Int, _ h: Int, _ c: RGBA, in rect: IntRect) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        b.fill(c, mask: Mask.rect(width: w, height: h, rect: rect))
        return b
    }

    // MARK: Curves

    func testCurveIdentityAndEndpoints() {
        XCTAssertEqual(Curve.lut([]), (0...255).map { UInt8($0) })
        let straight = Curve.lut([CurvePoint(x: 0, y: 0), CurvePoint(x: 255, y: 255)])
        XCTAssertEqual(straight, (0...255).map { UInt8($0) })
        let inverted = Curve.lut([CurvePoint(x: 0, y: 255), CurvePoint(x: 255, y: 0)])
        XCTAssertEqual(inverted[0], 255); XCTAssertEqual(inverted[255], 0); XCTAssertEqual(inverted[100], 155)
    }

    func testCurvePassesThroughPointsAndIsMonotone() {
        let lut = Curve.lut([CurvePoint(x: 0, y: 0), CurvePoint(x: 64, y: 40), CurvePoint(x: 128, y: 160), CurvePoint(x: 255, y: 255)])
        XCTAssertEqual(lut[64], 40); XCTAssertEqual(lut[128], 160)
        for i in 1..<256 { XCTAssertGreaterThanOrEqual(lut[i], lut[i - 1]) }
        // Points given out of order, and clipped ends.
        let clipped = Curve.lut([CurvePoint(x: 200, y: 255), CurvePoint(x: 50, y: 0)])
        XCTAssertEqual(clipped[10], 0); XCTAssertEqual(clipped[250], 255)
    }

    func testCurvesAdjustmentLayerRoundTripsItsPoints() {
        let adj = Adjustment.curves(master: [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 200), CurvePoint(x: 255, y: 255)],
                                    red: [CurvePoint(x: 0, y: 255), CurvePoint(x: 255, y: 0)])
        let c = adj.curveChannels
        XCTAssertEqual(c[0].count, 3); XCTAssertEqual(c[1].count, 2); XCTAssertTrue(c[2].isEmpty); XCTAssertTrue(c[3].isEmpty)
        var doc = Document(width: 4, height: 4, background: RGBA(r: 128, g: 128, b: 128))
        doc.addAdjustmentLayer(adj)
        let px = doc.flattenedBitmap()[1, 1]
        XCTAssertEqual(px.g, 200); XCTAssertEqual(px.b, 200)
        XCTAssertEqual(px.r, Curve.lut(c[0])[127])   // red inverted (128 -> 127), then master
        // Survives the file format.
        let back = try! DocumentFile.decode(try! DocumentFile.encode(doc))
        XCTAssertEqual(back.layers[1].adjustment, adj)
        XCTAssertEqual(back.flattenedBitmap(), doc.flattenedBitmap())
    }

    // MARK: Groups

    func makeGrouped() -> Document {
        var doc = Document(width: 20, height: 20)
        doc.addLayer(name: "A", bitmap: solid(20, 20, red, in: IntRect(x: 0, y: 0, width: 10, height: 10)))
        doc.groupLayer(at: 1, name: "G")
        doc.activeIndex = 1
        doc.addLayer(name: "B", bitmap: solid(20, 20, blue, in: IntRect(x: 5, y: 5, width: 10, height: 10)))
        return doc   // Background, A, B, G(header)
    }

    func testGroupStructure() {
        let doc = makeGrouped()
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "G"])
        XCTAssertTrue(doc.layers[3].isGroup)
        XCTAssertEqual(doc.layers[1].parentID, doc.layers[3].id)
        XCTAssertEqual(doc.layers[2].parentID, doc.layers[3].id)
        XCTAssertEqual(doc.blockRange(at: 3), 1..<4)
        XCTAssertEqual(doc.depth(of: 1), 1); XCTAssertEqual(doc.depth(of: 3), 0)
        XCTAssertEqual(Set(doc.layers.map { $0.id }).count, 4)
    }

    func testGroupVisibilityAndOpacity() {
        var doc = makeGrouped()
        let full = doc.flattenedBitmap()
        XCTAssertEqual(full[2, 2], red); XCTAssertEqual(full[7, 7], blue); XCTAssertEqual(full[18, 18], .white)
        doc.layers[3].visible = false
        XCTAssertEqual(doc.flattenedBitmap()[2, 2], .white)
        XCTAssertFalse(doc.isEffectivelyVisible(1))
        doc.layers[3].visible = true
        doc.layers[3].opacity = 0.5
        let half = doc.flattenedBitmap()
        XCTAssertEqual(Int(half[2, 2].g), 128, accuracy: 1)
        // The group fades as one: where B covers A inside the group, A must not show through.
        XCTAssertEqual(Int(half[7, 7].r), 128, accuracy: 1)
        XCTAssertEqual(Int(half[7, 7].b), 255)
    }

    func testIsolatedGroupSmallUpdateMatchesFullRender() {
        var doc = makeGrouped()
        doc.layers[3].opacity = 0.6
        doc.layers[3].blendMode = .multiply
        var shadow = DropShadow(); shadow.distance = 3; shadow.blur = 2
        doc.layers[1].style.dropShadow = shadow
        var mask = Mask(width: 20, height: 20, fill: 255)
        for x in 0..<20 { mask.data[6 * 20 + x] = 100 }
        doc.layers[3].mask = mask
        let full = doc.flattenedBitmap()
        var partial = Bitmap(width: 20, height: 20, fill: RGBA(r: 9, g: 9, b: 9))
        let r = IntRect(x: 3, y: 4, width: 6, height: 7)
        doc.composite(into: &partial, rect: r)
        for y in r.y..<r.maxY { for x in r.x..<r.maxX { XCTAssertEqual(partial[x, y], full[x, y], "(\(x),\(y))") } }
        XCTAssertEqual(partial[0, 0], RGBA(r: 9, g: 9, b: 9))
    }

    func testNestedGroupsRender() {
        var doc = makeGrouped()
        doc.groupLayer(at: 2, name: "Inner")   // wraps B
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "Inner", "G"])
        XCTAssertEqual(doc.depth(of: 2), 2)
        XCTAssertEqual(doc.blockRange(at: 4), 1..<5)
        XCTAssertEqual(doc.flattenedBitmap()[7, 7], blue)
        doc.layers[3].visible = false
        XCTAssertEqual(doc.flattenedBitmap()[7, 7], red)
        doc.layers[3].visible = true
        doc.layers[3].opacity = 0.5
        doc.layers[4].opacity = 0.5
        let px = doc.flattenedBitmap()[12, 12]   // only B: 25% blue over white
        XCTAssertEqual(Int(px.r), 191, accuracy: 2); XCTAssertEqual(px.b, 255)
    }

    func testMoveLayerThroughGroups() {
        var doc = makeGrouped()
        doc.activeIndex = 0
        doc.addLayer(name: "C")   // Background, C, A, B, G
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "C", "A", "B", "G"])
        XCTAssertNil(doc.layers[1].parentID)
        let g = doc.layers[4].id
        // Up: enters the group at the bottom without changing position.
        XCTAssertEqual(doc.moveLayerUp(at: 1), 1)
        XCTAssertEqual(doc.layers[1].parentID, g)
        // Up again: swaps with A, then B.
        XCTAssertEqual(doc.moveLayerUp(at: 1), 2)
        XCTAssertEqual(doc.moveLayerUp(at: 2), 3)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "C", "G"])
        // Up at the top of the group: leaves it, above the header.
        XCTAssertEqual(doc.moveLayerUp(at: 3), 4)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "G", "C"])
        XCTAssertNil(doc.layers[4].parentID)
        XCTAssertNil(doc.moveLayerUp(at: 4))
        // And all the way back down.
        XCTAssertEqual(doc.moveLayerDown(at: 4), 3)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "C", "G"])
        XCTAssertEqual(doc.layers[3].parentID, g)
        XCTAssertEqual(doc.moveLayerDown(at: 3), 2)
        XCTAssertEqual(doc.moveLayerDown(at: 2), 1)
        XCTAssertEqual(doc.moveLayerDown(at: 1), 1)   // leaves the group at the bottom
        XCTAssertNil(doc.layers[1].parentID)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "C", "A", "B", "G"])
        XCTAssertEqual(doc.moveLayerDown(at: 1), 0)
        XCTAssertNil(doc.moveLayerDown(at: 0))
        // A whole group moves as a block.
        XCTAssertEqual(doc.moveLayerDown(at: 4), 3)
        XCTAssertEqual(doc.layers.map { $0.name }, ["C", "A", "B", "G", "Background"])
        XCTAssertEqual(doc.blockRange(at: 3), 1..<4)
        XCTAssertEqual(doc.moveLayerUp(at: 3), 4)
        XCTAssertEqual(doc.layers.map { $0.name }, ["C", "Background", "A", "B", "G"])
    }

    func testDuplicateDeleteUngroupMergeGroup() {
        var doc = makeGrouped()
        let before = doc.flattenedBitmap()
        XCTAssertEqual(doc.duplicateLayer(at: 3), 6)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B", "G", "A", "B", "G copy"])
        XCTAssertEqual(Set(doc.layers.map { $0.id }).count, 7)
        XCTAssertEqual(doc.layers[4].parentID, doc.layers[6].id)
        XCTAssertEqual(doc.blockRange(at: 6), 4..<7)
        XCTAssertTrue(doc.deleteLayer(at: 6))
        XCTAssertEqual(doc.layers.count, 4)
        XCTAssertEqual(doc.flattenedBitmap(), before)
        var merged = doc
        XCTAssertTrue(merged.mergeGroup(at: 3))
        XCTAssertEqual(merged.layers.count, 2)
        XCTAssertFalse(merged.layers[1].isGroup)
        XCTAssertEqual(merged.flattenedBitmap(), before)
        XCTAssertTrue(doc.ungroup(at: 3))
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "B"])
        XCTAssertTrue(doc.layers.allSatisfy { $0.parentID == nil })
        XCTAssertEqual(doc.flattenedBitmap(), before)
        // A document cannot be left with no layers.
        var only = Document(width: 4, height: 4)
        only.groupLayer(at: 0)
        XCTAssertFalse(only.deleteLayer(at: 1))
    }

    func testMergeDownRespectsGroups() {
        var doc = makeGrouped()
        XCTAssertFalse(doc.mergeDown(at: 1))   // A is the bottom of the group; Background is outside
        XCTAssertFalse(doc.mergeDown(at: 3))   // a group header
        XCTAssertTrue(doc.mergeDown(at: 2))    // B into A, both in the group
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "A", "G"])
    }

    func testMoveGroupContentAndAlign() {
        var doc = makeGrouped()
        XCTAssertEqual(doc.contentBounds(at: 3), IntRect(x: 0, y: 0, width: 15, height: 15))
        doc.moveLayerContent(at: 3, dx: 2, dy: 3)
        XCTAssertEqual(doc.contentBounds(at: 3), IntRect(x: 2, y: 3, width: 15, height: 15))
        XCTAssertTrue(doc.alignLayer(at: 3, .right))
        XCTAssertEqual(doc.contentBounds(at: 3)?.maxX, 20)
        XCTAssertTrue(doc.alignLayer(at: 1, .verticalCenter))
        XCTAssertEqual(doc.contentBounds(at: 1)?.y, 5)
        doc.selection = Mask.rect(width: 20, height: 20, rect: IntRect(x: 4, y: 4, width: 12, height: 12))
        XCTAssertTrue(doc.alignLayer(at: 1, .left))
        XCTAssertEqual(doc.contentBounds(at: 1)?.x, 4)
    }

    func testDistribute() {
        var doc = Document(width: 100, height: 20)
        for x in [0, 10, 90] { doc.addLayer(bitmap: solid(100, 20, red, in: IntRect(x: x, y: 0, width: 10, height: 10))) }
        XCTAssertTrue(doc.distributeLayers([1, 2, 3], horizontally: true))
        XCTAssertEqual(doc.contentBounds(at: 2)?.x, 45)
        XCTAssertEqual(doc.contentBounds(at: 1)?.x, 0); XCTAssertEqual(doc.contentBounds(at: 3)?.x, 90)
        XCTAssertFalse(doc.distributeLayers([1, 2], horizontally: true))
        XCTAssertEqual(doc.siblings(of: 1), [0, 1, 2, 3])
    }

    // MARK: Vector shapes and placed images

    func testAffine() {
        let t = Affine.scaleRotate(scaleX: 2, scaleY: 2, degrees: 90, pivotX: 10, pivotY: 10, offsetX: 1, offsetY: 0)
        let p = t.apply(11, 10)   // one right of the pivot -> two below it, plus the offset
        XCTAssertEqual(p.x, 11, accuracy: 1e-9); XCTAssertEqual(p.y, 12, accuracy: 1e-9)
        let back = t.inverted()!.apply(p.x, p.y)
        XCTAssertEqual(back.x, 11, accuracy: 1e-9); XCTAssertEqual(back.y, 10, accuracy: 1e-9)
        let both = Affine.translation(3, 4).concatenating(Affine(a: 2, d: 2))
        XCTAssertEqual(both.apply(1, 1).x, 8, accuracy: 1e-9)
        XCTAssertNil(Affine(a: 0, d: 0).inverted())
    }

    func testShapeLayerStaysSharpWhenScaled() {
        var doc = Document(width: 100, height: 100, background: nil)
        let i = doc.addShapeLayer(.rectangle(x0: 10, y0: 10, x1: 20, y1: 20, fill: red))
        XCTAssertEqual(doc.layers[i].bitmap[15, 15], red)
        XCTAssertEqual(doc.layers[i].bitmap[25, 15].a, 0)
        doc.transformLayer(at: i, by: .scaleRotate(scaleX: 4, scaleY: 4, degrees: 0, pivotX: 10, pivotY: 10))
        XCTAssertNotNil(doc.layers[i].shape)
        let bmp = doc.layers[i].bitmap
        XCTAssertEqual(bmp.contentBounds(), IntRect(x: 10, y: 10, width: 40, height: 40))
        // Hard edges: no partially transparent pixels on an axis-aligned rectangle.
        XCTAssertFalse(stride(from: 3, to: bmp.data.count, by: 4).contains { bmp.data[$0] != 0 && bmp.data[$0] != 255 })
        // Moving keeps it a shape; painting rasterises it.
        doc.moveLayerContent(at: i, dx: 5, dy: 0)
        XCTAssertEqual(doc.layers[i].shape?.anchors[0].x, 15)
        doc.modifyActiveLayer { $0.invert() }
        XCTAssertNil(doc.layers[i].shape)
    }

    func testEllipseShapeAndSVGPath() {
        let shape = ShapeContent.ellipse(x0: 10, y0: 10, x1: 50, y1: 30, fill: blue)
        let m = shape.coverage(width: 60, height: 40)
        XCTAssertEqual(m[30, 20], 255); XCTAssertEqual(m[11, 11], 0); XCTAssertEqual(m[12, 20], 255)
        let area = m.data.reduce(0) { $0 + Int($1) } / 255
        XCTAssertEqual(Double(area), Double.pi * 20 * 10, accuracy: 8)
        XCTAssertTrue(shape.svgPath.hasPrefix("M30.00 10.00 C")); XCTAssertTrue(shape.svgPath.hasSuffix("Z"))
    }

    func testPlacedImageKeepsQualityThroughRepeatedTransforms() {
        // A fine checkerboard loses all detail if it is shrunk and enlarged destructively.
        var image = Bitmap(width: 40, height: 40)
        for y in 0..<40 { for x in 0..<40 { image[x, y] = (x + y) % 2 == 0 ? .black : .white } }
        var doc = Document(width: 80, height: 80)
        let i = doc.placeImage(image, name: "Photo")
        XCTAssertEqual(doc.layers[i].bitmap.contentBounds(), IntRect(x: 20, y: 20, width: 40, height: 40))
        XCTAssertEqual(doc.layers[i].bitmap.cropped(to: IntRect(x: 20, y: 20, width: 40, height: 40)), image)
        let pivot = (x: 40.0, y: 40.0)
        doc.transformLayer(at: i, by: .scaleRotate(scaleX: 0.25, scaleY: 0.25, degrees: 0, pivotX: pivot.x, pivotY: pivot.y))
        XCTAssertEqual(doc.layers[i].bitmap.contentBounds(), IntRect(x: 35, y: 35, width: 10, height: 10))
        XCTAssertEqual(Int(doc.layers[i].bitmap[40, 40].r), 128, accuracy: 3)   // averaged, not skipped
        doc.transformLayer(at: i, by: .scaleRotate(scaleX: 4, scaleY: 4, degrees: 0, pivotX: pivot.x, pivotY: pivot.y))
        XCTAssertEqual(doc.layers[i].bitmap.cropped(to: IntRect(x: 20, y: 20, width: 40, height: 40)), image)
        // A plain layer given the same treatment does lose the detail.
        var plain = Document(width: 80, height: 80)
        plain.paste(image)
        plain.transformLayer(at: 1, by: .scaleRotate(scaleX: 0.25, scaleY: 0.25, degrees: 0, pivotX: pivot.x, pivotY: pivot.y))
        plain.transformLayer(at: 1, by: .scaleRotate(scaleX: 4, scaleY: 4, degrees: 0, pivotX: pivot.x, pivotY: pivot.y))
        XCTAssertNotEqual(plain.layers[1].bitmap.cropped(to: IntRect(x: 20, y: 20, width: 40, height: 40)), image)
    }

    func testPlaceLargeImageFitsCanvas() {
        var doc = Document(width: 50, height: 40)
        let i = doc.placeImage(Bitmap(width: 200, height: 100, fill: green))
        XCTAssertEqual(doc.layers[i].bitmap.contentBounds(), IntRect(x: 0, y: 7, width: 50, height: 25))
    }

    func testWarpRotation() {
        var b = Bitmap(width: 20, height: 20)
        b.fill(red, mask: Mask.rect(width: 20, height: 20, rect: IntRect(x: 8, y: 2, width: 4, height: 4)))
        let r = b.warped(by: .scaleRotate(scaleX: 1, scaleY: 1, degrees: 90, pivotX: 10, pivotY: 10), width: 20, height: 20)
        XCTAssertEqual(r.contentBounds(), IntRect(x: 14, y: 8, width: 4, height: 4))
        XCTAssertEqual(r[15, 9], red)
    }

    // MARK: Retouching

    func testMembraneFillInterpolates() {
        // A linear ramp with a hole: the fill should continue the ramp closely.
        let w = 32, h = 16
        var values = [Float](repeating: 0, count: w * h)
        var known = [Bool](repeating: true, count: w * h)
        for y in 0..<h { for x in 0..<w {
            values[y * w + x] = Float(x) * 4
            if x >= 10 && x < 20 && y >= 4 && y < 12 { known[y * w + x] = false; values[y * w + x] = -999 }
        } }
        Bitmap.membraneFill(&values, known: known, width: w, height: h)
        for y in 4..<12 { for x in 10..<20 { XCTAssertEqual(values[y * w + x], Float(x) * 4, accuracy: 6) } }
    }

    /// A textured gradient "photo" with a blemish on it.
    func blemished() -> (clean: Bitmap, dirty: Bitmap, spot: Mask) {
        let w = 120, h = 80
        var clean = Bitmap(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let tex = ((x * 7 + y * 13) % 5) * 6
            clean[x, y] = RGBA(r: UInt8(60 + x + tex), g: UInt8(90 + y + tex), b: UInt8(120 + tex))
        } }
        var dirty = clean
        let spot = Mask.ellipse(width: w, height: h, rect: IntRect(x: 50, y: 30, width: 14, height: 14))
        dirty.fill(RGBA(r: 20, g: 0, b: 0), mask: spot)
        return (clean, dirty, spot.expanded(by: 2))
    }

    func meanError(_ a: Bitmap, _ b: Bitmap, in mask: Mask) -> Double {
        var sum = 0.0, n = 0.0
        for i in 0..<mask.data.count where mask.data[i] != 0 {
            for c in 0..<3 { sum += abs(Double(a.data[i * 4 + c]) - Double(b.data[i * 4 + c])) }
            n += 3
        }
        return sum / max(1, n)
    }

    func testHealingBrushRemovesBlemishSeamlessly() {
        let (clean, dirty, spot) = blemished()
        XCTAssertGreaterThan(meanError(dirty, clean, in: spot), 60)
        let healed = dirty.healed(region: spot, offset: (dx: 30, dy: 0))
        // The source is 30px to the right (brighter red): healing must correct the shift.
        XCTAssertLessThan(meanError(healed, clean, in: spot), 6)
        // A plain clone from the same place is clearly worse.
        var cloned = dirty
        for y in 0..<80 { for x in 0..<90 where spot[x, y] != 0 { cloned[x, y] = dirty[x + 30, y] } }
        XCTAssertGreaterThan(meanError(cloned, clean, in: spot), 9)
        // Nothing outside the region changes.
        for i in 0..<spot.data.count where spot.data[i] == 0 {
            XCTAssertEqual(healed.data[i * 4], dirty.data[i * 4]); XCTAssertEqual(healed.data[i * 4 + 2], dirty.data[i * 4 + 2])
        }
    }

    func testContentAwareFillFindsASourceAndRemovesTheSpot() {
        let (clean, dirty, spot) = blemished()
        let offset = dirty.healSourceOffset(for: spot)
        XCTAssertNotNil(offset)
        let box = spot.bounds()!
        if let o = offset {
            let moved = IntRect(x: box.x + o.dx, y: box.y + o.dy, width: box.width, height: box.height)
            XCTAssertTrue(moved.intersection(box).isEmpty)
            XCTAssertEqual(moved.intersection(dirty.bounds), moved)
        }
        let filled = dirty.contentAwareFilled(region: spot)
        XCTAssertLessThan(meanError(filled, clean, in: spot), 8)
        // Without any source it still fills smoothly from the border.
        let smooth = dirty.healed(region: spot, offset: nil)
        XCTAssertLessThan(meanError(smooth, clean, in: spot), 14)
        // A region covering everything is left alone rather than crashing.
        let all = Mask(width: 120, height: 80, fill: 255)
        XCTAssertEqual(dirty.healed(region: all, offset: nil), dirty)
        XCTAssertEqual(dirty.contentAwareFilled(region: Mask(width: 120, height: 80)), dirty)
    }

    func testDodgeAndBurn() {
        let grey = Bitmap(width: 40, height: 40, fill: RGBA(r: 100, g: 100, b: 100))
        var dodge = StrokeSession(base: grey, settings: BrushSettings(size: 20, hardness: 1), kind: .dodge(exposure: 0.5))
        _ = dodge.begin(x: 20, y: 20)
        var out = grey
        dodge.apply(to: &out, rect: grey.bounds, selection: nil)
        XCTAssertGreaterThan(out[20, 20].r, 130); XCTAssertEqual(out[20, 20].a, 255)
        XCTAssertEqual(out[2, 2], grey[2, 2])
        var burn = StrokeSession(base: grey, settings: BrushSettings(size: 20, hardness: 1), kind: .burn(exposure: 0.5))
        _ = burn.begin(x: 20, y: 20)
        burn.apply(to: &out, rect: grey.bounds, selection: nil)
        XCTAssertLessThan(out[20, 20].r, 80)
        // Extremes stay in range.
        let white = Bitmap(width: 8, height: 8, fill: .white)
        var d2 = StrokeSession(base: white, settings: BrushSettings(size: 20, hardness: 1), kind: .dodge(exposure: 1))
        _ = d2.begin(x: 4, y: 4)
        var w2 = white
        d2.apply(to: &w2, rect: white.bounds, selection: nil)
        XCTAssertEqual(w2[4, 4], .white)
    }

    // MARK: Files

    func testFileFormatKeepsGroupsShapesPlacedImagesGuidesAndText() throws {
        var doc = makeGrouped()
        doc.layers[3].collapsed = true
        doc.layers[3].opacity = 0.7
        doc.activeIndex = 3
        let s = doc.addShapeLayer(.ellipse(x0: 2, y0: 2, x1: 12, y1: 9, fill: green))
        var image = Bitmap(width: 6, height: 4)
        for i in 0..<image.data.count { image.data[i] = UInt8((i * 37) % 256) }
        let p = doc.placeImage(image, transform: Affine(a: 2, d: 2, tx: 3, ty: 4))
        doc.guides = [Guide(vertical: true, position: 5), Guide(vertical: false, position: 12)]
        let t = doc.addLayer(name: "T")
        doc.layers[t].text = TextContent(string: "Hi", fontSize: 12, color: red, x: 1, y: 2,
                                         rtf: Data([1, 2, 3]), boxWidth: 80, alignment: 1, lineSpacing: 1.5)
        let back = try DocumentFile.decode(try DocumentFile.encode(doc))
        XCTAssertEqual(back.layers, doc.layers)
        XCTAssertEqual(back.guides, doc.guides)
        XCTAssertEqual(back.layers[s].shape, doc.layers[s].shape)
        XCTAssertEqual(back.layers[p].smart?.source, image)
        XCTAssertEqual(back.layers[t].text?.rtf, Data([1, 2, 3]))
        XCTAssertEqual(back.flattenedBitmap(), doc.flattenedBitmap())
        XCTAssertEqual(back.blockRange(at: 3), 1..<4)
    }

    func testPSDKeepsGroups() throws {
        var doc = makeGrouped()
        doc.layers[3].opacity = 0.5
        doc.layers[3].blendMode = .multiply
        doc.groupLayer(at: 2, name: "Inner")
        doc.layers[3].collapsed = true
        doc.layers[3].visible = false
        let back = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(back.layers.map { $0.name }, ["Background", "A", "B", "Inner", "G"])
        XCTAssertEqual(back.layers.map { $0.isGroup }, [false, false, false, true, true])
        XCTAssertEqual(back.layers[2].parentID, back.layers[3].id)
        XCTAssertEqual(back.layers[3].parentID, back.layers[4].id)
        XCTAssertEqual(back.layers[1].parentID, back.layers[4].id)
        XCTAssertNil(back.layers[0].parentID)
        XCTAssertTrue(back.layers[3].collapsed); XCTAssertFalse(back.layers[3].visible)
        XCTAssertEqual(back.layers[4].blendMode, .multiply)
        XCTAssertEqual(back.layers[4].opacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(back.flattenedBitmap(), doc.flattenedBitmap())
    }

    func testPSDMergesGroupsContainingAdjustments() throws {
        var doc = makeGrouped()
        doc.activeIndex = 2
        doc.addAdjustmentLayer(Adjustment(kind: .invert))
        XCTAssertEqual(doc.layers[3].parentID, doc.layers[4].id)
        let back = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(back.layers.count, 1)
        XCTAssertEqual(back.flattenedBitmap(), doc.flattenedBitmap())
        // A hidden adjustment is simply dropped and the group survives.
        doc.layers[3].visible = false
        let kept = try PSDFile.decode(PSDFile.encode(doc))
        XCTAssertEqual(kept.layers.map { $0.name }, ["Background", "A", "B", "G"])
        XCTAssertEqual(kept.flattenedBitmap(), doc.flattenedBitmap())
    }

    // MARK: Undo memory

    func testHistoryDropsOldStatesOverItsMemoryBudget() {
        var doc = Document(width: 100, height: 100)   // 40 kB per layer bitmap
        let history = History(initial: doc, limit: 1000)
        history.byteLimit = 400_000
        for i in 0..<30 {
            doc.layers[0].bitmap.fill(RGBA(r: UInt8(i), g: 0, b: 0))
            history.push(name: "Fill \(i)", document: doc)
        }
        XCTAssertLessThanOrEqual(history.storedBytes, 400_000)
        XCTAssertEqual(history.entries.count, 10)
        XCTAssertEqual(history.current, doc)
        XCTAssertTrue(history.canUndo)
        // Unchanged layers are shared between states, not counted again.
        var two = Document(width: 100, height: 100)
        two.addLayer()
        let h2 = History(initial: two, limit: 1000)
        for i in 0..<5 {
            two.layers[1].bitmap.fill(RGBA(r: UInt8(i), g: 0, b: 0))
            h2.push(name: "Fill", document: two)
        }
        XCTAssertEqual(h2.storedBytes, 40_000 * 7)   // background once + 6 versions of the top layer
    }

    func testGuidesFollowCanvasResize() {
        var doc = Document(width: 40, height: 40)
        doc.guides = [Guide(vertical: true, position: 10), Guide(vertical: false, position: 20)]
        doc.resizeCanvas(width: 60, height: 50, anchor: .center)
        XCTAssertEqual(doc.guides, [Guide(vertical: true, position: 20), Guide(vertical: false, position: 25)])
    }
}
