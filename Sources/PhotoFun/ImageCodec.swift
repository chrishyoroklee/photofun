import AppKit
import ImageIO
import UniformTypeIdentifiers
import PhotoFunCore

enum ExportFormat: Int, CaseIterable {
    case png, jpeg, tiff

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        }
    }

    init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        default: return nil
        }
    }
}

enum CodecError: LocalizedError {
    case unreadable(String)
    case unwritable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "“\(name)” could not be opened as an image."
        case .unwritable(let name): return "“\(name)” could not be written."
        }
    }
}

enum ImageCodec {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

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

    static func save(_ document: Document, to url: URL) throws {
        try DocumentFile.encode(document).write(to: url, options: .atomic)
    }

    // MARK: Text

    /// Rasterises a string into a document-sized bitmap with its top-left corner at (x, y).
    static func renderText(_ text: String, fontName: String?, fontSize: CGFloat, color: RGBA,
                           atX x: CGFloat, y: CGFloat, width: Int, height: Int) -> Bitmap? {
        let font = fontName.flatMap { NSFont(name: $0, size: fontSize) } ?? NSFont.systemFont(ofSize: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor]
        let string = NSAttributedString(string: text, attributes: attributes)
        return render(width: width, height: height) { ctx in
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            string.draw(at: NSPoint(x: x, y: y))
            NSGraphicsContext.current = previous
        }
    }
}
