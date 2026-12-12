// Makes the test files (photos, pdfs, media) on the fly, so nothing binary
// is checked in.

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
@testable import DropCore

/// Builds real test files in a fresh temporary folder.
final class Fixtures {
    let dir: URL
    static let capabilities = Capabilities.detect()
    let converter = Converter(capabilities: Fixtures.capabilities)
    var catalog: ActionCatalog { ActionCatalog(capabilities: Fixtures.capabilities) }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func run(_ id: String, _ inputs: [URL], options: ConversionOptions = .init()) async throws -> ConversionResult {
        guard let action = catalog.action(id: id) else { throw ConversionError.unsupported(id) }
        return try await converter.run(action, inputs: inputs, options: options)
    }

    /// A noisy photo-like image: noise stops encoders from making it trivially small.
    func photo(_ name: String = "photo.jpg", width: Int = 3000, height: Int = 2000, gps: Bool = false, text: String? = nil) throws -> URL {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 42
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 26)
                let offset = (y * context.bytesPerRow) + x * 4
                data[offset] = UInt8(clamping: x * 255 / width + noise)
                data[offset + 1] = UInt8(clamping: y * 255 / height + noise)
                data[offset + 2] = UInt8(clamping: 128 + noise)
            }
        }
        if let text {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(height) / 6, nil)
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            context.textPosition = CGPoint(x: width / 12, y: height / 2)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        let image = context.makeImage()!
        let url = dir.appendingPathComponent(name)
        let format = ImageFormat(fileExtension: url.pathExtension) ?? .jpeg
        let destination = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 37.33, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.03, kCGImagePropertyGPSLongitudeRef: "W",
            ]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return url
    }

    /// A PDF whose pages are big noisy images: what a scan looks like.
    func scannedPDF(_ name: String = "scan.pdf", pages: Int = 3) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let photo = try ImageEngine.load(try self.photo("page.png", width: 2480, height: 3508)).image
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.draw(photo, in: box)
            context.endPDFPage()
        }
        context.closePDF()
        try FileManager.default.removeItem(at: dir.appendingPathComponent("page.png"))
        return url
    }

    /// A text page with a large photo on it, like a report or a brochure.
    func illustratedPDF(_ name: String = "report.pdf") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let photo = try ImageEngine.load(try self.photo("figure.png", width: 2400, height: 1600)).image
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.draw(photo, in: CGRect(x: 60, y: 300, width: 475, height: 317))
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Quarterly report: sharp vector text survives compression.",
            attributes: [.font: NSFont.systemFont(ofSize: 16)]))
        context.textPosition = CGPoint(x: 60, y: 700)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        try FileManager.default.removeItem(at: dir.appendingPathComponent("figure.png"))
        return url
    }

    func textPDF(_ name: String = "text.pdf", pages: Int = 2) throws -> URL {
        var urls: [URL] = []
        for page in 1...pages {
            let pageURL = dir.appendingPathComponent("part-\(page).pdf")
            let text = NSAttributedString(string: "Page \(page) of the Drop test document.",
                                          attributes: [.font: NSFont.systemFont(ofSize: 18)])
            try DocumentEngine.typeset(text, to: pageURL)
            urls.append(pageURL)
        }
        let url = try PDFFixture.merge(urls, to: dir.appendingPathComponent(name))
        for part in urls { try FileManager.default.removeItem(at: part) }
        return url
    }

    func file(_ name: String, _ contents: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Generates media with ffmpeg's built-in test sources.
    func media(_ name: String, seconds: Int = 3, video: Bool = true, size: String = "1280x720", frequency: Int = 440) async throws -> URL {
        guard let ff = Fixtures.capabilities.ffmpeg else { throw ConversionError.toolMissing("ffmpeg") }
        let url = dir.appendingPathComponent(name)
        var args = ["-f", "lavfi", "-i", "sine=frequency=\(frequency):sample_rate=48000:duration=\(seconds)"]
        if video {
            args = ["-f", "lavfi", "-i", "testsrc2=size=\(size):rate=30:duration=\(seconds)"] + args
            args += ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest"]
        }
        try await ff.run(args + [url.path], duration: nil) { _ in }
        return url
    }
}

import PDFKit

enum PDFFixture {
    static func merge(_ urls: [URL], to output: URL) throws -> URL {
        let result = PDFDocument()
        for url in urls {
            let doc = PDFDocument(url: url)!
            for i in 0..<doc.pageCount { result.insert(doc.page(at: i)!.copy() as! PDFPage, at: result.pageCount) }
        }
        result.write(to: output)
        return output
    }

    static func pageCount(_ url: URL) -> Int { PDFDocument(url: url)?.pageCount ?? 0 }
}

func imageSize(_ url: URL) -> (Int, Int) {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
    return (props[kCGImagePropertyPixelWidth] as! Int, props[kCGImagePropertyPixelHeight] as! Int)
}

var hasFFmpeg: Bool { Fixtures.capabilities.ffmpeg != nil }
