import AppKit
import ImageIO
import UniformTypeIdentifiers
import PhotoFunCore

enum ExportFormat: Int, CaseIterable {
    case png, jpeg, tiff, psd

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        case .psd: return "Photoshop (PSD)"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        case .psd: return UTType("com.adobe.photoshop-image") ?? UTType(filenameExtension: "psd") ?? .data
        }
    }

    init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        case "psd": self = .psd
        default: return nil
        }
    }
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

    static func encode(_ bitmap: Bitmap, format: ExportFormat, quality: Double = 0.92) -> Data? {
        if format == .psd { return PSDFile.encode(Document(bitmap: bitmap), iccProfile: iccProfile) }
        var source = bitmap
        if format == .jpeg {
            // JPEG has no alpha: flatten onto white.
            var flat = Bitmap(width: bitmap.width, height: bitmap.height, fill: .white)
            flat.draw(bitmap, atX: 0, y: 0)
            source = flat
        }
        guard let image = cgImage(from: source) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var options: [CFString: Any] = [:]
        if format == .jpeg { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func export(_ bitmap: Bitmap, to url: URL, format: ExportFormat) throws {
        guard let data = encode(bitmap, format: format) else { throw CodecError.unwritable(url.lastPathComponent) }
        try data.write(to: url, options: .atomic)
    }

    /// Exports a document: PSD keeps its layers, the other formats are flattened.
    static func export(_ document: Document, to url: URL, format: ExportFormat) throws {
        if format == .psd {
            try PSDFile.encode(document, iccProfile: iccProfile).write(to: url, options: .atomic)
        } else {
            try export(document.flattenedBitmap(), to: url, format: format)
        }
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

    /// Rasterises text into a document-sized bitmap.
    static func renderText(_ text: TextContent, width: Int, height: Int) -> Bitmap? {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(family: text.fontName, size: CGFloat(text.fontSize)),
            .foregroundColor: text.color.nsColor,
        ]
        let string = NSAttributedString(string: text.string, attributes: attributes)
        return render(width: width, height: height) { ctx in
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            string.draw(at: NSPoint(x: text.x, y: text.y))
            NSGraphicsContext.current = previous
        }
    }
}
