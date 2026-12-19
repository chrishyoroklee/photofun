import XCTest
@testable import PhotoFunCore

final class CoreTests: XCTestCase {
    let red = RGBA(r: 255, g: 0, b: 0)
    let blue = RGBA(r: 0, g: 0, b: 255)

    // MARK: Bitmap

    func testFillAndSubscript() {
        var b = Bitmap(width: 4, height: 3, fill: red)
        XCTAssertEqual(b[3, 2], red)
        XCTAssertEqual(b[4, 0], .clear, "out of bounds reads are transparent")
        b[1, 1] = blue
        XCTAssertEqual(b[1, 1], blue)
    }

    func testBlendNormalHalfAlpha() {
        var b = Bitmap(width: 1, height: 1, fill: .white)
        b.fill(RGBA(r: 0, g: 0, b: 0, a: 255), mask: nil, opacity: 0.5)
        let p = b[0, 0]
        XCTAssertEqual(p.a, 255)
        XCTAssertTrue(abs(Int(p.r) - 127) <= 1, "50% black over white should be mid grey, got \(p.r)")
    }

    func testBlendOntoTransparentKeepsColor() {
        var b = Bitmap(width: 1, height: 1)
        b.fill(red, mask: nil, opacity: 0.25)
        XCTAssertEqual(b[0, 0].r, 255)
        XCTAssertTrue(abs(Int(b[0, 0].a) - 64) <= 1)
    }

    func testCropTranslateAndFlip() {
        var b = Bitmap(width: 4, height: 4)
        b[0, 0] = red
        XCTAssertEqual(b.translated(dx: 2, dy: 1)[2, 1], red)
        XCTAssertEqual(b.translated(dx: -1, dy: 0).contentBounds(), nil)
        XCTAssertEqual(b.flippedHorizontally()[3, 0], red)
        XCTAssertEqual(b.flippedVertically()[0, 3], red)
        XCTAssertEqual(b.cropped(to: IntRect(x: -1, y: -1, width: 3, height: 3))[1, 1], red)
    }

    func testRotateQuarterTurns() {
        var b = Bitmap(width: 3, height: 2)
        b[0, 0] = red
        let cw = b.rotated(quarterTurns: 1)
        XCTAssertEqual(cw.width, 2); XCTAssertEqual(cw.height, 3)
        XCTAssertEqual(cw[1, 0], red, "top-left moves to top-right on a clockwise turn")
        XCTAssertEqual(b.rotated(quarterTurns: 2)[2, 1], red)
        XCTAssertEqual(b.rotated(quarterTurns: 3)[0, 2], red)
        XCTAssertEqual(b.rotated(quarterTurns: 1).rotated(quarterTurns: 3), b)
    }

    func testResizePreservesSolidColor() {
        let b = Bitmap(width: 10, height: 10, fill: red)
        for size in [3, 10, 25] {
            let r = b.resized(toWidth: size, height: size)
            XCTAssertEqual(r.width, size)
            XCTAssertEqual(r[0, 0], red)
            XCTAssertEqual(r[size - 1, size - 1], red)
        }
    }

    func testResizeAveragesWhenDownscaling() {
        var b = Bitmap(width: 4, height: 1, fill: .black)
        b[2, 0] = .white; b[3, 0] = .white
        let r = b.resized(toWidth: 1, height: 1)
        XCTAssertTrue(abs(Int(r[0, 0].r) - 127) <= 2, "got \(r[0, 0].r)")
    }

    func testTransformIdentityIsLossless() {
        var b = Bitmap(width: 8, height: 8)
        b[3, 4] = red; b[0, 0] = blue
        XCTAssertEqual(b.transformed(scaleX: 1, scaleY: 1, degrees: 0, pivotX: 4, pivotY: 4), b)
    }

    func testTransformRotate180() {
        var b = Bitmap(width: 8, height: 8)
        b[1, 2] = red
        let r = b.transformed(scaleX: 1, scaleY: 1, degrees: 180, pivotX: 4, pivotY: 4)
        XCTAssertEqual(r[6, 5].r, 255)
        XCTAssertTrue(r[6, 5].a >= 250)
        XCTAssertEqual(r[1, 2].a, 0)
    }

    // MARK: Masks and selections

