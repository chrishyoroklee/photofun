import XCTest
@testable import PhotoFunCore

/// Colour picker conversions, click-to-select layer picking and merge visible.
final class PickingTests: XCTestCase {
    let red = RGBA(r: 255, g: 0, b: 0), green = RGBA(r: 0, g: 255, b: 0), blue = RGBA(r: 0, g: 0, b: 255)

    func solid(_ w: Int, _ h: Int, _ c: RGBA, in rect: IntRect) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        b.fill(c, mask: Mask.rect(width: w, height: h, rect: rect))
        return b
    }

    func testHexRoundTrip() {
        XCTAssertEqual(RGBA(r: 255, g: 136, b: 0).hex, "FF8800")
        XCTAssertEqual(RGBA(hex: "#FF8800"), RGBA(r: 255, g: 136, b: 0))
        XCTAssertEqual(RGBA(hex: "ff8800"), RGBA(r: 255, g: 136, b: 0))
        XCTAssertEqual(RGBA(hex: " #f80 "), RGBA(r: 255, g: 136, b: 0))
        XCTAssertEqual(RGBA(hex: "000"), .black)
        XCTAssertNil(RGBA(hex: "#FF88"))
        XCTAssertNil(RGBA(hex: "GG0000"))
        XCTAssertNil(RGBA(hex: ""))
    }

    func testHSBConversions() {
        XCTAssertEqual(RGBA(hue: 0, saturation: 1, brightness: 1), red)
        XCTAssertEqual(RGBA(hue: 1.0 / 3, saturation: 1, brightness: 1), green)
        XCTAssertEqual(RGBA(hue: 2.0 / 3, saturation: 1, brightness: 1), blue)
        XCTAssertEqual(RGBA(hue: 0.4, saturation: 0, brightness: 1), .white)
        XCTAssertEqual(RGBA(hue: 0.4, saturation: 1, brightness: 0), .black)
        let orange = RGBA(r: 255, g: 136, b: 0).hsb
        XCTAssertEqual(orange.h * 360, 32, accuracy: 0.01)
        XCTAssertEqual(orange.s, 1, accuracy: 0.001)
        XCTAssertEqual(orange.b, 1, accuracy: 0.001)
        // Every colour survives RGB → HSB → RGB.
        for r in stride(from: 0, through: 255, by: 51) {
            for g in stride(from: 0, through: 255, by: 51) {
                for b in stride(from: 0, through: 255, by: 51) {
                    let c = RGBA(r: UInt8(r), g: UInt8(g), b: UInt8(b))
                    let v = c.hsb
                    XCTAssertEqual(RGBA(hue: v.h, saturation: v.s, brightness: v.b), c)
                }
            }
        }
    }

    func testClickPicksTopmostLayerWithPixels() {
        var doc = Document(width: 100, height: 100, background: .white)
        let lower = doc.addLayer(name: "lower", bitmap: solid(100, 100, red, in: IntRect(x: 10, y: 10, width: 40, height: 40)))
        let upper = doc.addLayer(name: "upper", bitmap: solid(100, 100, blue, in: IntRect(x: 30, y: 30, width: 40, height: 40)))
        doc.packInactiveLayers()
        XCTAssertEqual(doc.layerIndex(atX: 15, y: 15), lower)
        XCTAssertEqual(doc.layerIndex(atX: 40, y: 40), upper)
        XCTAssertEqual(doc.layerIndex(atX: 90, y: 90), 0)
        XCTAssertNil(doc.layerIndex(atX: 200, y: 5))

        // Hidden layers and masked-out areas are clicked through.
        doc.layers[upper].visible = false
        XCTAssertEqual(doc.layerIndex(atX: 40, y: 40), lower)
        doc.layers[upper].visible = true
        doc.layers[upper].mask = Mask.rect(width: 100, height: 100, rect: IntRect(x: 50, y: 30, width: 20, height: 40))
        XCTAssertEqual(doc.layerIndex(atX: 40, y: 40), lower)
        XCTAssertEqual(doc.layerIndex(atX: 60, y: 40), upper)

        // A hidden group hides its members from clicks too.
        doc.layers[upper].mask = nil
        doc.activeIndex = upper
        let group = doc.groupLayer(at: upper)!
        doc.layers[group].visible = false
        XCTAssertEqual(doc.layerIndex(atX: 40, y: 40), lower)
    }

    func testTextIsPickedAnywhereInItsBox() {
        var doc = Document(width: 100, height: 100, background: .white)
        // Two separate strokes, as letters would be, with a gap between them.
        var glyphs = solid(100, 100, .black, in: IntRect(x: 20, y: 20, width: 5, height: 20))
        glyphs.fill(.black, mask: Mask.rect(width: 100, height: 100, rect: IntRect(x: 50, y: 20, width: 5, height: 20)))
        let text = doc.addLayer(name: "text", bitmap: glyphs)
        doc.layers[text].text = TextContent(string: "ll", fontSize: 20, color: .black, x: 20, y: 20)
        XCTAssertEqual(doc.layerIndex(atX: 35, y: 30), text)
        XCTAssertEqual(doc.layerIndex(atX: 80, y: 30), 0)
        // The same pixels without text content only respond where they are painted.
        doc.layers[text].text = nil
        XCTAssertEqual(doc.layerIndex(atX: 35, y: 30), 0)
        XCTAssertEqual(doc.layerIndex(atX: 22, y: 30), text)
    }

    func testMergeVisibleKeepsHiddenLayers() {
        var doc = Document(width: 60, height: 60, background: .white)
        let a = doc.addLayer(name: "a", bitmap: solid(60, 60, red, in: IntRect(x: 0, y: 0, width: 30, height: 30)))
        let hidden = doc.addLayer(name: "hidden", bitmap: solid(60, 60, green, in: IntRect(x: 0, y: 0, width: 60, height: 60)))
        doc.layers[hidden].visible = false
        _ = doc.addLayer(name: "b", bitmap: solid(60, 60, blue, in: IntRect(x: 30, y: 30, width: 30, height: 30)))
        XCTAssertEqual(a, 1)
        let before = doc.flattenedBitmap()
        XCTAssertTrue(doc.mergeVisible())
        XCTAssertEqual(doc.layers.count, 2)
        XCTAssertEqual(doc.layers.map { $0.name }, ["Merged", "hidden"])
        XCTAssertEqual(doc.activeIndex, 0)
        XCTAssertFalse(doc.layers[1].visible)
        XCTAssertEqual(doc.flattenedBitmap(), before)
        XCTAssertEqual(Set(doc.layers.map { $0.id }).count, 2)
        // Nothing to merge with a single visible layer.
        XCTAssertFalse(doc.mergeVisible())
    }

    func testMergeVisibleWithGroups() {
        var doc = Document(width: 40, height: 40, background: .white)
        let inner = doc.addLayer(name: "inner", bitmap: solid(40, 40, red, in: IntRect(x: 0, y: 0, width: 20, height: 20)))
        let group = doc.groupLayer(at: inner)!
        let hiddenInner = doc.addLayer(name: "hidden inner", bitmap: solid(40, 40, green, in: IntRect(x: 0, y: 0, width: 40, height: 40)))
        doc.layers[hiddenInner].visible = false
        _ = group
        let before = doc.flattenedBitmap()
        XCTAssertTrue(doc.mergeVisible())
        XCTAssertEqual(doc.flattenedBitmap(), before)
        XCTAssertTrue(doc.layers.contains { $0.name == "hidden inner" })
        XCTAssertTrue(doc.layers.contains { $0.name == "Merged" && $0.parentID == nil })
        // Structure stays valid: every group link points at a group above the layer.
        for i in doc.layers.indices {
            if let p = doc.layers[i].parentID {
                XCTAssertTrue(doc.layers[(i + 1)...].contains { $0.id == p && $0.isGroup })
            }
        }
    }
}
