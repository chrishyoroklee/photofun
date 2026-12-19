import XCTest
@testable import PhotoFunCore

/// Timings on a full-size photo. Run with PHOTOFUN_BENCH=1 in release mode:
///   PHOTOFUN_BENCH=1 swift test -c release --filter BenchmarkTests
final class BenchmarkTests: XCTestCase {
    func testLargePhotoTimings() throws {
        guard ProcessInfo.processInfo.environment["PHOTOFUN_BENCH"] != nil else { throw XCTSkip("set PHOTOFUN_BENCH to run") }
        let w = 6000, h = 4000   // 24 megapixels
        func time<T>(_ label: String, _ body: () -> T) -> T {
            let start = Date()
            let result = body()
            print(String(format: "BENCH %-34@ %7.0f ms", label as NSString, Date().timeIntervalSince(start) * 1000))
            return result
        }
        var photo = Bitmap(width: w, height: h)
        time("make test photo") {
            photo.data.withUnsafeMutableBufferPointer { p in
                for y in 0..<h { for x in 0..<w {
                    let i = (y * w + x) * 4
                    p[i] = UInt8(truncatingIfNeeded: x / 24 + (x * 7 + y * 3) % 17)
                    p[i + 1] = UInt8(truncatingIfNeeded: y / 16 + (x * 5 + y * 11) % 13)
                    p[i + 2] = UInt8(truncatingIfNeeded: (x + y) / 40)
                    p[i + 3] = 255
                } }
            }
        }
        var doc = Document(bitmap: photo)
        doc.addAdjustmentLayer(Adjustment.curves(master: [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 150), CurvePoint(x: 255, y: 255)]))
        doc.addLayer()
        var out = Bitmap(width: w, height: h)
        time("full composite (3 layers)") { doc.composite(into: &out) }
        // One brush stroke of 30 segments with a 60 px brush, updating the screen after each.
        var session = StrokeSession(base: doc.layers[2].bitmap, settings: BrushSettings(size: 60, hardness: 0.5), kind: .paint(.black))
        var tApply = 0.0, tComp = 0.0, tDab = 0.0
        defer { print("BENCH split dab \(tDab) apply \(tApply) composite \(tComp)") }
        time("brush stroke, 30 updates") {
            var dirty = session.begin(x: 1000, y: 1000)
            for i in 1...30 {
                let t0 = Date()
                dirty = dirty.union(session.move(toX: 1000 + Double(i) * 20, y: 1000 + Double(i) * 8))
                let t1 = Date()
                session.apply(to: &doc.layers[2].bitmap, rect: dirty, selection: nil)
                let t2 = Date()
                doc.composite(into: &out, rect: dirty)
                tDab += t1.timeIntervalSince(t0); tApply += t2.timeIntervalSince(t1); tComp += Date().timeIntervalSince(t2)
                dirty = .zero
            }
        }
        time("curves on the photo") { doc.layers[0].bitmap.adjustCurves(master: [CurvePoint(x: 0, y: 10), CurvePoint(x: 255, y: 240)]) }
        time("gaussian blur r=8") { doc.layers[0].bitmap.gaussianBlur(radius: 8) }
        time("unsharp mask") { doc.layers[0].bitmap.unsharpMask(amount: 1, radius: 2) }
        time("resize to 50%") { _ = doc.layers[0].bitmap.resized(toWidth: w / 2, height: h / 2) }
        time("rotate layer 15 degrees") { _ = doc.layers[0].bitmap.warped(by: .scaleRotate(scaleX: 1, scaleY: 1, degrees: 15, pivotX: 3000, pivotY: 2000), width: w, height: h) }
        let spot = Mask.ellipse(width: w, height: h, rect: IntRect(x: 2000, y: 2000, width: 80, height: 80))
        time("content-aware fill, 80 px spot") { _ = doc.layers[0].bitmap.contentAwareFilled(region: spot) }
        let data = time("save .pfun") { try! DocumentFile.encode(doc) }
        print("BENCH file size \(data.count / 1_000_000) MB")
        time("open .pfun") { _ = try! DocumentFile.decode(data) }
        time("export PSD") { _ = PSDFile.encode(doc) }
        let history = History(initial: doc)
        time("10 undo states") {
            for i in 0..<10 {
                doc.layers[2].bitmap[i, 0] = .black
                history.push(name: "Edit", document: doc)
            }
        }
        print("BENCH undo memory \(history.storedBytes / 1_000_000) MB for \(history.entries.count) states")
    }
}
