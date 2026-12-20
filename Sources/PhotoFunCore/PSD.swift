import Foundation

/// Reading and writing Adobe Photoshop documents (8-bit RGB / greyscale, raw or RLE channels).
///
/// Export keeps layers, names, opacity, blend modes, visibility and layer masks. Things PSD
/// stores in ways this writer does not produce are baked so the file still looks right:
/// layer effects are rendered into the layer, and an adjustment layer is merged with
/// everything beneath it.
public enum PSDFile {
    public enum PSDError: Error, Equatable, CustomStringConvertible {
        case notPSD
        case unsupported(String)
        case corrupt(String)

        public var description: String {
            switch self {
            case .notPSD: return "This is not a Photoshop document."
            case .unsupported(let what): return "Unsupported Photoshop document: \(what)."
            case .corrupt(let what): return "The Photoshop document is damaged (\(what))."
            }
        }
    }

    static let blendKeys: [(BlendMode, String)] = [
        (.normal, "norm"), (.multiply, "mul "), (.screen, "scrn"), (.overlay, "over"), (.darken, "dark"),
        (.lighten, "lite"), (.colorDodge, "div "), (.colorBurn, "idiv"), (.hardLight, "hLit"),
        (.softLight, "sLit"), (.difference, "diff"), (.exclusion, "smud"), (.add, "lddg"),
    ]

    // MARK: Writing

    private struct Writer {
        var bytes = [UInt8]()
        mutating func u8(_ v: Int) { bytes.append(UInt8(truncatingIfNeeded: v)) }
        mutating func u16(_ v: Int) { u8(v >> 8); u8(v) }
        mutating func u32(_ v: Int) { u8(v >> 24); u8(v >> 16); u8(v >> 8); u8(v) }
        mutating func ascii(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }
        mutating func append(_ other: [UInt8]) { bytes.append(contentsOf: other) }
    }

    /// One channel as PSD "image data": compression word, per-row byte counts, packed rows.
    private static func rleChannel(width: Int, height: Int, value: (Int, Int) -> UInt8) -> [UInt8] {
        var out = Writer()
        out.u16(1)
        if width == 0 || height == 0 { return out.bytes }
        var rows = [[UInt8]]()
        rows.reserveCapacity(height)
        var row = [UInt8](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width { row[x] = value(x, y) }
            rows.append(DocumentFile.packBits(row))
        }
        for r in rows { out.u16(r.count) }
        for r in rows { out.append(r) }
        return out.bytes
    }

    /// What a layer record stands for in the file.
    enum Section { case layer, groupEnd, groupHeader }

    /// Layers as they will be written: effects baked, groups bracketed by section markers, and
    /// adjustment layers (or groups containing them) merged with everything below.
    static func exportLayers(of doc: Document) -> [(layer: Layer, section: Section)] {
        var result = [(layer: Layer, section: Section)]()
        func baked(_ layer: Layer) -> Layer {
            if layer.style.isEmpty { return layer }
            var source = layer
            source.opacity = 1
            source.blendMode = .normal
            var pixels = Bitmap(width: doc.width, height: doc.height)
            Document.render(source, onto: &pixels, rect: doc.bounds)
            var flat = Layer(name: layer.name, bitmap: pixels)
            flat.opacity = layer.opacity
            flat.blendMode = layer.blendMode
            flat.visible = layer.visible
            flat.clipped = layer.clipped
            return flat
        }
        func emit(parent: Int?, range: Range<Int>) {
            var i = range.lowerBound
            while i < range.upperBound {
                // Find the block that starts here: a plain layer, or a group ending at its header.
                var top = i
                if doc.layers[i].parentID != parent {
                    var j = i + 1
                    while j < range.upperBound && doc.layers[j].parentID != parent { j += 1 }
                    if j < range.upperBound && doc.layers[j].isGroup { top = j }
                }
                let block = i...top
                let needsMerge = block.contains { doc.layers[$0].isAdjustment && doc.isEffectivelyVisible($0) }
                if needsMerge {
                    // Only ever true at the top level: nested blocks are part of a merged top-level block.
                    let below = Document(width: doc.width, height: doc.height, layers: Array(doc.layers[0...top]), activeIndex: 0)
                    result = [(Layer(name: "Merged (\(doc.layers[top].name))", bitmap: below.flattenedBitmap()), .layer)]
                } else if doc.layers[top].isAdjustment {
                    // A hidden adjustment layer has no effect; leave it out.
                } else if top > i || doc.layers[i].isGroup {
                    var end = Layer(name: "</Layer group>", bitmap: Bitmap.blank(width: doc.width, height: doc.height))
                    end.visible = true
                    result.append((end, .groupEnd))
                    if top > i { emit(parent: doc.layers[top].id, range: i..<top) }
                    result.append((doc.layers[top], .groupHeader))
                } else {
                    result.append((baked(doc.layers[i]), .layer))
                }
                i = top + 1
            }
        }
        emit(parent: nil, range: 0..<doc.layers.count)
        if !result.contains(where: { $0.section == .layer }) {
            result.insert((Layer(name: "Layer 1", bitmap: Bitmap(width: doc.width, height: doc.height)), .layer), at: 0)
        }
        return result
    }

