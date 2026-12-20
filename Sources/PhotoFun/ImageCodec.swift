import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PhotoFunCore

enum ExportFormat: Int, CaseIterable {
    case png, jpeg, tiff, psd, tiffCMYK, jpegCMYK, pdf, svg

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        case .psd: return "Photoshop (PSD)"
        case .tiffCMYK: return "TIFF, CMYK (print)"
        case .jpegCMYK: return "JPEG, CMYK (print)"
        case .pdf: return "PDF"
        case .svg: return "SVG"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg, .jpegCMYK: return .jpeg
        case .tiff, .tiffCMYK: return .tiff
        case .psd: return UTType("com.adobe.photoshop-image") ?? UTType(filenameExtension: "psd") ?? .data
        case .pdf: return .pdf
        case .svg: return .svg
        }
    }

    var isCMYK: Bool { self == .tiffCMYK || self == .jpegCMYK }
    var isJPEG: Bool { self == .jpeg || self == .jpegCMYK }

    init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        case "psd": self = .psd
        case "pdf": self = .pdf
        case "svg": self = .svg
        default: return nil
        }
    }
}

/// Settings for developing a camera RAW file.
struct RawSettings: Equatable {
    /// Exposure compensation in stops.
    var exposure: Double = 0
    /// White balance; nil keeps the camera's "as shot" values.
    var temperature: Double?
    var tint: Double?
    var boost: Double = 1
    var shadows: Double = 0
    var sharpness: Double = 0.4
    var noiseReduction: Double = 0.3
}

enum CodecError: LocalizedError {
    case unreadable(String)
    case unwritable(String)
    case unsupported(String, String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "“\(name)” could not be opened as an image."
        case .unwritable(let name): return "“\(name)” could not be written."
        case .unsupported(let name, let why): return "“\(name)” could not be opened. \(why)"
        }
    }
}

enum ImageCodec {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// sRGB profile, embedded in exported PSDs.
    static var iccProfile: Data? { sRGB.copyICCData() as Data? }

    static var documentType: UTType {
        UTType(filenameExtension: DocumentFile.fileExtension) ?? .data
    }

    // MARK: CGImage bridging

    static func cgImage(from bitmap: Bitmap) -> CGImage? {
        guard bitmap.width > 0, bitmap.height > 0,
              let provider = CGDataProvider(data: Data(bitmap.data) as CFData) else { return nil }
        return CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bitmap.width * 4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Image of just one part of a bitmap (so a small screen update does not copy the whole picture).
    static func cgImage(from bitmap: Bitmap, rect: IntRect) -> CGImage? {
        let r = rect.intersection(bitmap.bounds)
        if r.isEmpty { return nil }
        return cgImage(from: bitmap.cropped(to: r))
    }

    /// The bitmap flattened onto white and converted to CMYK for print.
    static func cmykImage(from bitmap: Bitmap) -> CGImage? {
        var flat = Bitmap(width: bitmap.width, height: bitmap.height, fill: .white)
        flat.draw(bitmap, atX: 0, y: 0)
        guard let rgb = cgImage(from: flat) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.genericCMYK) ?? CGColorSpaceCreateDeviceCMYK()
        guard let ctx = CGContext(data: nil, width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(rgb, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        return ctx.makeImage()
    }

    /// Renders into an sRGB RGBA buffer with a top-left origin and returns it as a straight-alpha bitmap.
    static func render(width: Int, height: Int, flipped: Bool = true, _ draw: (CGContext) -> Void) -> Bitmap? {
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            if flipped {
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
            }
            draw(ctx)
            return true
        }
        guard ok else { return nil }
        // Un-premultiply.
        let n = width * height
        buffer.withUnsafeMutableBufferPointer { p in
            for i in 0..<n {
                let a = Int(p[i * 4 + 3])
                if a == 0 {
                    p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0
                } else if a < 255 {
                    for c in 0..<3 { p[i * 4 + c] = UInt8(min(255, (Int(p[i * 4 + c]) * 255 + a / 2) / a)) }
                }
            }
        }
        return Bitmap(width: width, height: height, data: buffer)
    }

    static func bitmap(from image: CGImage) -> Bitmap? {
        render(width: image.width, height: image.height, flipped: false) { ctx in
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    static func bitmap(from nsImage: NSImage) -> Bitmap? {
        var rect = NSRect(origin: .zero, size: nsImage.size)
        guard let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return bitmap(from: cg)
    }

    static func nsImage(from bitmap: Bitmap) -> NSImage? {
        guard let cg = cgImage(from: bitmap) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: bitmap.width, height: bitmap.height))
    }

    /// Small point-sampled preview for the layers panel.
    static func thumbnail(of bitmap: Bitmap, maxSide: Int) -> NSImage? {
        guard bitmap.width > 0, bitmap.height > 0 else { return nil }
        let scale = Double(maxSide) / Double(max(bitmap.width, bitmap.height))
        let tw = max(1, Int(Double(bitmap.width) * scale)), th = max(1, Int(Double(bitmap.height) * scale))
        var thumb = Bitmap(width: tw, height: th)
        for y in 0..<th {
            let sy = min(bitmap.height - 1, y * bitmap.height / th)
            for x in 0..<tw {
                thumb[x, y] = bitmap[min(bitmap.width - 1, x * bitmap.width / tw), sy]
            }
        }
        return nsImage(from: thumb)
    }

    // MARK: Files

    static func loadDocument(from url: URL) throws -> Document {
        if url.pathExtension.lowercased() == DocumentFile.fileExtension {
            return try DocumentFile.decode(try Data(contentsOf: url))
        }
        if url.pathExtension.lowercased() == "psd" {
            let data = try Data(contentsOf: url)
            do {
                return try PSDFile.decode(data)
            } catch {
                // Variants our reader does not handle (16-bit, CMYK, ZIP…): let Image I/O flatten it.
                if let bitmap = loadImage(from: url) { return Document(bitmap: bitmap) }
                throw CodecError.unsupported(url.lastPathComponent, String(describing: error))
            }
        }
        guard let bitmap = loadImage(from: url) else {
            throw CodecError.unreadable(url.lastPathComponent)
        }
        return Document(bitmap: bitmap)
    }

    /// Camera and file metadata worth carrying through to an exported file.
    static func imageProperties(of url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var kept = [CFString: Any]()
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
                    kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary,
                    kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            if let value = props[key] { kept[key] = value }
        }
        // The pixels are stored upright after opening, so the orientation tag must not be applied again.
        if var tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        return kept.isEmpty ? nil : kept
    }