    func testRectAndCombineModes() {
        let a = Mask.rect(width: 10, height: 10, rect: IntRect(x: 0, y: 0, width: 6, height: 6))
        let b = Mask.rect(width: 10, height: 10, rect: IntRect(x: 4, y: 4, width: 6, height: 6))
        XCTAssertEqual(a.combined(with: b, mode: .add).data.filter { $0 == 255 }.count, 36 + 36 - 4)
        XCTAssertEqual(a.combined(with: b, mode: .subtract).data.filter { $0 == 255 }.count, 32)
        XCTAssertEqual(a.combined(with: b, mode: .intersect).bounds(), IntRect(x: 4, y: 4, width: 2, height: 2))
        XCTAssertEqual(a.inverted().data.filter { $0 == 255 }.count, 64)
        XCTAssertEqual(a.bounds(), IntRect(x: 0, y: 0, width: 6, height: 6))
        XCTAssertTrue(Mask(width: 3, height: 3).isEmpty)
    }

    func testEllipseAreaAndSymmetry() {
        let m = Mask.ellipse(width: 100, height: 100, rect: IntRect(x: 10, y: 20, width: 80, height: 60))
        let area = m.data.reduce(0.0) { $0 + Double($1) / 255 }
        XCTAssertEqual(area, Double.pi * 40 * 30, accuracy: 15)
        XCTAssertEqual(m[50, 50], 255)
        XCTAssertEqual(m[10, 20], 0)
        XCTAssertEqual(m[30, 35], m[69, 64], "point symmetry about the centre")
    }

    func testPolygonArea() {
        let m = Mask.polygon(width: 50, height: 50, points: [(5.0, 5.0), (45.0, 5.0), (5.0, 45.0)])
        let area = m.data.reduce(0.0) { $0 + Double($1) / 255 }
        XCTAssertEqual(area, 800, accuracy: 8)
        XCTAssertEqual(m[10, 10], 255)
        XCTAssertEqual(m[44, 44], 0)
    }

    func testOutlineOfRect() {
        let m = Mask.rect(width: 10, height: 10, rect: IntRect(x: 2, y: 3, width: 4, height: 5))
        let segs = m.outlineSegments()
        XCTAssertEqual(segs.count, 4, "a rectangle outlines as four merged segments")
        let length = segs.reduce(0) { $0 + abs($1.x1 - $1.x0) + abs($1.y1 - $1.y0) }
        XCTAssertEqual(length, 18)
        XCTAssertTrue(segs.contains(OutlineSegment(x0: 2, y0: 3, x1: 6, y1: 3)))
    }

    func testOutlineAtCanvasEdge() {
        let m = Mask(width: 4, height: 4, fill: 255)
        let length = m.outlineSegments().reduce(0) { $0 + abs($1.x1 - $1.x0) + abs($1.y1 - $1.y0) }
        XCTAssertEqual(length, 16)
    }

    func testFeatherSoftensButKeepsMass() {
        let m = Mask.rect(width: 60, height: 60, rect: IntRect(x: 20, y: 20, width: 20, height: 20))
        let f = m.feathered(radius: 3)
        XCTAssertEqual(f[30, 30], 255)
        XCTAssertTrue(f[20, 30] > 90 && f[20, 30] < 165, "edge should be about half, got \(f[20, 30])")
        XCTAssertEqual(f[5, 5], 0)
        let before = m.data.reduce(0) { $0 + Int($1) }, after = f.data.reduce(0) { $0 + Int($1) }
        XCTAssertEqual(Double(after), Double(before), accuracy: Double(before) * 0.02)
    }

    func testExpandAndContract() {
        let m = Mask.rect(width: 30, height: 30, rect: IntRect(x: 10, y: 10, width: 10, height: 10))
        XCTAssertEqual(m.expanded(by: 2).bounds(), IntRect(x: 8, y: 8, width: 14, height: 14))
        XCTAssertEqual(m.expanded(by: -2).bounds(), IntRect(x: 12, y: 12, width: 6, height: 6))
    }

    func testFloodMaskContiguity() {
        var b = Bitmap(width: 9, height: 3, fill: .white)
        for y in 0..<3 { b[4, y] = .black }  // wall splitting the image
        let contiguous = b.floodMask(x: 0, y: 0, tolerance: 10)
        XCTAssertEqual(contiguous.data.filter { $0 == 255 }.count, 12)
        XCTAssertEqual(contiguous[5, 0], 0)
        let global = b.floodMask(x: 0, y: 0, tolerance: 10, contiguous: false)
        XCTAssertEqual(global.data.filter { $0 == 255 }.count, 24)
    }

    func testFloodMaskTolerance() {
        var b = Bitmap(width: 3, height: 1, fill: RGBA(r: 100, g: 100, b: 100))
        b[1, 0] = RGBA(r: 120, g: 100, b: 100)
        b[2, 0] = RGBA(r: 200, g: 100, b: 100)
        XCTAssertEqual(b.floodMask(x: 0, y: 0, tolerance: 10).data, [255, 0, 0])
        XCTAssertEqual(b.floodMask(x: 0, y: 0, tolerance: 30).data, [255, 255, 0])
    }

