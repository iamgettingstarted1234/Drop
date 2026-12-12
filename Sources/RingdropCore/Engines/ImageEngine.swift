import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image work on ImageIO and Core Graphics: hardware-accelerated decode and
/// encode, orientation handled, no external tools.
enum ImageEngine {
    struct Loaded {
        let image: CGImage
        let properties: [CFString: Any]
        let format: ImageFormat?
    }

    // MARK: Operations

    static func convert(_ input: URL, to format: ImageFormat, ctx: JobContext) throws -> String? {
        let loaded = try load(input)
        let output = ctx.output(for: input, suffix: nil, ext: format.fileExtension)
        try write(loaded.image, as: format, quality: defaultQuality(format), metadata: metadata(loaded, ctx), to: output, ctx: ctx)
        return nil
    }

    static func resize(_ input: URL, maxPixels: Int, ctx: JobContext) throws -> String? {
        let loaded = try load(input, maxPixel: maxPixels)
        let format = writableFormat(preferring: loaded.format, hasAlpha: loaded.image.hasAlpha, ctx: ctx)
        let output = ctx.output(for: input, suffix: "\(maxPixels)px", ext: format.fileExtension)
        try write(loaded.image, as: format, quality: defaultQuality(format), metadata: metadata(loaded, ctx), to: output, ctx: ctx)
        let size = "\(loaded.image.width)×\(loaded.image.height)"
        return "Resized to \(size)"
    }

    /// Finds the highest quality that fits under `bytes`: a binary search over the
    /// encoder quality, then a downscale step if even the lowest quality is too big.
    static func shrink(_ input: URL, under bytes: Int, ctx: JobContext) throws -> String? {
        let source = try load(input)
        let lossy: ImageFormat = (source.format == .heic) ? .heic : .jpeg
        let suffix = ByteFormat.suffix(bytes)

        if input.fileSize <= Int64(bytes), source.format == lossy {
            let output = ctx.output(for: input, suffix: suffix, ext: lossy.fileExtension)
            try FileManager.default.copyItem(at: input, to: output)
            return "Already under \(ByteFormat.target(bytes)); copied as is"
        }

        var image = source.image
        let pixels = Double(image.width * image.height)
        // Roughly 6 pixels per byte keeps a decent quality floor; start there for big photos.
        let budget = Double(bytes) * 6
        if pixels > budget { image = try scaled(image, by: (budget / pixels).squareRoot()) }

        func finishShrink(_ data: Data, _ quality: Double, _ width: Int, _ height: Int) throws -> String {
            let output = ctx.output(for: input, suffix: suffix, ext: lossy.fileExtension)
            try data.write(to: output)
            var note = "\(width)×\(height) at \(Int(quality * 100))% quality"
            if source.format != lossy { note += ", saved as \(lossy.title)" }
            return note
        }

        var fallback: (Data, Double, Int, Int)?
        for attempt in 0..<8 {
            ctx.progress(Double(attempt) / 8)
            if let (data, quality) = try bestFit(image, format: lossy, maxBytes: bytes) {
                // Below ~35% quality artifacts dominate; a smaller, cleaner image looks better.
                if quality < 0.35, image.width > 640, attempt < 7 {
                    fallback = fallback ?? (data, quality, image.width, image.height)
                    image = try scaled(image, by: 0.8)
                    continue
                }
                return try finishShrink(data, quality, image.width, image.height)
            }
            let smallest = try encode(image, as: lossy, quality: 0.05, metadata: nil).count
            let factor = min(0.9, max(0.3, (Double(bytes) / Double(smallest)).squareRoot() * 0.95))
            image = try scaled(image, by: factor)
            if image.width < 16 || image.height < 16 { break }
        }
        if let (data, quality, w, h) = fallback { return try finishShrink(data, quality, w, h) }

        throw ConversionError.targetUnreachable("Could not get \(input.lastPathComponent) under \(ByteFormat.target(bytes))")
    }