    static func isRAW(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .rawImage)
    }

    /// Whether the system RAW engine supports this particular file (camera support varies by macOS version).
    static func canDevelopRAW(_ url: URL) -> Bool {
        guard let filter = CIRAWFilter(imageURL: url) else { return false }
        return filter.nativeSize.width >= 1 && filter.nativeSize.height >= 1
    }

    /// Develops a camera RAW file. `maxSide` produces a smaller, faster preview.
    static func developRAW(_ url: URL, settings: RawSettings = RawSettings(), maxSide: Int? = nil) -> Bitmap? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        filter.exposure = Float(settings.exposure)
        if let t = settings.temperature { filter.neutralTemperature = Float(t) }
        if let t = settings.tint { filter.neutralTint = Float(t) }
        filter.boostAmount = Float(settings.boost)
        filter.shadowBias = Float(settings.shadows)
        if filter.isSharpnessSupported { filter.sharpnessAmount = Float(settings.sharpness) }
        if filter.isLuminanceNoiseReductionSupported { filter.luminanceNoiseReductionAmount = Float(settings.noiseReduction) }
        if filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = Float(settings.noiseReduction) }
        let native = filter.nativeSize
        if let side = maxSide, native.width > 0, native.height > 0 {
            filter.scaleFactor = Float(min(1, CGFloat(side) / max(native.width, native.height)))
            filter.isDraftModeEnabled = true
        }
        guard let output = filter.outputImage, !output.extent.isInfinite, output.extent.width >= 1, output.extent.height >= 1 else {
            return nil
        }
        let context = CIContext()
        guard let image = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: sRGB) else { return nil }
        return bitmap(from: image)
    }

    /// The camera's own white balance for a RAW file (temperature in kelvin, tint).
    static func rawWhiteBalance(_ url: URL) -> (temperature: Double, tint: Double)? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        return (Double(filter.neutralTemperature), Double(filter.neutralTint))
    }

    static func loadImage(from url: URL) -> Bitmap? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Ask for a full-size "thumbnail" so the EXIF orientation is applied for us.
        var maxSide = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            maxSide = max(w, h)
        }
        if maxSide > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return bitmap(from: image)
            }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return bitmap(from: image)
    }

    static func encode(_ bitmap: Bitmap, format: ExportFormat, quality: Double = 0.92,
                       properties: [CFString: Any]? = nil, dpi: Double = 300) -> Data? {
        if format == .psd { return PSDFile.encode(Document(bitmap: bitmap), iccProfile: iccProfile) }
        if format == .pdf { return pdfData(bitmap, dpi: dpi) }
        if format == .svg { return svgData(Document(bitmap: bitmap)) }
        let image: CGImage?
        if format.isCMYK {
            image = cmykImage(from: bitmap)
        } else if format == .jpeg {
            // JPEG has no alpha: flatten onto white.
            var flat = Bitmap(width: bitmap.width, height: bitmap.height, fill: .white)
            flat.draw(bitmap, atX: 0, y: 0)
            image = cgImage(from: flat)
        } else {
            image = cgImage(from: bitmap)
        }
        guard let cg = image else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var options: [CFString: Any] = properties ?? [:]
        options[kCGImagePropertyOrientation] = 1
        if var exif = options[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = bitmap.width
            exif[kCGImagePropertyExifPixelYDimension] = bitmap.height
            options[kCGImagePropertyExifDictionary] = exif
        }
        if format.isCMYK {
            options[kCGImagePropertyDPIWidth] = dpi
            options[kCGImagePropertyDPIHeight] = dpi
        }
        if format.isJPEG { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, cg, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// One page the physical size of the image at the given resolution.
    static func pdfData(_ bitmap: Bitmap, dpi: Double) -> Data? {
        let data = NSMutableData()
        let scale = 72 / CGFloat(max(1, dpi))
        var box = CGRect(x: 0, y: 0, width: CGFloat(bitmap.width) * scale, height: CGFloat(bitmap.height) * scale)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil),
              let image = cgImage(from: bitmap) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    private static func cssBlendMode(_ mode: BlendMode) -> String {
        switch mode {
        case .normal: return "normal"
        case .multiply: return "multiply"
        case .screen: return "screen"
        case .overlay: return "overlay"
        case .darken: return "darken"
        case .lighten: return "lighten"
        case .colorDodge: return "color-dodge"
        case .colorBurn: return "color-burn"
        case .hardLight: return "hard-light"
        case .softLight: return "soft-light"
        case .difference: return "difference"
        case .exclusion: return "exclusion"
        case .add: return "plus-lighter"
        }
    }

    private static func xmlEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// SVG with vector shapes as paths, plain text as text, and everything else as embedded images.
    static func svgData(_ doc: Document) -> Data? {
        func attributes(_ layer: Layer) -> String {
            var out = ""
            if layer.opacity < 1 { out += String(format: " opacity=\"%.3f\"", layer.opacity) }
            if layer.blendMode != .normal { out += " style=\"mix-blend-mode:\(cssBlendMode(layer.blendMode))\"" }
            return out
        }
        func hex(_ c: RGBA) -> String { String(format: "#%02x%02x%02x", c.r, c.g, c.b) }
        func embedded(_ bitmap: Bitmap, _ extra: String) -> String? {
            guard let box = bitmap.contentBounds() else { return "" }
            guard let png = encode(bitmap.cropped(to: box), format: .png) else { return nil }
            return "<image x=\"\(box.x)\" y=\"\(box.y)\" width=\"\(box.width)\" height=\"\(box.height)\"\(extra) "
                + "href=\"data:image/png;base64,\(png.base64EncodedString())\"/>\n"
        }
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" "
            + "width=\"\(doc.width)\" height=\"\(doc.height)\" viewBox=\"0 0 \(doc.width) \(doc.height)\">\n"
        // Adjustment layers and masked groups have no SVG equivalent: fall back to one flat image.
        let needsFlattening = doc.layers.indices.contains { i in
            doc.isEffectivelyVisible(i) && (doc.layers[i].isAdjustment || doc.layers[i].clipped
                                            || (doc.layers[i].isGroup && doc.layers[i].mask != nil))
        }
        if needsFlattening {
            guard let image = embedded(doc.flattenedBitmap(), "") else { return nil }
            return (header + image + "</svg>\n").data(using: .utf8)
        }
        var body = ""
        var failed = false
        func emit(parent: Int?, range: Range<Int>, indent: String) {
            var i = range.lowerBound
            while i < range.upperBound {
                var top = i
                if doc.layers[i].parentID != parent {
                    var j = i + 1
                    while j < range.upperBound && doc.layers[j].parentID != parent { j += 1 }
                    if j < range.upperBound && doc.layers[j].isGroup { top = j }
                }
                let layer = doc.layers[top]
                defer { i = top + 1 }
                guard layer.visible, layer.opacity > 0 else { continue }
                if layer.isGroup {
                    body += "\(indent)<g id=\"\(xmlEscaped(layer.name))\"\(attributes(layer))>\n"
                    if top > i { emit(parent: layer.id, range: i..<top, indent: indent + "  ") }
                    body += "\(indent)</g>\n"
                } else if let shape = layer.shape, layer.style.isEmpty, layer.mask == nil {
                    var paint = shape.fill.a == 0 ? " fill=\"none\"" : " fill=\"\(hex(shape.fill))\" fill-rule=\"evenodd\""
                    if shape.fill.a > 0 && shape.fill.a < 255 { paint += String(format: " fill-opacity=\"%.3f\"", Double(shape.fill.a) / 255) }
                    if shape.effectiveStrokeWidth > 0, let stroke = shape.stroke {
                        paint += String(format: " stroke=\"%@\" stroke-width=\"%.2f\" stroke-linejoin=\"round\" stroke-linecap=\"round\"",
                                        hex(stroke), shape.effectiveStrokeWidth)
                        if stroke.a < 255 { paint += String(format: " stroke-opacity=\"%.3f\"", Double(stroke.a) / 255) }
                    }
                    body += "\(indent)<path d=\"\(shape.svgPath)\"\(paint)\(attributes(layer))/>\n"
                } else if let text = layer.text, text.rtf == nil, text.boxWidth == nil, layer.style.isEmpty, layer.mask == nil {
                    let family = text.fontName.map { xmlEscaped($0) } ?? "-apple-system, Helvetica, Arial, sans-serif"
                    let nsFont = ImageCodec.font(family: text.fontName, size: CGFloat(text.fontSize))
                    let lineHeight = nsFont.ascender - nsFont.descender + nsFont.leading
                    body += "\(indent)<text font-family=\"\(family)\" font-size=\"\(text.fontSize)\" fill=\"\(hex(text.color))\"\(attributes(layer))>"
                    for (n, line) in text.string.components(separatedBy: "\n").enumerated() {
                        let y = text.y + Double(nsFont.ascender) + Double(lineHeight) * Double(n)
                        body += "<tspan x=\"\(text.x)\" y=\"\(String(format: "%.2f", y))\">\(xmlEscaped(line))</tspan>"
                    }
                    body += "</text>\n"
                } else {
                    var single = doc
                    single.rasterizeLayer(at: top)
                    if let image = embedded(single.layers[top].bitmap, attributes(layer)) { body += indent + image } else { failed = true }
                }
            }
        }
        emit(parent: nil, range: 0..<doc.layers.count, indent: "  ")
        if failed { return nil }
        return (header + body + "</svg>\n").data(using: .utf8)
    }

    static func export(_ bitmap: Bitmap, to url: URL, format: ExportFormat) throws {
        guard let data = encode(bitmap, format: format) else { throw CodecError.unwritable(url.lastPathComponent) }
        try data.write(to: url, options: .atomic)
    }

    /// Exports a document: PSD and SVG keep its layers, the other formats are flattened.
    static func export(_ document: Document, to url: URL, format: ExportFormat, quality: Double = 0.92,
                       properties: [CFString: Any]? = nil, dpi: Double = 300) throws {
        let data: Data?
        switch format {
        case .psd: data = PSDFile.encode(document, iccProfile: iccProfile)
        case .svg: data = svgData(document)
        default: data = encode(document.flattenedBitmap(), format: format, quality: quality, properties: properties, dpi: dpi)
        }
        guard let bytes = data else { throw CodecError.unwritable(url.lastPathComponent) }
        try bytes.write(to: url, options: .atomic)
    }

    static func save(_ document: Document, to url: URL) throws {
        try DocumentFile.encode(document).write(to: url, options: .atomic)
    }

    // MARK: Text

    static func font(family: String?, size: CGFloat) -> NSFont {
        if let family = family {
            if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return font }
            if let font = NSFont(name: family, size: size) { return font }
        }
        return NSFont.systemFont(ofSize: size)
    }

    /// The styled string a text layer is drawn from.
    static func attributedString(for text: TextContent) -> NSAttributedString {
        if let rtf = text.rtf, let styled = NSAttributedString(rtf: rtf, documentAttributes: nil), styled.length > 0 {
            return styled
        }
        let paragraph = NSMutableParagraphStyle()
        switch text.alignment ?? 0 {
        case 1: paragraph.alignment = .center
        case 2: paragraph.alignment = .right
        case 3: paragraph.alignment = .justified
        default: paragraph.alignment = .left
        }
        if let spacing = text.lineSpacing, spacing > 0 { paragraph.lineHeightMultiple = CGFloat(spacing) }
        return NSAttributedString(string: text.string, attributes: [
            .font: font(family: text.fontName, size: CGFloat(text.fontSize)),
            .foregroundColor: text.color.nsColor,
            .paragraphStyle: paragraph,
        ])
    }

    /// Rasterises text into a document-sized bitmap. With a box width the text wraps inside it.
    static func renderText(_ text: TextContent, width: Int, height: Int) -> Bitmap? {
        let string = attributedString(for: text)
        return render(width: width, height: height) { ctx in
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            if let box = text.boxWidth, box > 0 {
                string.draw(with: NSRect(x: text.x, y: text.y, width: box, height: CGFloat(height) * 4 + 10000),
                            options: [.usesLineFragmentOrigin, .usesFontLeading])
            } else {
                string.draw(at: NSPoint(x: text.x, y: text.y))
            }
            NSGraphicsContext.current = previous
        }
    }
}
