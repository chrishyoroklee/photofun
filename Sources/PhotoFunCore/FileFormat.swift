import Foundation

/// Native layered file format (.pfun).
///
/// Layout: "PFUN" magic, 1 version byte, UInt32 LE header length, JSON header,
/// then for each layer (bottom first): UInt32 LE byte count + PackBits-compressed planar RGBA,
/// followed (version 2+, when the header says the layer has a mask) by the mask in the same framing,
/// and (version 3, for placed images) by the original pixels.
public enum DocumentFile {
    public static let fileExtension = "pfun"
    static let magic: [UInt8] = [0x50, 0x46, 0x55, 0x4E]
    static let version: UInt8 = 4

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
            // Added in version 2; absent in older files.
            var hasMask: Bool?
            var maskEnabled: Bool?
            var adjustment: Adjustment?
            var style: LayerStyle?
            var text: TextContent?
            // Added in version 3.
            var id: Int?
            var parentID: Int?
            var isGroup: Bool?
            var collapsed: Bool?
            var shape: ShapeContent?
            var smartTransform: Affine?
            var smartWidth: Int?
            var smartHeight: Int?
            // Added in version 4.
            var clipped: Bool?
        }
        var width: Int
        var height: Int
        var activeIndex: Int
        var layers: [LayerInfo]
        var guides: [Guide]?
    }

    private static func packedPlanes(_ bitmap: Bitmap) -> [UInt8] {
        // Planar layout compresses far better than interleaved RGBA.
        let n = bitmap.width * bitmap.height
        var planar = [UInt8](repeating: 0, count: n * 4)
        bitmap.data.withUnsafeBufferPointer { d in
            planar.withUnsafeMutableBufferPointer { p in
                for i in 0..<n {
                    p[i] = d[i * 4]
                    p[n + i] = d[i * 4 + 1]
                    p[2 * n + i] = d[i * 4 + 2]
                    p[3 * n + i] = d[i * 4 + 3]
                }
            }
        }
        return packBits(planar)
    }

    private static func unpackedPlanes(_ bytes: ArraySlice<UInt8>, width: Int, height: Int) -> Bitmap? {
        let n = width * height
        guard let planar = unpackBits(bytes, expectedCount: n * 4) else { return nil }
        var pixels = [UInt8](repeating: 0, count: n * 4)
        planar.withUnsafeBufferPointer { p in
            pixels.withUnsafeMutableBufferPointer { d in
                for i in 0..<n {
                    d[i * 4] = p[i]
                    d[i * 4 + 1] = p[n + i]
                    d[i * 4 + 2] = p[2 * n + i]
                    d[i * 4 + 3] = p[3 * n + i]
                }
            }
        }
        return Bitmap(width: width, height: height, data: pixels)
    }

    public static func encode(_ doc: Document) throws -> Data {
        let header = Header(width: doc.width, height: doc.height, activeIndex: doc.activeIndex,
                            layers: doc.layers.map {
                                Header.LayerInfo(name: $0.name, opacity: $0.opacity, blendMode: $0.blendMode,
                                                 visible: $0.visible, locked: $0.locked,
                                                 hasMask: $0.mask != nil, maskEnabled: $0.maskEnabled,
                                                 adjustment: $0.adjustment, style: $0.style.isEmpty ? nil : $0.style,
                                                 text: $0.text, id: $0.id, parentID: $0.parentID,
                                                 isGroup: $0.isGroup ? true : nil, collapsed: $0.collapsed ? true : nil,
                                                 shape: $0.shape, smartTransform: $0.smart?.transform,
                                                 smartWidth: $0.smart?.source.width, smartHeight: $0.smart?.source.height,
                                                 clipped: $0.clipped ? true : nil)
                            }, guides: doc.guides.isEmpty ? nil : doc.guides)
        let json = try JSONEncoder().encode(header)
        var out = Data(magic)
        out.append(version)
        appendUInt32(&out, UInt32(json.count))
        out.append(json)
        for layer in doc.layers {
            let packed = packedPlanes(layer.bitmap)
            appendUInt32(&out, UInt32(packed.count))
            out.append(contentsOf: packed)
            if let mask = layer.mask {
                let packedMask = packBits(mask.data)
                appendUInt32(&out, UInt32(packedMask.count))
                out.append(contentsOf: packedMask)
            }
            if let smart = layer.smart {
                let packedSource = packedPlanes(smart.source)
                appendUInt32(&out, UInt32(packedSource.count))
                out.append(contentsOf: packedSource)
            }
        }
        return out
    }

    public static func decode(_ data: Data) throws -> Document {
        let bytes = [UInt8](data)
        guard bytes.count >= 9, Array(bytes[0..<4]) == magic else { throw FormatError.notAPhotoFunFile }
        guard bytes[4] >= 1 && bytes[4] <= version else { throw FormatError.unsupportedVersion(Int(bytes[4])) }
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
            guard let bitmap = unpackedPlanes(bytes[pos..<(pos + length)], width: header.width, height: header.height) else {
                throw FormatError.corrupt("layer data invalid")
            }
            pos += length
            var layer = Layer(name: info.name, bitmap: bitmap)
            layer.opacity = clamp01(info.opacity)
            layer.blendMode = info.blendMode
            layer.visible = info.visible
            layer.locked = info.locked
            if info.hasMask == true {
                let maskLength = try readUInt32()
                guard pos + maskLength <= bytes.count,
                      let maskData = unpackBits(bytes[pos..<(pos + maskLength)], expectedCount: n) else {
                    throw FormatError.corrupt("mask data invalid")
                }
                pos += maskLength
                var mask = Mask(width: header.width, height: header.height)
                mask.data = maskData
                layer.mask = mask
            }
            layer.maskEnabled = info.maskEnabled ?? true
            layer.adjustment = info.adjustment
            layer.style = info.style ?? LayerStyle()
            layer.text = info.text
            layer.id = info.id ?? 0
            layer.parentID = info.parentID
            layer.isGroup = info.isGroup ?? false
            layer.collapsed = info.collapsed ?? false
            layer.clipped = info.clipped ?? false
            layer.shape = info.shape
            if let t = info.smartTransform, let sw = info.smartWidth, let sh = info.smartHeight {
                guard sw > 0, sh > 0, sw <= 30000, sh <= 30000 else { throw FormatError.corrupt("invalid placed image") }
                let sourceLength = try readUInt32()
                guard pos + sourceLength <= bytes.count,
                      let source = unpackedPlanes(bytes[pos..<(pos + sourceLength)], width: sw, height: sh) else {
                    throw FormatError.corrupt("placed image data invalid")
                }
                pos += sourceLength
                layer.smart = SmartContent(source: source, transform: t)
            }
            layers.append(layer)
        }
        var doc = Document(width: header.width, height: header.height, layers: layers, activeIndex: header.activeIndex)
        doc.guides = header.guides ?? []
        doc.packInactiveLayers()
        return doc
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
