import Foundation

/// Native layered file format (.pfun).
///
/// Layout: "PFUN" magic, 1 version byte, UInt32 LE header length, JSON header,
/// then for each layer (bottom first): UInt32 LE byte count + PackBits-compressed planar RGBA.
public enum DocumentFile {
    public static let fileExtension = "pfun"
    static let magic: [UInt8] = [0x50, 0x46, 0x55, 0x4E]
    static let version: UInt8 = 1

    public enum FormatError: Error, Equatable {
        case notAPhotoFunFile
        case unsupportedVersion(Int)
        case corrupt(String)
    }

    struct Header: Codable {
        struct LayerInfo: Codable {
            var name: String
            var opacity: Double
            var blendMode: BlendMode
            var visible: Bool
            var locked: Bool
        }
        var width: Int
        var height: Int
        var activeIndex: Int
        var layers: [LayerInfo]
    }

    public static func encode(_ doc: Document) throws -> Data {
        let header = Header(width: doc.width, height: doc.height, activeIndex: doc.activeIndex,
                            layers: doc.layers.map {
                                Header.LayerInfo(name: $0.name, opacity: $0.opacity, blendMode: $0.blendMode,
                                                 visible: $0.visible, locked: $0.locked)
                            })
        let json = try JSONEncoder().encode(header)
        var out = Data(magic)
        out.append(version)
        appendUInt32(&out, UInt32(json.count))
        out.append(json)
        let n = doc.width * doc.height
        for layer in doc.layers {
            // Planar layout compresses far better than interleaved RGBA.
            var planar = [UInt8](repeating: 0, count: n * 4)
            for i in 0..<n {
                planar[i] = layer.bitmap.data[i * 4]
                planar[n + i] = layer.bitmap.data[i * 4 + 1]
                planar[2 * n + i] = layer.bitmap.data[i * 4 + 2]
                planar[3 * n + i] = layer.bitmap.data[i * 4 + 3]
            }
            let packed = packBits(planar)
            appendUInt32(&out, UInt32(packed.count))
            out.append(contentsOf: packed)
        }
        return out
    }

    public static func decode(_ data: Data) throws -> Document {
        let bytes = [UInt8](data)
        guard bytes.count >= 9, Array(bytes[0..<4]) == magic else { throw FormatError.notAPhotoFunFile }
        guard bytes[4] == version else { throw FormatError.unsupportedVersion(Int(bytes[4])) }
        var pos = 5
        func readUInt32() throws -> Int {
            guard pos + 4 <= bytes.count else { throw FormatError.corrupt("unexpected end of file") }
            let v = UInt32(bytes[pos]) | UInt32(bytes[pos + 1]) << 8 | UInt32(bytes[pos + 2]) << 16 | UInt32(bytes[pos + 3]) << 24
            pos += 4
            return Int(v)
        }
        let headerLength = try readUInt32()
        guard pos + headerLength <= bytes.count else { throw FormatError.corrupt("header truncated") }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: Data(bytes[pos..<(pos + headerLength)]))
        } catch {
            throw FormatError.corrupt("unreadable header")
        }
        pos += headerLength
        guard header.width > 0, header.height > 0, header.width <= 30000, header.height <= 30000, !header.layers.isEmpty else {
            throw FormatError.corrupt("invalid dimensions")
        }
        let n = header.width * header.height
        var layers = [Layer]()
        for info in header.layers {
            let length = try readUInt32()
            guard pos + length <= bytes.count else { throw FormatError.corrupt("layer data truncated") }
            guard let planar = unpackBits(bytes[pos..<(pos + length)], expectedCount: n * 4) else {
                throw FormatError.corrupt("layer data invalid")
            }
            pos += length
            var pixels = [UInt8](repeating: 0, count: n * 4)
            for i in 0..<n {
                pixels[i * 4] = planar[i]
                pixels[i * 4 + 1] = planar[n + i]
                pixels[i * 4 + 2] = planar[2 * n + i]
                pixels[i * 4 + 3] = planar[3 * n + i]
            }
            var layer = Layer(name: info.name, bitmap: Bitmap(width: header.width, height: header.height, data: pixels))
            layer.opacity = clamp01(info.opacity)
            layer.blendMode = info.blendMode
            layer.visible = info.visible
            layer.locked = info.locked
            layers.append(layer)
        }
        return Document(width: header.width, height: header.height, layers: layers, activeIndex: header.activeIndex)
    }

    private static func appendUInt32(_ data: inout Data, _ v: UInt32) {
        data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }

    // MARK: PackBits run-length coding

    static func packBits(_ input: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(input.count / 4)
        let n = input.count
        var i = 0
        while i < n {
            // Measure the run starting here.
            var run = 1
            while i + run < n && run < 128 && input[i + run] == input[i] { run += 1 }
            if run >= 3 {
                out.append(UInt8(257 - run))
                out.append(input[i])
                i += run
                continue
            }
            // Literal stretch until the next run of 3+ (or 128 bytes).
            let start = i
            var count = 0
            while i < n && count < 128 {
                if i + 2 < n && input[i] == input[i + 1] && input[i] == input[i + 2] { break }
                i += 1; count += 1
            }
            out.append(UInt8(count - 1))
            out.append(contentsOf: input[start..<(start + count)])
        }
        return out
    }

    static func unpackBits(_ input: ArraySlice<UInt8>, expectedCount: Int) -> [UInt8]? {
        var out = [UInt8]()
        out.reserveCapacity(expectedCount)
        var i = input.startIndex
        let end = input.endIndex
        while i < end {
            let c = Int(input[i])
            i += 1
            if c < 128 {
                let count = c + 1
                guard i + count <= end else { return nil }
                out.append(contentsOf: input[i..<(i + count)])
                i += count
            } else if c > 128 {
                guard i < end else { return nil }
                out.append(contentsOf: repeatElement(input[i], count: 257 - c))
                i += 1
            }
            if out.count > expectedCount { return nil }
        }
        return out.count == expectedCount ? out : nil
    }
}