    /// `iccProfile`, when given, is embedded so other applications interpret the colours as intended.
    public static func encode(_ doc: Document, iccProfile: Data? = nil) -> Data {
        let w = doc.width, h = doc.height
        var out = Writer()
        // File header.
        out.ascii("8BPS")
        out.u16(1)
        out.append([0, 0, 0, 0, 0, 0])
        out.u16(4)  // R, G, B + transparency
        out.u32(h)
        out.u32(w)
        out.u16(8)
        out.u16(3)  // RGB
        out.u32(0)  // colour mode data
        // Image resources: optionally the ICC profile (resource 1039).
        var resources = Writer()
        if let icc = iccProfile, !icc.isEmpty {
            resources.ascii("8BIM")
            resources.u16(1039)
            resources.u16(0)  // empty name
            resources.u32(icc.count)
            resources.append([UInt8](icc))
            if icc.count % 2 != 0 { resources.u8(0) }
        }
        out.u32(resources.bytes.count)
        out.append(resources.bytes)

        // Layer records and their channel data.
        let layers = exportLayers(of: doc)
        var records = Writer()
        var channelData = Writer()
        for (layer, section) in layers {
            let box = section == .layer ? (layer.bitmap.contentBounds() ?? .zero) : .zero
            let bmp = layer.bitmap
            var channels: [(id: Int, data: [UInt8])] = []
            for (id, offset) in [(-1, 3), (0, 0), (1, 1), (2, 2)] {
                channels.append((id, rleChannel(width: box.width, height: box.height) { x, y in
                    bmp.data[((box.y + y) * w + box.x + x) * 4 + offset]
                }))
            }
            if let mask = layer.mask {
                channels.append((-2, rleChannel(width: w, height: h) { x, y in mask.data[y * w + x] }))
            }
            records.u32(box.y); records.u32(box.x); records.u32(box.maxY); records.u32(box.maxX)
            records.u16(channels.count)
            for channel in channels {
                records.u16(channel.id)
                records.u32(channel.data.count)
                channelData.append(channel.data)
            }
            records.ascii("8BIM")
            let passThrough = section == .groupHeader && layer.blendMode == .normal
            records.ascii(passThrough ? "pass" : (blendKeys.first { $0.0 == layer.blendMode }?.1 ?? "norm"))
            records.u8(Int((clamp01(layer.opacity) * 255).rounded()))
            records.u8(layer.clipped && section == .layer ? 1 : 0)  // clipping: 1 = clipped to the layer below
            records.u8(layer.visible ? 0 : 2)
            records.u8(0)

            var extra = Writer()
            if layer.mask != nil {
                extra.u32(20)
                extra.u32(0); extra.u32(0); extra.u32(h); extra.u32(w)
                extra.u8(0)  // colour outside the mask rectangle
                extra.u8(layer.maskEnabled ? 0 : 2)
                extra.u16(0)
            } else {
                extra.u32(0)
            }
            extra.u32(0)  // blending ranges
            // Legacy Pascal name, padded so the length byte plus text is a multiple of four.
            let legacy = Array(layer.name.unicodeScalars.map { $0.isASCII ? UInt8($0.value) : UInt8(ascii: "?") }.prefix(255))
            extra.u8(legacy.count)
            extra.append(legacy)
            for _ in 0..<((4 - (legacy.count + 1) % 4) % 4) { extra.u8(0) }
            // Unicode name.
            let utf16 = Array(layer.name.utf16)
            extra.ascii("8BIM"); extra.ascii("luni")
            let payload = 4 + utf16.count * 2
            extra.u32(payload + (payload % 4 == 0 ? 0 : 2))
            extra.u32(utf16.count)
            for unit in utf16 { extra.u16(Int(unit)) }
            if payload % 4 != 0 { extra.u16(0) }
            if section != .layer {
                // Section divider: 1 = open group, 2 = closed group, 3 = end of the group's members.
                extra.ascii("8BIM"); extra.ascii("lsct")
                extra.u32(12)
                extra.u32(section == .groupEnd ? 3 : (layer.collapsed ? 2 : 1))
                extra.ascii("8BIM")
                extra.ascii(section == .groupEnd ? "norm" : "pass")
            }

            records.u32(extra.bytes.count)
            records.append(extra.bytes)
        }

        var layerInfo = Writer()
        layerInfo.u16(-layers.count)  // negative: the first alpha channel is the composite's transparency
        layerInfo.append(records.bytes)
        layerInfo.append(channelData.bytes)
        if layerInfo.bytes.count % 2 != 0 { layerInfo.u8(0) }

        out.u32(4 + layerInfo.bytes.count + 4)
        out.u32(layerInfo.bytes.count)
        out.append(layerInfo.bytes)
        out.u32(0)  // global layer mask info

        // Merged image: all row counts for every channel first, then the packed rows.
        let flat = doc.flattenedBitmap()
        out.u16(1)
        var packed = [[UInt8]]()
        var row = [UInt8](repeating: 0, count: w)
        for channel in 0..<4 {
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    // Fully transparent pixels are written white, as Photoshop does.
                    row[x] = channel < 3 && flat.data[i + 3] == 0 ? 255 : flat.data[i + channel]
                }
                packed.append(DocumentFile.packBits(row))
            }
        }
        for r in packed { out.u16(r.count) }
        for r in packed { out.append(r) }
        return Data(out.bytes)
    }

    // MARK: Reading

    private struct Reader {
        let bytes: [UInt8]
        var pos = 0

        mutating func need(_ n: Int) throws {
            if n < 0 || pos + n > bytes.count { throw PSDError.corrupt("unexpected end of file") }
        }
        mutating func u8() throws -> Int { try need(1); pos += 1; return Int(bytes[pos - 1]) }
        mutating func u16() throws -> Int { try need(2); pos += 2; return Int(bytes[pos - 2]) << 8 | Int(bytes[pos - 1]) }
        mutating func i16() throws -> Int { let v = try u16(); return v >= 0x8000 ? v - 0x10000 : v }
        mutating func u32() throws -> Int {
            try need(4); pos += 4
            return Int(bytes[pos - 4]) << 24 | Int(bytes[pos - 3]) << 16 | Int(bytes[pos - 2]) << 8 | Int(bytes[pos - 1])
        }
        mutating func i32() throws -> Int { let v = try u32(); return v >= 0x8000_0000 ? v - 0x1_0000_0000 : v }
        mutating func ascii(_ n: Int) throws -> String {
            try need(n); pos += n
            return String(decoding: bytes[(pos - n)..<pos], as: UTF8.self)
        }
        mutating func skip(_ n: Int) throws { try need(n); pos += n }
    }

    private struct LayerRecord {
        var top = 0, left = 0, bottom = 0, right = 0
        var channels = [(id: Int, length: Int)]()
        var blendMode = BlendMode.normal
        var opacity = 1.0
        var visible = true
        var clipped = false
        var name = ""
        var sectionType = 0
        var maskRect: IntRect?
        var maskDefault: UInt8 = 0
        var maskDisabled = false
    }

    /// Decodes one channel's image data into `width * height` bytes.
    private static func decodeChannel(_ bytes: [UInt8], start: Int, length: Int, width: Int, height: Int) throws -> [UInt8] {
        let count = width * height
        guard length >= 2, start + length <= bytes.count else { throw PSDError.corrupt("channel data truncated") }
        let compression = Int(bytes[start]) << 8 | Int(bytes[start + 1])
        if count == 0 { return [] }
        switch compression {
        case 0:
            guard length - 2 >= count else { throw PSDError.corrupt("raw channel too short") }
            return Array(bytes[(start + 2)..<(start + 2 + count)])
        case 1:
            var pos = start + 2
            guard pos + height * 2 <= start + length else { throw PSDError.corrupt("row table truncated") }
            var rowLengths = [Int]()
            for _ in 0..<height {
                rowLengths.append(Int(bytes[pos]) << 8 | Int(bytes[pos + 1]))
                pos += 2
            }
            var out = [UInt8]()
            out.reserveCapacity(count)
            for rowLength in rowLengths {
                guard pos + rowLength <= start + length,
                      let row = DocumentFile.unpackBits(bytes[pos..<(pos + rowLength)], expectedCount: width) else {
                    throw PSDError.corrupt("compressed row invalid")
                }
                out.append(contentsOf: row)
                pos += rowLength
            }
            return out
        default:
            throw PSDError.unsupported("ZIP-compressed layers")
        }
    }

    public static func decode(_ data: Data) throws -> Document {
        var r = Reader(bytes: [UInt8](data))
        guard r.bytes.count >= 26, try r.ascii(4) == "8BPS" else { throw PSDError.notPSD }
        let version = try r.u16()
        guard version == 1 else { throw PSDError.unsupported(version == 2 ? "large document (PSB) format" : "version \(version)") }
        try r.skip(6)
        let channelCount = try r.u16()
        let height = try r.u32(), width = try r.u32()
        let depth = try r.u16(), mode = try r.u16()
        guard width > 0, height > 0, width <= 30000, height <= 30000 else { throw PSDError.corrupt("invalid dimensions") }
        guard depth == 8 else { throw PSDError.unsupported("\(depth)-bit channels") }
        guard mode == 3 || mode == 1 else { throw PSDError.unsupported("colour mode \(mode) (only RGB and greyscale)") }
        let colorChannels = mode == 3 ? 3 : 1
        try r.skip(try r.u32())  // colour mode data
        try r.skip(try r.u32())  // image resources

        let layerSectionLength = try r.u32()
        let layerSectionEnd = r.pos + layerSectionLength
        guard layerSectionEnd <= r.bytes.count else { throw PSDError.corrupt("layer section truncated") }
        var layers = [Layer]()
        if layerSectionLength > 0 {
            // A layer problem should not make the file unreadable: fall back to the merged image.
            layers = (try? readLayers(&r, width: width, height: height, colorChannels: colorChannels)) ?? []
        }
        r.pos = layerSectionEnd

        if layers.isEmpty {
            let bitmap = try readComposite(&r, width: width, height: height, channelCount: channelCount, colorChannels: colorChannels)
            return Document(bitmap: bitmap)
        }
        return Document(width: width, height: height, layers: layers, activeIndex: layers.count - 1)
    }

    private static func readLayers(_ r: inout Reader, width: Int, height: Int, colorChannels: Int) throws -> [Layer] {
        let infoLength = try r.u32()
        if infoLength == 0 { return [] }
        let count = abs(try r.i16())
        guard count <= 8000 else { throw PSDError.corrupt("implausible layer count") }
        var records = [LayerRecord]()
        for _ in 0..<count {
            var rec = LayerRecord()
            rec.top = try r.i32(); rec.left = try r.i32(); rec.bottom = try r.i32(); rec.right = try r.i32()
            let channels = try r.u16()
            for _ in 0..<channels {
                let id = try r.i16()
                rec.channels.append((id, try r.u32()))
            }
            guard try r.ascii(4) == "8BIM" else { throw PSDError.corrupt("bad layer signature") }
            let key = try r.ascii(4)
            rec.blendMode = blendKeys.first { $0.1 == key }?.0 ?? .normal
            rec.opacity = Double(try r.u8()) / 255
            rec.clipped = (try r.u8()) != 0
            rec.visible = (try r.u8()) & 2 == 0
            try r.skip(1)
            let extraLength = try r.u32()
            let extraEnd = r.pos + extraLength
            guard extraEnd <= r.bytes.count else { throw PSDError.corrupt("layer record truncated") }

            let maskLength = try r.u32()
            let maskEnd = r.pos + maskLength
            if maskLength >= 18 {
                let top = try r.i32(), left = try r.i32(), bottom = try r.i32(), right = try r.i32()
                rec.maskDefault = UInt8(try r.u8())
                rec.maskDisabled = (try r.u8()) & 2 != 0
                rec.maskRect = IntRect(x: left, y: top, width: right - left, height: bottom - top)
            }
            r.pos = maskEnd
            try r.skip(try r.u32())  // blending ranges
            let nameLength = try r.u8()
            let nameBytes = Array(r.bytes[r.pos..<min(r.bytes.count, r.pos + nameLength)])
            rec.name = String(bytes: nameBytes, encoding: .macOSRoman) ?? String(decoding: nameBytes, as: UTF8.self)
            try r.skip(nameLength)
            try r.skip((4 - (nameLength + 1) % 4) % 4)

            // Tagged blocks: pick up the Unicode name and group markers, skip the rest.
            while r.pos + 12 <= extraEnd {
                let signature = try r.ascii(4)
                guard signature == "8BIM" || signature == "8B64" else { break }
                let tag = try r.ascii(4)
                let length = try r.u32()
                let blockStart = r.pos
                if tag == "luni", length >= 4 {
                    let units = try r.u32()
                    if units * 2 <= length - 4 && r.pos + units * 2 <= extraEnd {
                        var utf16 = [UInt16]()
                        for _ in 0..<units { utf16.append(UInt16(try r.u16())) }
                        while utf16.last == 0 { utf16.removeLast() }
                        rec.name = String(decoding: utf16, as: UTF16.self)
                    }
                } else if tag == "lsct" || tag == "lsdk", length >= 4 {
                    rec.sectionType = try r.u32()
                }
                r.pos = blockStart + length + (length % 2)
            }
            r.pos = extraEnd
            records.append(rec)
        }

        var layers = [Layer]()
        var openGroups = [Int]()
        var nextID = 0
        for rec in records {
            let lw = max(0, rec.right - rec.left), lh = max(0, rec.bottom - rec.top)
            var planes = [Int: [UInt8]]()
            var mask: Mask?
            for channel in rec.channels {
                let start = r.pos
                try r.skip(channel.length)
                if channel.id == -2, let rect = rec.maskRect {
                    let values = try decodeChannel(r.bytes, start: start, length: channel.length, width: rect.width, height: rect.height)
                    var m = Mask(width: width, height: height, fill: rec.maskDefault)
                    let visible = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
                    for y in visible.y..<visible.maxY {
                        for x in visible.x..<visible.maxX {
                            m.data[y * width + x] = values[(y - rect.y) * rect.width + (x - rect.x)]
                        }
                    }
                    mask = m
                } else if channel.id >= -1 && channel.id < colorChannels && rec.sectionType == 0 {
                    planes[channel.id] = try decodeChannel(r.bytes, start: start, length: channel.length, width: lw, height: lh)
                }
            }
            if rec.sectionType == 3 {
                // Start of a group's members (they follow, bottom first, up to the group's header).
                nextID += 1
                openGroups.append(nextID)
                continue
            }
            if rec.sectionType == 1 || rec.sectionType == 2 {
                var group = Layer(name: rec.name.isEmpty ? "Group" : rec.name, bitmap: Bitmap.blank(width: width, height: height))
                group.isGroup = true
                group.collapsed = rec.sectionType == 2
                if let id = openGroups.popLast() { group.id = id } else { nextID += 1; group.id = nextID }
                group.parentID = openGroups.last
                group.opacity = rec.opacity
                group.blendMode = rec.blendMode
                group.visible = rec.visible
                group.mask = mask
                group.maskEnabled = !rec.maskDisabled
                layers.append(group)
                continue
            }
            var bitmap = Bitmap(width: width, height: height)
            let box = IntRect(x: rec.left, y: rec.top, width: lw, height: lh)
            let visible = box.intersection(IntRect(x: 0, y: 0, width: width, height: height))
            if !visible.isEmpty, let first = planes[0] {
                let green = colorChannels == 3 ? planes[1] : nil, blue = colorChannels == 3 ? planes[2] : nil
                let alpha = planes[-1]
                for y in visible.y..<visible.maxY {
                    for x in visible.x..<visible.maxX {
                        let si = (y - box.y) * lw + (x - box.x)
                        let di = (y * width + x) * 4
                        let a = alpha?[si] ?? 255
                        if a == 0 { continue }
                        bitmap.data[di] = first[si]
                        bitmap.data[di + 1] = green?[si] ?? first[si]
                        bitmap.data[di + 2] = blue?[si] ?? first[si]
                        bitmap.data[di + 3] = a
                    }
                }
            }
            var layer = Layer(name: rec.name.isEmpty ? "Layer \(layers.count + 1)" : rec.name, bitmap: bitmap)
            layer.opacity = rec.opacity
            layer.blendMode = rec.blendMode
            layer.visible = rec.visible
            layer.clipped = rec.clipped
            layer.mask = mask
            layer.maskEnabled = !rec.maskDisabled
            nextID += 1
            layer.id = nextID
            layer.parentID = openGroups.last
            layers.append(layer)
        }
        // A file that never closes a group leaves its members at the top level.
        if !openGroups.isEmpty {
            for i in layers.indices where layers[i].parentID.map({ openGroups.contains($0) }) ?? false { layers[i].parentID = nil }
        }
        return layers
    }

    private static func readComposite(_ r: inout Reader, width: Int, height: Int, channelCount: Int, colorChannels: Int) throws -> Bitmap {
        let compression = try r.u16()
        let count = width * height
        var planes = [[UInt8]]()
        switch compression {
        case 0:
            for _ in 0..<channelCount {
                try r.need(count)
                planes.append(Array(r.bytes[r.pos..<(r.pos + count)]))
                r.pos += count
            }
        case 1:
            var rowLengths = [Int]()
            for _ in 0..<(channelCount * height) { rowLengths.append(try r.u16()) }
            for channel in 0..<channelCount {
                var plane = [UInt8]()
                plane.reserveCapacity(count)
                for y in 0..<height {
                    let length = rowLengths[channel * height + y]
                    try r.need(length)
                    guard let row = DocumentFile.unpackBits(r.bytes[r.pos..<(r.pos + length)], expectedCount: width) else {
                        throw PSDError.corrupt("compressed row invalid")
                    }
                    plane.append(contentsOf: row)
                    r.pos += length
                }
                planes.append(plane)
            }
        default:
            throw PSDError.unsupported("ZIP-compressed image data")
        }
        guard planes.count >= colorChannels else { throw PSDError.corrupt("missing colour channels") }
        var bitmap = Bitmap(width: width, height: height)
        let alpha = planes.count > colorChannels ? planes[colorChannels] : nil
        for i in 0..<count {
            let a = alpha?[i] ?? 255
            if a == 0 { continue }
            bitmap.data[i * 4] = planes[0][i]
            bitmap.data[i * 4 + 1] = colorChannels == 3 ? planes[1][i] : planes[0][i]
            bitmap.data[i * 4 + 2] = colorChannels == 3 ? planes[2][i] : planes[0][i]
            bitmap.data[i * 4 + 3] = a
        }
        return bitmap
    }
}