    func testFloodFillComplexShape() {
        // A spiral-ish maze must be completely filled by the scanline algorithm.
        let w = 21, h = 21
        var b = Bitmap(width: w, height: h, fill: .white)
        for i in 2..<19 { b[i, 2] = .black; b[18, i] = .black; b[i, 18] = .black }
        for i in 6..<19 { b[2, i] = .black }
        let m = b.floodMask(x: 0, y: 0, tolerance: 0)
        // Reference: simple BFS.
        var seen = [Bool](repeating: false, count: w * h)
        var queue = [(0, 0)]
        seen[0] = true
        var count = 0
        while let (x, y) = queue.popLast() {
            count += 1
            for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
            where nx >= 0 && ny >= 0 && nx < w && ny < h && !seen[ny * w + nx] && b[nx, ny] == .white {
                seen[ny * w + nx] = true
                queue.append((nx, ny))
            }
        }
        XCTAssertEqual(m.data.filter { $0 == 255 }.count, count)
        XCTAssertEqual(m[10, 10], 255, "the inside is reachable through the gap")
    }

    // MARK: Layers and compositing

    func testCompositeNormalAndOpacity() {
        var doc = Document(width: 2, height: 1, background: .white)
        doc.addLayer()
        doc.layers[1].bitmap[0, 0] = .black
        doc.layers[1].opacity = 0.5
        let out = doc.flattenedBitmap()
        XCTAssertTrue(abs(Int(out[0, 0].r) - 127) <= 1)
        XCTAssertEqual(out[1, 0], .white)
        doc.layers[1].visible = false
        XCTAssertEqual(doc.flattenedBitmap()[0, 0], .white)
    }

    func testBlendModes() {
        func blend(_ mode: BlendMode, _ backdrop: UInt8, _ source: UInt8) -> Int {
            var doc = Document(width: 1, height: 1, background: RGBA(r: backdrop, g: backdrop, b: backdrop))
            doc.addLayer()
            doc.layers[1].bitmap[0, 0] = RGBA(r: source, g: source, b: source)
            doc.layers[1].blendMode = mode
            return Int(doc.flattenedBitmap()[0, 0].r)
        }
        XCTAssertEqual(blend(.multiply, 128, 128), 64, accuracy: 1)
        XCTAssertEqual(blend(.screen, 128, 128), 192, accuracy: 1)
        XCTAssertEqual(blend(.darken, 50, 200), 50)
        XCTAssertEqual(blend(.lighten, 50, 200), 200)
        XCTAssertEqual(blend(.difference, 200, 50), 150, accuracy: 1)
        XCTAssertEqual(blend(.add, 200, 100), 255)
        XCTAssertEqual(blend(.overlay, 64, 128), 64, accuracy: 2)
        XCTAssertEqual(blend(.hardLight, 128, 64), 64, accuracy: 2)
        XCTAssertEqual(blend(.softLight, 128, 128), 128, accuracy: 2)
        XCTAssertEqual(blend(.colorDodge, 100, 255), 255)
        XCTAssertEqual(blend(.colorBurn, 100, 0), 0)
        XCTAssertEqual(blend(.exclusion, 255, 255), 0, accuracy: 1)
        for mode in BlendMode.allCases {
            XCTAssertEqual(blend(mode, 0, 0), mode == .colorBurn ? 0 : 0, "black on black stays black in \(mode)")
        }
    }

    func testBlendModeOverTransparentBackdropIsNormal() {
        var doc = Document(width: 1, height: 1, background: nil)
        doc.addLayer()
        doc.layers[1].bitmap[0, 0] = red
        doc.layers[1].blendMode = .multiply
        XCTAssertEqual(doc.flattenedBitmap()[0, 0], red)
    }

    func testPartialCompositeMatchesFull() {
        var doc = Document(width: 16, height: 16, background: .white)
        doc.addLayer()
        doc.layers[1].bitmap.fill(red, mask: Mask.ellipse(width: 16, height: 16, rect: IntRect(x: 2, y: 2, width: 12, height: 12)))
        doc.layers[1].blendMode = .multiply
        let full = doc.flattenedBitmap()
        var partial = Bitmap(width: 16, height: 16, fill: blue)  // stale contents
        doc.composite(into: &partial, rect: IntRect(x: 4, y: 4, width: 8, height: 8))
        XCTAssertEqual(partial.cropped(to: IntRect(x: 4, y: 4, width: 8, height: 8)),
                       full.cropped(to: IntRect(x: 4, y: 4, width: 8, height: 8)))
        XCTAssertEqual(partial[0, 0], blue, "pixels outside the rect are untouched")
    }