    /// Removes EXIF, GPS and XMP without re-encoding where ImageIO allows it.
    static func stripMetadata(_ input: URL, ctx: JobContext) throws -> String? {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let type = CGImageSourceGetType(source) else { throw ConversionError.cannotRead(input) }
        let output = ctx.output(for: input, suffix: "clean", ext: input.pathExtension)
        if let destination = CGImageDestinationCreateWithURL(output as CFURL, type, 1, nil) {
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
                kCGImageDestinationMergeMetadata: false,
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true,
            ]
            var error: Unmanaged<CFError>?
            if CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error),
               !hasPrivateMetadata(output) {
                return "Metadata removed without re-encoding"
            }
        }
        // Fallback: decode and re-encode at high quality with no metadata at all.
        let loaded = try load(input)
        let format = writableFormat(preferring: loaded.format, hasAlpha: loaded.image.hasAlpha, ctx: ctx)
        try? FileManager.default.removeItem(at: output)
        try write(loaded.image, as: format, quality: 0.95, metadata: nil, to: output, ctx: ctx)
        return "Metadata removed"
    }

    static func removeBackground(_ input: URL, ctx: JobContext) throws -> String? {
        let loaded = try load(input)
        ctx.progress(0.2)
        let cutout = try VisionEngine.removeBackground(loaded.image)
        let output = ctx.output(for: input, suffix: "cutout", ext: "png")
        try write(cutout, as: .png, quality: nil, metadata: nil, to: output, ctx: ctx)
        return nil
    }

    static func recognizeText(_ input: URL, ctx: JobContext) throws -> String? {
        let loaded = try load(input)
        ctx.progress(0.2)
        let text = try VisionEngine.recognizeText(loaded.image)
        guard !text.isEmpty else { throw ConversionError.noText }
        let output = ctx.output(for: input, suffix: "text", ext: "txt")
        try text.write(to: output, atomically: false, encoding: .utf8)
        return "\(text.split(whereSeparator: \.isNewline).count) lines found"
    }

    // MARK: Building blocks

    static func load(_ url: URL, maxPixel: Int? = nil) throws -> Loaded {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { throw ConversionError.cannotRead(url) }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let longest = max(width, height)
        if longest > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = min(maxPixel ?? longest, longest) }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ConversionError.cannotRead(url)
        }
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let format = type.flatMap { t in ImageFormat.allCases.first { $0.utType == t } }
        return Loaded(image: image, properties: properties, format: format)
    }

    static func encode(_ image: CGImage, as format: ImageFormat, quality: Double?, metadata: [CFString: Any]?) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            throw ConversionError.unsupported("writing \(format.title)")
        }
        var properties = metadata ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        if let quality, format.isLossy { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        let prepared = (!format.supportsAlpha && image.hasAlpha) ? try flattened(image) : image
        CGImageDestinationAddImage(destination, prepared, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Could not encode \(format.title)") }
        return data as Data
    }

    static func write(_ image: CGImage, as format: ImageFormat, quality: Double?, metadata: [CFString: Any]?, to url: URL, ctx: JobContext) throws {
        if ctx.capabilities.writableImageTypes.contains(format.utType.identifier) {
            try encode(image, as: format, quality: quality, metadata: metadata).write(to: url)
            return
        }
        guard format == .webp else { throw ConversionError.unsupported("writing \(format.title) on this Mac") }
        // WebP: ImageIO cannot write it, so hand a lossless PNG to cwebp or ffmpeg.
        let png = ctx.temporaryURL(ext: "png")
        try encode(image, as: .png, quality: nil, metadata: nil).write(to: png)
        let q = String(Int((quality ?? 0.85) * 100))
        let result: ProcessOutput?
        if let cwebp = ctx.capabilities.cwebp {
            result = ProcessRunner.runSync(cwebp, ["-quiet", "-q", q, png.path, "-o", url.path])
        } else if let ffmpeg = ctx.capabilities.ffmpeg, ffmpeg.has("libwebp") {
            result = ProcessRunner.runSync(ffmpeg.ffmpeg, ["-hide_banner", "-y", "-loglevel", "error", "-i", png.path, "-c:v", "libwebp", "-quality", q, url.path])
        } else {
            throw ConversionError.toolMissing("webp")
        }
        guard result?.status == 0, FileManager.default.fileExists(atPath: url.path) else {
            throw ConversionError.failed("WebP encoding failed")
        }
    }

    private static func bestFit(_ image: CGImage, format: ImageFormat, maxBytes: Int) throws -> (Data, Double)? {
        var low = 0.05, high = 0.95
        var best: (Data, Double)?
        let top = try encode(image, as: format, quality: high, metadata: nil)
        if top.count <= maxBytes { return (top, high) }
        for _ in 0..<7 {
            let mid = (low + high) / 2
            let data = try encode(image, as: format, quality: mid, metadata: nil)
            if data.count <= maxBytes {
                best = (data, mid)
                low = mid
            } else {
                high = mid
            }
        }
        if best == nil {
            let floor = try encode(image, as: format, quality: 0.05, metadata: nil)
            if floor.count <= maxBytes { best = (floor, 0.05) }
        }
        return best
    }

    static func scaled(_ image: CGImage, by factor: Double) throws -> CGImage {
        let width = max(1, Int(Double(image.width) * factor))
        let height = max(1, Int(Double(image.height) * factor))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: image.hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw ConversionError.failed("Out of memory while resizing") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ConversionError.failed("Resize failed") }
        return result
    }

    private static func flattened(_ image: CGImage) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw ConversionError.failed("Out of memory") }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let result = context.makeImage() else { throw ConversionError.failed("Flatten failed") }
        return result
    }

    private static func defaultQuality(_ format: ImageFormat) -> Double? {
        switch format {
        case .jpeg: 0.88
        case .heic, .avif: 0.75
        case .webp: 0.85
        default: nil
        }
    }

    /// Keeps EXIF, GPS, IPTC and TIFF info unless the user asked to strip it.
    private static func metadata(_ loaded: Loaded, _ ctx: JobContext) -> [CFString: Any]? {
        if ctx.options.stripMetadata { return nil }
        var result: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = loaded.properties[key] { result[key] = value }
        }
        if var tiff = loaded.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        return result
    }

    private static func writableFormat(preferring format: ImageFormat?, hasAlpha: Bool, ctx: JobContext) -> ImageFormat {
        if let format, ctx.capabilities.canWrite(format) { return format }
        return hasAlpha ? .png : .jpeg
    }

    static func hasPrivateMetadata(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return false }
        return properties[kCGImagePropertyGPSDictionary] != nil
    }
}

extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
