// PDFs: combine (images too), split, compress, rotate, password, to images, to text.
// Locked PDFs are refused for every operation, not just some.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz

/// PDF work on PDFKit and Core Graphics. Page rendering runs on every core.
enum PDFEngine {
    /// Opens a PDF for any operation. A locked PDF is refused here, once, so no
    /// operation can write its pages out without the password.
    static func open(_ input: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: input) else { throw ConversionError.cannotRead(input) }
        if document.isLocked {
            throw ConversionError.failed("\(input.lastPathComponent) is locked with a password. Open it in Preview, unlock it, then try again.")
        }
        return document
    }

    // MARK: Compress

    /// PDFs with a text layer keep their text and vector art untouched; only the
    /// embedded pictures are recompressed. Scans (pages that are just images) are
    /// re-rendered as JPEG pages. If the result is not smaller, nothing is written.
    static func compress(_ input: URL, level: PDFCompression, ctx: JobContext) throws -> String? {
        let document = try open(input)
        let staging = ctx.temporaryURL(ext: "pdf")
        let note: String

        if hasTextLayer(document) {
            ctx.progress(0.3)
            guard let filter = imageFilter(level),
                  document.write(to: staging, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
            else { throw ConversionError.failed("Could not write PDF") }
            note = "Text and vector graphics kept sharp; images recompressed"
        } else {
            let pages = try renderAll(input, dpi: level.dpi, ctx: ctx) { image in
                try ImageEngine.encode(image, as: .jpeg, quality: level.quality, metadata: nil)
            }
            try writeImagePDF(pages, to: staging)
            note = "\(pages.count) scanned page\(pages.count == 1 ? "" : "s") at \(Int(level.dpi)) dpi"
        }

        let before = input.fileSize, after = staging.fileSize
        guard after > 0, after < before * 95 / 100 else {
            throw ConversionError.alreadyOptimal("\(input.lastPathComponent) is already well compressed")
        }
        let output = ctx.output(for: input, suffix: level == .balanced ? "compressed" : "small", ext: "pdf")
        try FileManager.default.moveItem(at: staging, to: output)
        return note
    }

    /// A Quartz filter (what Preview's "Reduce File Size" uses) that only touches
    /// embedded images: JPEG at the level's quality, downsampled to its dpi.
    private static func imageFilter(_ level: PDFCompression) -> QuartzFilter? {
        let scale: [String: Any] = ["ImageResolution": Int(level.dpi), "ImageScaleInterpolate": true,
                                    "ImageSizeMax": 4096, "ImageSizeMin": 0]
        let image: [String: Any] = ["Compression Quality": level.quality, "ImageCompression": "ImageJPEGCompress",
                                    "ImageScaleSettings": scale]
        return QuartzFilter(properties: [
            "Domains": ["Applications": true], "FilterType": 1, "Name": "Drop",
            "FilterData": ["ColorSettings": ["ImageSettings": image]],
        ])
    }

    /// True when the first pages carry real text (not a scan).
    static func hasTextLayer(_ document: PDFDocument) -> Bool {
        for index in 0..<min(document.pageCount, 8) {
            let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count >= 20 { return true }
        }
        return false
    }

    private static func writeImagePDF(_ pages: [RenderedPage], to url: URL) throws {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw ConversionError.failed("Could not create PDF")
        }
        for page in pages {
            guard let source = CGImageSourceCreateWithData(page.data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            var box = CGRect(origin: .zero, size: page.size)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
            context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            context.draw(image, in: box)
            context.endPDFPage()
        }
        context.closePDF()
    }

    // MARK: Convert

    static func toImages(_ input: URL, format: ImageFormat, ctx: JobContext) throws -> String? {
        let quality = format.isLossy ? 0.9 : nil
        let pages = try renderAll(input, dpi: 300, ctx: ctx) { image in
            try ImageEngine.encode(image, as: format, quality: quality, metadata: nil)
        }
        if pages.count == 1 {
            try pages[0].data.write(to: ctx.output(for: input, suffix: nil, ext: format.fileExtension))
        } else {
            let folder = ctx.output(for: input, suffix: "pages", ext: "")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let width = max(2, String(pages.count).count)
            for (index, page) in pages.enumerated() {
                let number = String(repeating: "0", count: width - String(index + 1).count) + String(index + 1)
                try page.data.write(to: folder.appendingPathComponent("page-\(number).\(format.fileExtension)"))
            }
        }
        return "\(pages.count) page\(pages.count == 1 ? "" : "s")"
    }

    /// Uses the PDF's text layer; pages without one (scans) go through on-device OCR.
    static func toText(_ input: URL, ctx: JobContext) throws -> String? {
        let document = try open(input)
        let cgDocument = CGPDFDocument(input as CFURL)
        var parts: [String] = []
        var ocrPages = 0
        for index in 0..<document.pageCount {
            ctx.progress(Double(index) / Double(max(document.pageCount, 1)))
            var text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count < 16, let page = cgDocument?.page(at: index + 1), let (image, _) = render(page, dpi: 220) {
                let recognized = (try? VisionEngine.recognizeText(image)) ?? ""
                if recognized.count > text.count { text = recognized; ocrPages += 1 }
            }
            parts.append(text)
        }
        let joined = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { throw ConversionError.noText }
        try joined.write(to: ctx.output(for: input, suffix: nil, ext: "txt"), atomically: false, encoding: .utf8)
        return ocrPages > 0 ? "\(ocrPages) scanned page\(ocrPages == 1 ? "" : "s") read with OCR" : nil
    }

    // MARK: Structure

    static func split(_ input: URL, ctx: JobContext) throws -> String? {
        let document = try open(input)
        guard document.pageCount > 1 else { throw ConversionError.alreadyOptimal("The PDF has only one page") }
        let folder = ctx.output(for: input, suffix: "pages", ext: "")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = JobContext.baseName(of: input)
        let width = max(2, String(document.pageCount).count)
        for index in 0..<document.pageCount {
            ctx.progress(Double(index) / Double(document.pageCount))
            guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            let number = String(repeating: "0", count: width - String(index + 1).count) + String(index + 1)
            guard single.write(to: folder.appendingPathComponent("\(base)-\(number).pdf")) else {
                throw ConversionError.failed("Could not write page \(index + 1)")
            }
        }
        return "\(document.pageCount) files"
    }

    static func rotate(_ input: URL, ctx: JobContext) throws -> String? {
        let document = try open(input)
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) { page.rotation = (page.rotation + 90) % 360 }
        }
        guard document.write(to: ctx.output(for: input, suffix: "rotated", ext: "pdf")) else {
            throw ConversionError.failed("Could not write PDF")
        }
        return nil
    }

    static func protect(_ input: URL, password: String, ctx: JobContext) throws -> String? {
        guard !password.isEmpty else { throw ConversionError.failed("Password is empty") }
        let document = try open(input)
        let options: [PDFDocumentWriteOption: Any] = [.userPasswordOption: password, .ownerPasswordOption: password]
        guard document.write(to: ctx.output(for: input, suffix: "protected", ext: "pdf"), withOptions: options) else {
            throw ConversionError.failed("Could not write PDF")
        }
        return nil
    }

    /// Joins PDFs and images, in the order given, into one PDF.
    static func combine(_ inputs: [URL], ctx: JobContext) throws -> String? {
        let result = PDFDocument()
        for (number, input) in inputs.enumerated() {
            ctx.progress(Double(number) / Double(inputs.count))
            if FileKind.of(input) == .pdf {
                let document = try open(input)
                for index in 0..<document.pageCount {
                    if let page = document.page(at: index)?.copy() as? PDFPage {
                        result.insert(page, at: result.pageCount)
                    }
                }
            } else {
                let image = try ImageEngine.load(input, maxPixel: 4096).image
                let width: CGFloat = 612 // US Letter width; height follows the image
                let box = CGRect(x: 0, y: 0, width: width, height: width * CGFloat(image.height) / CGFloat(image.width))
                let options: [PDFPage.ImageInitializationOption: Any] = [.mediaBox: box, .compressionQuality: 0.92, .upscaleIfSmaller: true]
                guard let page = PDFPage(image: image.nsImage, options: options) else { throw ConversionError.cannotRead(input) }
                result.insert(page, at: result.pageCount)
            }
        }
        let first = inputs[0]
        let output = ctx.output(for: first, suffix: inputs.count > 1 ? "combined" : nil, ext: "pdf")
        guard result.write(to: output) else { throw ConversionError.failed("Could not write PDF") }
        return "\(result.pageCount) page\(result.pageCount == 1 ? "" : "s")"
    }

    // MARK: Rendering

    struct RenderedPage: Sendable {
        let data: Data
        let size: CGSize
    }

    /// Renders and encodes every page in parallel. Each worker opens its own
    /// CGPDFDocument because page drawing is not safe to share across threads.
    static func renderAll(_ input: URL, dpi: CGFloat, ctx: JobContext, encode: @Sendable (CGImage) throws -> Data) throws -> [RenderedPage] {
        guard let document = CGPDFDocument(input as CFURL) else { throw ConversionError.cannotRead(input) }
        if document.isEncrypted && !document.isUnlocked {
            throw ConversionError.failed("\(input.lastPathComponent) is locked with a password. Open it in Preview, unlock it, then try again.")
        }
        let count = document.numberOfPages
        guard count > 0 else { throw ConversionError.cannotRead(input) }
        let storage = PageStorage(count: count)
        let workers = min(count, max(1, ProcessInfo.processInfo.activeProcessorCount))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            guard let local = CGPDFDocument(input as CFURL) else { return }
            var index = worker
            while index < count {
                if storage.failed { return }
                autoreleasepool {
                    if let page = local.page(at: index + 1), let (image, size) = render(page, dpi: dpi) {
                        do {
                            storage.set(index, RenderedPage(data: try encode(image), size: size))
                        } catch {
                            storage.fail()
                        }
                    } else {
                        storage.fail()
                    }
                }
                ctx.progress(Double(storage.done) / Double(count))
                index += workers
            }
        }
        guard !storage.failed else { throw ConversionError.failed("Could not render \(input.lastPathComponent)") }
        return storage.pages.compactMap { $0 }
    }

    /// Returns the rendered bitmap and the page size in points (rotation applied).
    static func render(_ page: CGPDFPage, dpi: CGFloat) -> (CGImage, CGSize)? {
        let box = page.getBoxRect(.cropBox)
        var size = box.size
        if page.rotationAngle % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let scale = dpi / 72
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        return (image, size)
    }
}

private final class PageStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var _pages: [PDFEngine.RenderedPage?]
    private var _done = 0
    private var _failed = false

    init(count: Int) { _pages = Array(repeating: nil, count: count) }

    func set(_ index: Int, _ page: PDFEngine.RenderedPage) {
        lock.lock(); _pages[index] = page; _done += 1; lock.unlock()
    }
    func fail() { lock.lock(); _failed = true; lock.unlock() }
    var failed: Bool { lock.lock(); defer { lock.unlock() }; return _failed }
    var done: Int { lock.lock(); defer { lock.unlock() }; return _done }
    var pages: [PDFEngine.RenderedPage?] { lock.lock(); defer { lock.unlock() }; return _pages }
}



extension CGImage {
    var nsImage: NSImage { NSImage(cgImage: self, size: NSSize(width: width, height: height)) }
}