    func testSampleColorMatchesComposite() {
        var doc = Document(width: 4, height: 4, background: RGBA(r: 200, g: 100, b: 50))
        doc.addLayer()
        doc.layers[1].bitmap.fill(RGBA(r: 10, g: 200, b: 90, a: 180))
        doc.layers[1].blendMode = .overlay
        doc.layers[1].opacity = 0.7
        let flat = doc.flattenedBitmap()[2, 2], sampled = doc.sampleColor(x: 2, y: 2)
        XCTAssertEqual(Int(flat.r), Int(sampled.r), accuracy: 1)
        XCTAssertEqual(Int(flat.g), Int(sampled.g), accuracy: 1)
        XCTAssertEqual(Int(flat.b), Int(sampled.b), accuracy: 1)
    }

    func testLayerManagement() {
        var doc = Document(width: 4, height: 4)
        XCTAssertFalse(doc.deleteLayer(at: 0), "the last layer cannot be deleted")
        doc.addLayer()
        doc.addLayer()
        XCTAssertEqual(doc.layers.map { $0.name }, ["Background", "Layer 2", "Layer 3"])
        XCTAssertEqual(doc.activeIndex, 2)
        XCTAssertTrue(doc.moveLayer(from: 2, to: 0))
        XCTAssertEqual(doc.layers.map { $0.name }, ["Layer 3", "Background", "Layer 2"])
        XCTAssertEqual(doc.duplicateLayer(at: 0), 1)
        XCTAssertEqual(doc.layers[1].name, "Layer 3 copy")
        XCTAssertTrue(doc.deleteLayer(at: 1))
        XCTAssertEqual(doc.layers.count, 3)
        XCTAssertTrue(doc.activeIndex < doc.layers.count)
    }

    func testMergeDownAndFlattenPreserveAppearance() {
        var doc = Document(width: 8, height: 8, background: RGBA(r: 90, g: 140, b: 200))
        doc.addLayer()
        doc.layers[1].bitmap.fill(red, mask: Mask.rect(width: 8, height: 8, rect: IntRect(x: 0, y: 0, width: 5, height: 5)))
        doc.layers[1].opacity = 0.6
        doc.addLayer()
        doc.layers[2].bitmap.fill(RGBA(r: 20, g: 220, b: 40, a: 128), mask: nil)
        // Normal-mode merges are exactly appearance preserving ("over" is associative).
        let before = doc.flattenedBitmap()
        var merged = doc
        XCTAssertTrue(merged.mergeDown(at: 2))
        XCTAssertEqual(merged.layers.count, 2)
        assertClose(merged.flattenedBitmap(), before, tolerance: 2)
        doc.layers[2].blendMode = .screen
        let before2 = doc.flattenedBitmap()
        var flat = doc
        flat.flatten()
        XCTAssertEqual(flat.layers.count, 1)
        XCTAssertEqual(flat.flattenedBitmap(), before2)
        XCTAssertFalse(doc.mergeDown(at: 0))
    }

    func testCanvasOperations() {
        var doc = Document(width: 6, height: 4, background: nil)
        doc.layers[0].bitmap[0, 0] = red
        var rotated = doc
        rotated.rotate(quarterTurns: 1)
        XCTAssertEqual(rotated.width, 4); XCTAssertEqual(rotated.height, 6)
        XCTAssertEqual(rotated.layers[0].bitmap[3, 0], red)

        var cropped = doc
        cropped.selection = Mask(width: 6, height: 4, fill: 255)
        cropped.crop(to: IntRect(x: 0, y: 0, width: 2, height: 2))
        XCTAssertEqual(cropped.width, 2)
        XCTAssertNil(cropped.selection, "geometry changes drop the selection")
        XCTAssertEqual(cropped.layers[0].bitmap[0, 0], red)

        var bigger = doc
        bigger.resizeCanvas(width: 10, height: 8, anchor: .center)
        XCTAssertEqual(bigger.layers[0].bitmap[2, 2], red)
        var anchored = doc
        anchored.resizeCanvas(width: 10, height: 8, anchor: .bottomRight)
        XCTAssertEqual(anchored.layers[0].bitmap[4, 4], red)

        var scaled = doc
        scaled.resizeImage(width: 12, height: 8)
        XCTAssertEqual(scaled.layers[0].bitmap.width, 12)
        XCTAssertEqual(scaled.layers[0].bitmap[0, 0].r, 255)
    }

