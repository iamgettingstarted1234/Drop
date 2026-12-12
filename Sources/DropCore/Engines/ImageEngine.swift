// Everything with images: change format, resize, strip metadata, and the
// "make it smaller than N KB" search.
//
// Notes:
// - Re-encodes straight from the source, so colour profile, bit depth and
//   orientation carry over.
// - The size target finds the largest size that fits at 70% quality, then the
//   best quality at that size. Full resolution if the budget allows.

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
        let output = ctx.output(for: input, suffix: nil, ext: format.fileExtension)
        if try transcode(input, to: format, quality: defaultQuality(format), maxPixel: nil, ctx: ctx, output: output) {
            return nil
        }
        let loaded = try load(input)
        let lossless = !(loaded.format?.isLossy ?? true)
        try write(loaded.image, as: format, quality: defaultQuality(format), metadata: metadata(loaded, ctx), to: output, ctx: ctx, lossless: lossless)
        return loaded.image.hasAlpha && !format.supportsAlpha ? "Transparency filled with white" : nil
    }

    static func resize(_ input: URL, maxPixels: Int, ctx: JobContext) throws -> String? {
        let probe = try load(input, maxPixel: maxPixels)
        let width = probe.properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = probe.properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        if max(width, height) <= maxPixels {
            throw ConversionError.alreadyOptimal("\(input.lastPathComponent) is already \(max(width, height)) px or smaller")
        }
        let format = writableFormat(preferring: probe.format, hasAlpha: probe.image.hasAlpha, ctx: ctx)
        let output = ctx.output(for: input, suffix: "\(maxPixels)px", ext: format.fileExtension)
        if try !transcode(input, to: format, quality: defaultQuality(format), maxPixel: maxPixels, ctx: ctx, output: output) {
            try write(probe.image, as: format, quality: defaultQuality(format), metadata: metadata(probe, ctx), to: output, ctx: ctx)
        }
        return "Resized to \(probe.image.width)×\(probe.image.height)"
    }

    /// Re-encodes straight from the source file, so bit depth, colour profile,
    /// orientation and metadata carry over. Returns false when this path cannot
    /// be used (ImageIO cannot write the format, or transparency would be lost).
    static func transcode(_ input: URL, to format: ImageFormat, quality: Double?, maxPixel: Int?, ctx: JobContext, output: URL) throws -> Bool {
        guard ctx.capabilities.writableImageTypes.contains(format.utType.identifier),
              let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return false }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        if (properties[kCGImagePropertyHasAlpha] as? Bool ?? false) && !format.supportsAlpha { return false }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, format.utType.identifier as CFString, 1, nil) else {
            return false
        }
        var options: [CFString: Any] = [:]
        if let quality, format.isLossy { options[kCGImageDestinationLossyCompressionQuality] = quality }
        if let maxPixel { options[kCGImageDestinationImageMaxPixelSize] = maxPixel }
        if ctx.options.stripMetadata {
            for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyExifDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary] {
                options[key] = kCFNull
            }
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Could not encode \(format.title)") }
        return true
    }

    /// Fits an image under `bytes` while keeping it as sharp as possible: first
    /// the largest size that fits at a quality that still looks clean (70%), then
    /// the highest quality that fits at that size. Full resolution is kept
    /// whenever the budget allows it.
    ///
    /// One small trial encode predicts the size that fits (JPEG and HEIC bytes
    /// grow roughly with pixel count), so only a handful of encodes run, mostly
    /// at the final size rather than at full resolution.
    static func shrink(_ input: URL, under bytes: Int, ctx: JobContext) throws -> String? {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw ConversionError.cannotRead(input)
        }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let sourceFormat = type.flatMap { t in ImageFormat.allCases.first { $0.utType == t } }
        let lossy: ImageFormat = (sourceFormat == .heic) ? .heic : .jpeg
        let suffix = ByteFormat.suffix(bytes)

        if input.fileSize <= Int64(bytes), sourceFormat == lossy {
            let output = ctx.output(for: input, suffix: suffix, ext: lossy.fileExtension)
            try FileManager.default.copyItem(at: input, to: output)
            return "Already under \(ByteFormat.target(bytes)); copied as is"
        }

        let longest = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        guard longest > 0 else { throw ConversionError.cannotRead(input) }
        // Decoding a big photo is the slow part, so decode once at a base size and
        // resample trial sizes from it; only a size above the base decodes again.
        var decoded: [Int: CGImage] = [:]
        var base: CGImage?
        func image(_ side: Int) throws -> CGImage {
            if let cached = decoded[side] { return cached }
            let made: CGImage
            if let base, side < max(base.width, base.height) {
                made = try resampled(base, longest: side)
            } else {
                made = try load(input, maxPixel: side).image
            }
            decoded[side] = made
            return made
        }
        let kept = metadata(Loaded(image: try image(min(longest, 768)), properties: properties, format: sourceFormat), ctx)
        func size(_ side: Int, _ quality: Double) throws -> Data {
            try Task.checkCancellation()
            return try encode(image(side), as: lossy, quality: quality, metadata: kept)
        }
        /// The side that should give `target` bytes, from a measurement at `side`.
        func predict(from side: Int, measured: Int, target: Double) -> Int {
            Int(Double(side) * pow(target / Double(max(1, measured)), 1 / 1.8))
        }

        let floor = 0.7
        let proxy = min(longest, 768)
        var side = min(longest, max(32, predict(from: proxy, measured: try size(proxy, floor).count, target: Double(bytes) * 0.97)))
        let baseSide = min(longest, max(1024, side * 3 / 2))
        base = try image(baseSide)
        var fits: (side: Int, data: Data)?
        var tooBig: Int?
        for step in 0..<6 {
            ctx.progress(Double(step) / 12)
            let data = try size(side, floor)
            var next: Int
            if data.count <= bytes {
                if side > (fits?.side ?? 0) { fits = (side, data) }
                if side == longest { break }
                if let tooBig { next = (side + tooBig) / 2 } else {
                    next = min(longest, max(side + 1, predict(from: side, measured: data.count, target: Double(bytes) * 0.99)))
                }
            } else {
                tooBig = min(tooBig ?? .max, side)
                if let fits { next = (side + fits.side) / 2 } else {
                    next = min(side - max(4, side / 25), predict(from: side, measured: data.count, target: Double(bytes) * 0.96))
                }
            }
            // Close enough: within 2% (or 8 px) of the largest size that fits.
            if let fits, let tooBig, tooBig - fits.side <= max(8, fits.side / 50) { break }
            next = max(32, next)
            if next == side { break }
            side = next
        }
        if fits == nil {
            let tiny = try size(32, floor)
            guard tiny.count <= bytes else {
                throw ConversionError.targetUnreachable("\(ByteFormat.target(bytes)) is too small for \(input.lastPathComponent)")
            }
            fits = (32, tiny)
        }
        side = fits!.side

        var best = fits!.data
        var bestQuality = floor
        var low = floor, high = 0.95
        for step in 0..<4 {
            ctx.progress(0.6 + Double(step) / 10)
            let mid = (low + high) / 2
            let data = try size(side, mid)
            if data.count <= bytes { best = data; bestQuality = mid; low = mid } else { high = mid }
        }

        let output = ctx.output(for: input, suffix: suffix, ext: lossy.fileExtension)
        try best.write(to: output)
        let final = try image(side)
        var note = "\(final.width)×\(final.height) at \(Int((bestQuality * 100).rounded()))% quality"
        if side == longest { note += ", full resolution" }
        if sourceFormat != lossy { note += ", saved as \(lossy.title)" }
        return note
    }

    /// Removes EXIF, GPS and XMP without re-encoding where ImageIO allows it.
    static func stripMetadata(_ input: URL, ctx: JobContext) throws -> String? {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let type = CGImageSourceGetType(source) else { throw ConversionError.cannotRead(input) }
        let output = ctx.output(for: input, suffix: "clean", ext: input.pathExtension)
        let orientation = ((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int) ?? 1
        if let destination = CGImageDestinationCreateWithURL(output as CFURL, type, 1, nil) {
            // Keep only the orientation tag: without it portrait photos show sideways.
            // (kCGImageDestinationOrientation makes the lossless copy fail outright.)
            let kept = CGImageMetadataCreateMutable()
            if orientation != 1 {
                CGImageMetadataSetValueMatchingImageProperty(kept, kCGImagePropertyTIFFDictionary,
                                                             kCGImagePropertyTIFFOrientation, orientation as CFNumber)
            }
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: kept,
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
        let target = format.fileExtension == input.pathExtension.lowercased()
            ? output : ctx.output(for: input, suffix: "clean", ext: format.fileExtension)
        try write(loaded.image, as: format, quality: 0.95, metadata: nil, to: target, ctx: ctx, lossless: !(loaded.format?.isLossy ?? true))
        return target == output ? "Metadata removed" : "Metadata removed, saved as \(format.title)"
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

    static func write(_ image: CGImage, as format: ImageFormat, quality: Double?, metadata: [CFString: Any]?, to url: URL, ctx: JobContext, lossless: Bool = false) throws {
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
            let mode = lossless ? ["-lossless", "-exact"] : ["-q", q, "-sharp_yuv"]
            result = ProcessRunner.runSync(cwebp, ["-quiet", "-metadata", "icc"] + mode + [png.path, "-o", url.path])
        } else if let ffmpeg = ctx.capabilities.ffmpeg, ffmpeg.has("libwebp") {
            let mode = lossless ? ["-lossless", "1"] : ["-quality", q]
            result = ProcessRunner.runSync(ffmpeg.ffmpeg, ["-hide_banner", "-y", "-loglevel", "error", "-i", png.path, "-c:v", "libwebp"] + mode + [url.path])
        } else {
            throw ConversionError.toolMissing("webp")
        }
        guard result?.status == 0, FileManager.default.fileExists(atPath: url.path) else {
            throw ConversionError.failed("WebP encoding failed")
        }
    }

    /// High-quality downscale of an already decoded image.
    static func resampled(_ image: CGImage, longest side: Int) throws -> CGImage {
        let scale = Double(side) / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent, bytesPerRow: 0,
            space: (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: image.hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw ConversionError.failed("Out of memory") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ConversionError.failed("Resize failed") }
        return result
    }

    private static func flattened(_ image: CGImage) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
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
        case .jpeg: 0.92
        case .heic, .avif: 0.88
        case .webp: 0.92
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