    func testModifyActiveLayerRespectsSelection() {
        var doc = Document(width: 4, height: 1, background: .white)
        doc.selection = Mask.rect(width: 4, height: 1, rect: IntRect(x: 0, y: 0, width: 2, height: 1))
        doc.modifyActiveLayer { $0.invert() }
        XCTAssertEqual(doc.layers[0].bitmap[0, 0], .black)
        XCTAssertEqual(doc.layers[0].bitmap[3, 0], .white)
    }

    func testCopyCutPaste() {
        var doc = Document(width: 10, height: 10, background: .white)
        doc.layers[0].bitmap[4, 4] = red
        doc.selection = Mask.rect(width: 10, height: 10, rect: IntRect(x: 3, y: 3, width: 3, height: 3))
        let copied = doc.copySelection()!
        XCTAssertEqual(copied.x, 3); XCTAssertEqual(copied.bitmap.width, 3)
        XCTAssertEqual(copied.bitmap[1, 1], red)
        doc.clearSelection()
        XCTAssertEqual(doc.layers[0].bitmap[4, 4].a, 0)
        XCTAssertEqual(doc.layers[0].bitmap[0, 0], .white)
        doc.paste(copied.bitmap, atX: 0, y: 0)
        XCTAssertEqual(doc.layers.count, 2)
        XCTAssertEqual(doc.activeLayer.bitmap[1, 1], red)
        doc.paste(copied.bitmap)
        XCTAssertEqual(doc.activeLayer.bitmap[4, 4], red, "default paste is centred")
    }

    // MARK: Painting

    func testHardBrushStroke() {
        let base = Bitmap(width: 60, height: 30, fill: .white)
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 10, hardness: 1, opacity: 1), kind: .paint(.black))
        var dirty = stroke.begin(x: 10, y: 15)
        dirty = dirty.union(stroke.move(toX: 50, y: 15))
        stroke.apply(to: &target, rect: dirty, selection: nil)
        XCTAssertEqual(target[30, 15], .black, "stroke is continuous along the path")
        XCTAssertEqual(target[30, 12], .black)
        XCTAssertEqual(target[30, 5], .white)
        XCTAssertEqual(target[58, 15], .white)
        XCTAssertTrue(dirty.width >= 50 && dirty.height >= 10)
    }

    func testStrokeOpacityDoesNotBuildUp() {
        let base = Bitmap(width: 60, height: 30, fill: .white)
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 12, hardness: 1, opacity: 0.5), kind: .paint(.black))
        var dirty = stroke.begin(x: 10, y: 15)
        for x in stride(from: 11.0, through: 50.0, by: 1.0) { dirty = dirty.union(stroke.move(toX: x, y: 15)) }
        stroke.apply(to: &target, rect: dirty, selection: nil)
        XCTAssertTrue(abs(Int(target[30, 15].r) - 127) <= 2, "overlapping dabs stay at 50%, got \(target[30, 15].r)")
    }

    func testSoftBrushFallsOff() {
        let base = Bitmap(width: 60, height: 60)
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 40, hardness: 0, opacity: 1), kind: .paint(red))
        let dirty = stroke.begin(x: 30, y: 30)
        stroke.apply(to: &target, rect: dirty, selection: nil)
        XCTAssertTrue(target[30, 30].a > 245)
        XCTAssertTrue(target[40, 30].a < target[33, 30].a)
        XCTAssertTrue(target[48, 30].a < 30)
    }

    func testEraserAndSelectionClip() {
        let base = Bitmap(width: 40, height: 20, fill: red)
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 10, hardness: 1), kind: .erase)
        var dirty = stroke.begin(x: 5, y: 10)
        dirty = dirty.union(stroke.move(toX: 35, y: 10))
        let selection = Mask.rect(width: 40, height: 20, rect: IntRect(x: 0, y: 0, width: 20, height: 20))
        stroke.apply(to: &target, rect: dirty, selection: selection)
        XCTAssertEqual(target[10, 10].a, 0)
        XCTAssertEqual(target[30, 10], red, "outside the selection is protected")
    }

    func testCloneStamp() {
        var base = Bitmap(width: 40, height: 20, fill: .white)
        base[5, 10] = red
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 6, hardness: 1), kind: .clone(dx: -20, dy: 0))
        let dirty = stroke.begin(x: 25.5, y: 10.5)
        stroke.apply(to: &target, rect: dirty, selection: nil)
        XCTAssertEqual(target[25, 10], red)
        XCTAssertEqual(target[5, 10], red)
    }

    func testPencilIsAliased() {
        let base = Bitmap(width: 20, height: 20)
        var target = base
        var stroke = StrokeSession(base: base, settings: BrushSettings(size: 7, hardness: 1, antialiased: false), kind: .paint(.black))
        let dirty = stroke.begin(x: 10, y: 10)
        stroke.apply(to: &target, rect: dirty, selection: nil)
        XCTAssertTrue(target.data.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 0 || $0.element == 255 })
    }

    func testGradient() {
        var b = Bitmap(width: 101, height: 3)
        b.drawGradient(from: .black, to: .white, x0: 0, y0: 0, x1: 101, y1: 0)
        XCTAssertTrue(b[0, 1].r < 5)
        XCTAssertTrue(abs(Int(b[50, 1].r) - 127) <= 3)
        XCTAssertTrue(b[100, 1].r > 250)
        var radial = Bitmap(width: 21, height: 21)
        radial.drawGradient(from: red, to: .clear, x0: 10.5, y0: 10.5, x1: 20.5, y1: 10.5, shape: .radial)
        XCTAssertTrue(radial[10, 10].a > 240)
        XCTAssertEqual(radial[5, 10].r, 255, "fading to transparent keeps the hue")
        XCTAssertTrue(radial[0, 0].a == 0)
    }

    func testShapes() {
        let filled = Mask.shape(.rectangle, width: 20, height: 20, x0: 2, y0: 2, x1: 12, y1: 12, filled: true, strokeWidth: 2)
        XCTAssertEqual(filled.data.filter { $0 == 255 }.count, 100)
        let outline = Mask.shape(.rectangle, width: 20, height: 20, x0: 12, y0: 12, x1: 2, y1: 2, filled: false, strokeWidth: 2)
        XCTAssertEqual(outline.data.filter { $0 == 255 }.count, 100 - 36)
        XCTAssertEqual(outline[7, 7], 0)
        let line = Mask.shape(.line, width: 20, height: 20, x0: 2, y0: 10, x1: 18, y1: 10, filled: true, strokeWidth: 4)
        XCTAssertEqual(line[10, 10], 255)
        XCTAssertEqual(line[10, 5], 0)
    }

    // MARK: Adjustments and filters

    func testAdjustments() {
        var b = Bitmap(width: 1, height: 1, fill: RGBA(r: 100, g: 150, b: 200))
        b.invert()
        XCTAssertEqual(b[0, 0], RGBA(r: 155, g: 105, b: 55))

        var same = Bitmap(width: 1, height: 1, fill: RGBA(r: 100, g: 150, b: 200))
        same.adjustBrightnessContrast(brightness: 0, contrast: 0)
        same.adjustLevels(black: 0, white: 255, gamma: 1)
        same.adjustHueSaturation(hue: 0, saturation: 0, lightness: 0)
        same.adjustColorBalance(red: 0, green: 0, blue: 0)
        assertClose(same, Bitmap(width: 1, height: 1, fill: RGBA(r: 100, g: 150, b: 200)), tolerance: 1)

        var bright = Bitmap(width: 1, height: 1, fill: RGBA(r: 100, g: 100, b: 100))
        bright.adjustBrightnessContrast(brightness: 20, contrast: 0)
        XCTAssertEqual(Int(bright[0, 0].r), 125, accuracy: 2)

        var gray = Bitmap(width: 1, height: 1, fill: RGBA(r: 255, g: 0, b: 0))
        gray.desaturate()
        XCTAssertEqual(gray[0, 0].r, gray[0, 0].g)
        XCTAssertEqual(Int(gray[0, 0].r), 76, accuracy: 1)

        var hue = Bitmap(width: 1, height: 1, fill: RGBA(r: 255, g: 0, b: 0))
        hue.adjustHueSaturation(hue: 120, saturation: 0, lightness: 0)
        assertClose(hue, Bitmap(width: 1, height: 1, fill: RGBA(r: 0, g: 255, b: 0)), tolerance: 2)

        var unsat = Bitmap(width: 1, height: 1, fill: RGBA(r: 200, g: 40, b: 40))
        unsat.adjustHueSaturation(hue: 0, saturation: -100, lightness: 0)
        XCTAssertEqual(unsat[0, 0].r, unsat[0, 0].b)

        var levels = Bitmap(width: 3, height: 1)
        levels[0, 0] = RGBA(r: 50, g: 50, b: 50); levels[1, 0] = RGBA(r: 125, g: 125, b: 125); levels[2, 0] = RGBA(r: 200, g: 200, b: 200)
        levels.adjustLevels(black: 50, white: 200, gamma: 1)
        XCTAssertEqual(levels[0, 0].r, 0); XCTAssertEqual(levels[2, 0].r, 255)
        XCTAssertEqual(Int(levels[1, 0].r), 127, accuracy: 2)

        var th = Bitmap(width: 2, height: 1)
        th[0, 0] = RGBA(r: 100, g: 100, b: 100); th[1, 0] = RGBA(r: 160, g: 160, b: 160)
        th.threshold(level: 128)
        XCTAssertEqual(th[0, 0], .black); XCTAssertEqual(th[1, 0], .white)

        var post = Bitmap(width: 2, height: 1)
        post[0, 0] = RGBA(r: 100, g: 100, b: 100); post[1, 0] = RGBA(r: 160, g: 160, b: 160)
        post.posterize(levels: 2)
        XCTAssertEqual(post[0, 0], .black); XCTAssertEqual(post[1, 0], .white)
    }

    func testHSLRoundTrip() {
        for (r, g, b) in [(0.2, 0.4, 0.9), (1.0, 1.0, 1.0), (0.0, 0.0, 0.0), (0.9, 0.1, 0.5), (0.3, 0.3, 0.3)] as [(Float, Float, Float)] {
            let (h, s, l) = rgbToHSL(r, g, b)
            let (r2, g2, b2) = hslToRGB(h, s, l)
            XCTAssertEqual(r, r2, accuracy: 0.002); XCTAssertEqual(g, g2, accuracy: 0.002); XCTAssertEqual(b, b2, accuracy: 0.002)
        }
    }

    func testBlurPreservesFlatColorAndSpreadsEdges() {
        var flat = Bitmap(width: 20, height: 20, fill: RGBA(r: 10, g: 200, b: 90))
        flat.gaussianBlur(radius: 4)
        assertClose(flat, Bitmap(width: 20, height: 20, fill: RGBA(r: 10, g: 200, b: 90)), tolerance: 1)

        var edge = Bitmap(width: 40, height: 10, fill: .black)
        edge.fill(.white, mask: Mask.rect(width: 40, height: 10, rect: IntRect(x: 20, y: 0, width: 20, height: 10)))
        edge.gaussianBlur(radius: 3)
        XCTAssertTrue(edge[2, 5].r < 5 && edge[37, 5].r > 250)
        XCTAssertTrue(edge[19, 5].r > 60 && edge[19, 5].r < 127 && edge[20, 5].r > 127)

        // A lone opaque pixel on transparency must keep its colour as it spreads.
        var dot = Bitmap(width: 21, height: 21)
        dot[10, 10] = red
        dot.gaussianBlur(radius: 2)
        XCTAssertTrue(dot[12, 10].a > 0 && dot[12, 10].a < 255)
        XCTAssertTrue(dot[12, 10].r > 240 && dot[12, 10].g < 15)
    }

    func testOtherFilters() {
        var flat = Bitmap(width: 8, height: 8, fill: RGBA(r: 120, g: 60, b: 30))
        flat.sharpen()
        XCTAssertEqual(flat[4, 4], RGBA(r: 120, g: 60, b: 30), "sharpening a flat area is a no-op")
        flat.findEdges()
        XCTAssertEqual(flat[4, 4], .black)

        var px = Bitmap(width: 4, height: 4, fill: .black)
        px[0, 0] = .white; px[1, 0] = .white
        px.pixelate(cellSize: 2)
        XCTAssertEqual(Int(px[0, 0].r), 127, accuracy: 2)
        XCTAssertEqual(px[1, 1], px[0, 0])
        XCTAssertEqual(px[2, 2], .black)

        var noisy = Bitmap(width: 16, height: 16, fill: RGBA(r: 128, g: 128, b: 128))
        noisy.addNoise(amount: 20, monochrome: true, seed: 7)
        XCTAssertTrue(Set(noisy.data).count > 10)
        XCTAssertTrue((0..<256).allSatisfy { noisy.data[$0 * 4] == noisy.data[$0 * 4 + 1] })
        XCTAssertTrue(noisy.data.enumerated().allSatisfy { $0.offset % 4 == 3 || abs(Int($0.element) - 128) <= 52 })
        let mean = (0..<256).reduce(0) { $0 + Int(noisy.data[$1 * 4]) } / 256
        XCTAssertEqual(mean, 128, accuracy: 8)

        var usm = Bitmap(width: 20, height: 4, fill: RGBA(r: 100, g: 100, b: 100))
        usm.fill(RGBA(r: 150, g: 150, b: 150), mask: Mask.rect(width: 20, height: 4, rect: IntRect(x: 10, y: 0, width: 10, height: 4)))
        usm.unsharpMask(amount: 1, radius: 2)
        XCTAssertTrue(usm[9, 2].r < 100 && usm[10, 2].r > 150, "edges overshoot")
        XCTAssertEqual(usm[1, 2].r, 100)

        var mb = Bitmap(width: 21, height: 5, fill: .black)
        mb[10, 2] = .white
        mb.motionBlur(distance: 6, angle: 0)
        XCTAssertTrue(mb[12, 2].r > 0 && mb[10, 1].r == 0)
    }

    // MARK: History and file format

    func testHistory() {
        var doc = Document(width: 2, height: 2)
        let history = History(initial: doc, limit: 3)
        XCTAssertFalse(history.canUndo)
        doc.layers[0].bitmap[0, 0] = red
        history.push(name: "Paint", document: doc)
        doc.addLayer()
        history.push(name: "New Layer", document: doc)
        XCTAssertEqual(history.undoName, "New Layer")
        XCTAssertEqual(history.undo()?.layers.count, 1)
        XCTAssertEqual(history.redoName, "New Layer")
        XCTAssertEqual(history.undo()?.layers[0].bitmap[0, 0], .white)
        XCTAssertNil(history.undo())
        XCTAssertEqual(history.redo()?.layers[0].bitmap[0, 0], red)
        history.push(name: "Branch", document: doc)
        XCTAssertFalse(history.canRedo, "pushing discards the redo tail")
        history.push(name: "A", document: doc)
        history.push(name: "B", document: doc)
        XCTAssertEqual(history.entries.count, 3, "history is capped")
        XCTAssertEqual(history.jump(to: 0)?.width, 2)
        XCTAssertEqual(history.index, 0)
    }

    func testPackBitsRoundTrip() {
        let cases: [[UInt8]] = [
            [], [1], [1, 1], [1, 1, 1], [1, 2, 3, 4], Array(repeating: 9, count: 1000),
            [1, 2, 2, 2, 3, 3, 4, 4, 4, 4, 5], (0..<700).map { UInt8($0 % 251) },
            (0..<900).map { UInt8(($0 / 7) % 3) },
        ]
        for c in cases {
            let packed = DocumentFile.packBits(c)
            XCTAssertEqual(DocumentFile.unpackBits(packed[...], expectedCount: c.count), c)
        }
        XCTAssertTrue(DocumentFile.packBits(Array(repeating: 9, count: 1000)).count < 20)
    }

    func testDocumentFileRoundTrip() throws {
        var doc = Document(width: 33, height: 17, background: .white)
        doc.addLayer(name: "Ünïcode ✓")
        doc.layers[1].bitmap.drawGradient(from: red, to: .clear, x0: 0, y0: 0, x1: 33, y1: 17)
        doc.layers[1].opacity = 0.42
        doc.layers[1].blendMode = .softLight
        doc.addLayer()
        doc.layers[2].visible = false
        doc.layers[2].locked = true
        doc.activeIndex = 1
        let data = try DocumentFile.encode(doc)
        let loaded = try DocumentFile.decode(data)
        XCTAssertEqual(loaded.width, 33); XCTAssertEqual(loaded.height, 17)
        XCTAssertEqual(loaded.layers, doc.layers)
        XCTAssertEqual(loaded.activeIndex, 1)
        XCTAssertTrue(data.count < 33 * 17 * 4 * 2, "flat layers compress")
    }

    func testDocumentFileRejectsGarbage() {
        XCTAssertThrowsError(try DocumentFile.decode(Data([1, 2, 3]))) {
            XCTAssertEqual($0 as? DocumentFile.FormatError, .notAPhotoFunFile)
        }
        let good = try! DocumentFile.encode(Document(width: 8, height: 8))
        XCTAssertThrowsError(try DocumentFile.decode(good.prefix(good.count - 5)))
        var badVersion = good
        badVersion[4] = 99
        XCTAssertThrowsError(try DocumentFile.decode(badVersion)) {
            XCTAssertEqual($0 as? DocumentFile.FormatError, .unsupportedVersion(99))
        }
    }

    // MARK: Helpers

    func assertClose(_ a: Bitmap, _ b: Bitmap, tolerance: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.width, b.width, file: file, line: line)
        XCTAssertEqual(a.height, b.height, file: file, line: line)
        guard a.data.count == b.data.count else { return }
        var worst = 0
        for i in 0..<a.data.count { worst = max(worst, abs(Int(a.data[i]) - Int(b.data[i]))) }
        XCTAssertTrue(worst <= tolerance, "bitmaps differ by up to \(worst)", file: file, line: line)
    }
}
