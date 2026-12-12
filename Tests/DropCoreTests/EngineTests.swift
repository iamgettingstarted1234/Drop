// Each engine on real files: what goes in, what comes out, and what it refuses.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import DropCore

// MARK: - Shared helpers

typealias EngineOp = DropCore.Operation

private func action(_ operation: EngineOp) -> Action {
    Action(id: "test", title: "test", detail: "", symbol: "star", group: .convert, operation: operation)
}

private func go(_ f: Fixtures, _ operation: EngineOp, _ inputs: [URL], options: ConversionOptions = .init()) async throws -> ConversionResult {
    try await f.converter.run(action(operation), inputs: inputs, options: options)
}

/// Small deterministic generator, so a failing case reproduces from its seed.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    mutating func bytes(_ count: Int, compressible: Bool) -> Data {
        if compressible { return Data(repeating: UInt8(truncatingIfNeeded: next()), count: count) }
        var data = Data(capacity: count)
        while data.count < count { withUnsafeBytes(of: next()) { data.append(contentsOf: $0) } }
        return data.prefix(count)
    }
}

private func properties(_ url: URL) -> [CFString: Any] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
    return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
}

private func decodes(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return false }
    return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
}

/// RGBA of one pixel (premultiplied), read after drawing the decoded image.
private func pixel(_ url: URL, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = context.data!.assumingMemoryBound(to: UInt8.self)
    let offset = y * context.bytesPerRow + x * 4
    return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]), Int(data[offset + 3]))
}

/// Left half transparent, right half opaque orange.
private func alphaPNG(_ f: Fixtures, _ name: String = "alpha.png", width: Int = 400, height: Int = 300) throws -> URL {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
    let url = f.dir.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return url
}

/// A flat, tiny JPEG: well under any realistic size target.
private func tinyJPEG(_ f: Fixtures, _ name: String = "tiny.jpg", width: Int = 200, height: Int = 150) throws -> URL {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let url = f.dir.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return url
}

/// Rewrites the file with an EXIF orientation tag (pixels untouched).
private func retag(_ url: URL, orientation: Int, as name: String, in f: Fixtures) -> URL {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let tagged = f.dir.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(tagged as CFURL, CGImageSourceGetType(source)!, 1, nil)!
    CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return tagged
}

/// Everything in the folder, hidden staging files included.
private func listing(_ dir: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
}

private func pdfText(_ url: URL) -> String { PDFDocument(url: url)?.string ?? "" }

private let writableFormats = ImageFormat.allCases.filter { Fixtures.capabilities.canWrite($0) }
private let alphaFormats = writableFormats.filter(\.supportsAlpha)
private let opaqueFormats = writableFormats.filter { !$0.supportsAlpha }

// MARK: - Images

@Suite("Engines: images")
struct ImageEngineTests {
    static let shapes: [(Int, Int)] = [(1600, 1200), (500, 2000), (2000, 260), (700, 700)]
    static let targets = [15_000, 40_000, 100_000, 300_000]

    /// Invariant: for any shape and target the result decodes, fits the budget, keeps the
    /// aspect ratio and is never larger in pixels than the input.
    @Test(arguments: shapes.flatMap { shape in targets.map { (shape.0, shape.1, $0) } })
    func shrinkFitsAnyShapeAndTarget(width: Int, height: Int, target: Int) async throws {
        let f = try Fixtures()
        let photo = try f.photo("p.jpg", width: width, height: height)
        let result = try await go(f, .imageUnder(bytes: target), [photo])
        let out = try #require(result.outputs.first)
        let label = "\(width)x\(height) target \(target)"
        #expect(out.fileSize <= Int64(target), "\(label): \(out.fileSize) bytes")
        #expect(decodes(out), "\(label) does not decode")
        let (w, h) = imageSize(out)
        #expect(w <= width && h <= height, "\(label) was upscaled to \(w)x\(h)")
        let expectedRatio = Double(width) / Double(height)
        #expect(abs(Double(w) / Double(h) - expectedRatio) / expectedRatio < 0.06, "\(label) aspect drifted: \(w)x\(h)")
        #expect(result.outputs.count == 1)
    }

    @Test(arguments: [(200, 150, 100_000), (64, 64, 5_000), (320, 240, 1_000_000)])
    func alreadySmallImageIsKeptAsIs(width: Int, height: Int, target: Int) async throws {
        let f = try Fixtures()
        let tiny = try tinyJPEG(f, width: width, height: height)
        #expect(tiny.fileSize <= Int64(target))
        let result = try await go(f, .imageUnder(bytes: target), [tiny])
        let out = result.outputs[0]
        #expect(try Data(contentsOf: out) == Data(contentsOf: tiny), "small input must not be re-encoded")
        #expect(imageSize(out) == (width, height))
    }

    @Test func shrinkingTransparentPNGGivesOpaqueJPEGWithinBudget() async throws {
        let f = try Fixtures()
        let png = try alphaPNG(f, width: 1200, height: 900)
        let result = try await go(f, .imageUnder(bytes: 20_000), [png])
        let out = result.outputs[0]
        #expect(out.pathExtension == "jpg")
        #expect(out.fileSize <= 20_000)
        let (w, h) = imageSize(out)
        #expect(w <= 1200 && h <= 900)
        let corner = pixel(out, 1, 1) // was transparent, must be flattened onto white
        #expect(corner.a == 255 && corner.r > 235 && corner.g > 235 && corner.b > 235, "\(corner)")
    }

    @Test func shrinkAppliesOrientationSoPortraitStaysPortrait() async throws {
        let f = try Fixtures()
        let base = try f.photo("raw.jpg", width: 1200, height: 800)
        let tagged = retag(base, orientation: 6, as: "tagged.jpg", in: f)
        let result = try await go(f, .imageUnder(bytes: 40_000), [tagged])
        let (w, h) = imageSize(result.outputs[0])
        #expect(w < h, "a 90-degree tagged landscape file displays as portrait; got \(w)x\(h)")
        #expect(w <= 800 && h <= 1200)
        let orientation = properties(result.outputs[0])[kCGImagePropertyOrientation] as? Int ?? 1
        #expect(orientation == 1, "pixels were rotated, so the tag must be reset")
    }

    @Test(arguments: [(1600, 1200, 1000), (1200, 1600, 777), (3000, 500, 1024), (999, 1000, 500), (2048, 2047, 2047)])
    func resizeIsExact(width: Int, height: Int, maxPixels: Int) async throws {
        let f = try Fixtures()
        let photo = try f.photo("p.jpg", width: width, height: height)
        let result = try await go(f, .imageResize(maxPixels: maxPixels), [photo])
        let (w, h) = imageSize(result.outputs[0])
        let longest = max(width, height)
        let scale = Double(maxPixels) / Double(longest)
        #expect(max(w, h) == maxPixels, "longest side \(max(w, h)) != \(maxPixels)")
        if abs(width - height) > 4 { #expect(width > height ? w > h : h > w, "orientation of shape changed") }
        #expect(abs(w - Int((Double(width) * scale).rounded())) <= 1)
        #expect(abs(h - Int((Double(height) * scale).rounded())) <= 1)
    }

    @Test(arguments: [(800, 600, 800), (800, 600, 801), (800, 600, 4000), (600, 800, 800), (50, 50, 2048)])
    func resizeNeverUpscales(width: Int, height: Int, maxPixels: Int) async throws {
        let f = try Fixtures()
        let photo = try f.photo("p.jpg", width: width, height: height)
        let error = await #expect(throws: ConversionError.self) { try await go(f, .imageResize(maxPixels: maxPixels), [photo]) }
        if case .alreadyOptimal = error {} else { Issue.record("expected alreadyOptimal, got \(String(describing: error))") }
        #expect(listing(f.dir) == ["p.jpg"])
    }

    @Test func resizeKeepsTransparency() async throws {
        let f = try Fixtures()
        let png = try alphaPNG(f, width: 800, height: 600)
        let out = try await go(f, .imageResize(maxPixels: 400), [png]).outputs[0]
        #expect(imageSize(out) == (400, 300))
        #expect(pixel(out, 20, 150).a < 10)
        #expect(pixel(out, 380, 150).a > 245)
    }

    @Test func resizeKeepsOrientationTag() async throws {
        let f = try Fixtures()
        let tagged = retag(try f.photo("raw.jpg", width: 1000, height: 600), orientation: 6, as: "tagged.jpg", in: f)
        let out = try await go(f, .imageResize(maxPixels: 500), [tagged]).outputs[0]
        let props = properties(out)
        #expect(props[kCGImagePropertyOrientation] as? Int == 6)
        #expect(max(imageSize(out).0, imageSize(out).1) == 500)
    }

    @Test(arguments: alphaFormats)
    func convertRoundTripKeepsSizeAndAlpha(format: ImageFormat) async throws {
        let f = try Fixtures()
        let png = try alphaPNG(f)
        let out = try await go(f, .imageConvert(format), [png]).outputs[0]
        #expect(out.pathExtension == format.fileExtension)
        #expect(imageSize(out) == (400, 300), "\(format)")
        #expect(pixel(out, 20, 150).a < 20, "\(format): transparent area lost")
        #expect(pixel(out, 380, 150).a > 235, "\(format): opaque area lost")
        // and back again
        let back = try await go(f, .imageConvert(.png), [out]).outputs[0]
        #expect(imageSize(back) == (400, 300), "\(format) round trip")
        #expect(pixel(back, 20, 150).a < 20)
    }

    @Test(arguments: opaqueFormats)
    func formatsWithoutAlphaFlattenOntoWhite(format: ImageFormat) async throws {
        let f = try Fixtures()
        let png = try alphaPNG(f)
        let result = try await go(f, .imageConvert(format), [png])
        let out = result.outputs[0]
        #expect(imageSize(out) == (400, 300))
        let p = pixel(out, 20, 150)
        #expect(p.a == 255 && p.r > 235 && p.g > 235 && p.b > 235, "\(format) \(p)")
        #expect(result.note?.contains("Transparency") == true)
    }

    @Test(arguments: writableFormats.filter { $0 != .gif }) // GIF's 256 colours blur noise; sizes are still checked elsewhere
    func convertingAPhotoKeepsDimensionsAndDecodes(format: ImageFormat) async throws {
        let f = try Fixtures()
        let photo = try f.photo("p.jpg", width: 640, height: 480)
        let out = try await go(f, .imageConvert(format), [photo]).outputs[0]
        #expect(decodes(out))
        #expect(imageSize(out) == (640, 480), "\(format)")
    }

    @Test func convertKeepsOrientationTag() async throws {
        let f = try Fixtures()
        let tagged = retag(try f.photo("raw.jpg", width: 600, height: 400), orientation: 8, as: "tagged.jpg", in: f)
        let out = try await go(f, .imageConvert(.tiff), [tagged]).outputs[0]
        #expect(properties(out)[kCGImagePropertyOrientation] as? Int == 8)
        #expect(imageSize(out) == (600, 400))
    }

    @Test(arguments: [ImageFormat.jpeg, .tiff, .heic].filter { Fixtures.capabilities.canWrite($0) })
    func stripRemovesGPSAndKeepsOrientation(format: ImageFormat) async throws {
        let f = try Fixtures()
        let base = try f.photo("raw.\(format.fileExtension)", width: 500, height: 300, gps: true)
        let tagged = retag(base, orientation: 6, as: "tagged.\(format.fileExtension)", in: f)
        #expect(ImageEngine.hasPrivateMetadata(tagged), "fixture must carry GPS")
        let out = try await go(f, .imageStripMetadata, [tagged]).outputs[0]
        #expect(!ImageEngine.hasPrivateMetadata(out))
        let props = properties(out)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        #expect(props[kCGImagePropertyOrientation] as? Int == 6, "\(format) lost orientation")
        #expect(decodes(out))
        let (w, h) = imageSize(out)
        #expect(Set([w, h]) == [500, 300])
    }

    @Test func stripOnPictureWithoutMetadataStillWorks() async throws {
        let f = try Fixtures()
        let out = try await go(f, .imageStripMetadata, [try alphaPNG(f)]).outputs[0]
        #expect(imageSize(out) == (400, 300))
        #expect(pixel(out, 20, 150).a < 10)
    }

    @Test(arguments: [0, 20, 80]) // milliseconds before cancelling
    func cancelledShrinkLeavesNothingBehind(delay: Int) async throws {
        let f = try Fixtures()
        let photo = try f.photo("big.jpg", width: 2400, height: 1800)
        let before = listing(f.dir)
        let task = start(f, .imageUnder(bytes: 30_000), [photo])
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        task.cancel()
        switch await task.result {
        case .failure: #expect(listing(f.dir) == before, "cancelled job left files: \(listing(f.dir).subtracting(before))")
        case .success(let result): #expect(result.outputs.count == 1) // finished before the cancel landed
        }
    }

    @Test func failedBatchLeavesNothingBehind() async throws {
        let f = try Fixtures()
        let broken = try f.file("broken.png", "nope")
        for op in [EngineOp.imageConvert(.jpeg), .imageResize(maxPixels: 100), .imageUnder(bytes: 10_000), .imageStripMetadata] {
            await #expect(throws: ConversionError.self) { try await go(f, op, [broken]) }
        }
        #expect(listing(f.dir) == ["broken.png"])
    }
}

// MARK: - PDF

@Suite("Engines: PDF")
struct PDFEngineTests {
    @Test(arguments: [(1, 1), (2, 3), (4, 2), (1, 6)])
    func combineAddsUpPagesInOrder(first: Int, second: Int) async throws {
        let f = try Fixtures()
        let a = try f.textPDF("a.pdf", pages: first)
        let b = try f.textPDF("b.pdf", pages: second)
        let result = try await go(f, .combinePDF, [a, b])
        let out = try #require(PDFDocument(url: result.outputs[0]))
        #expect(out.pageCount == first + second)
        let expected = (1...first).map { "Page \($0) of" } + (1...second).map { "Page \($0) of" }
        for (index, text) in expected.enumerated() {
            #expect(out.page(at: index)?.string?.contains(text) == true, "page \(index + 1) should contain \(text)")
        }
        #expect(a.fileSize > 0 && PDFFixture.pageCount(a) == first, "inputs untouched")
    }

    @Test func combineMixesPDFsAndImagesInGivenOrder() async throws {
        let f = try Fixtures()
        let a = try f.textPDF("a.pdf", pages: 2)
        let photo = try f.photo("shot.png", width: 600, height: 400)
        let c = try f.textPDF("c.pdf", pages: 1)
        let out = try #require(PDFDocument(url: try await go(f, .combinePDF, [a, photo, c]).outputs[0]))
        #expect(out.pageCount == 4)
        #expect(out.page(at: 0)?.string?.contains("Page 1") == true)
        #expect((out.page(at: 2)?.string ?? "").isEmpty, "the image page has no text layer")
        #expect(out.page(at: 3)?.string?.contains("Page 1") == true)
        let imagePage = out.page(at: 2)!.bounds(for: .mediaBox)
        #expect(abs(imagePage.width / imagePage.height - 1.5) < 0.01, "image aspect kept on its page")
    }

    @Test func singleImageBecomesOnePagePDF() async throws {
        let f = try Fixtures()
        let photo = try f.photo("shot.jpg", width: 500, height: 500)
        let result = try await go(f, .combinePDF, [photo])
        #expect(result.outputs[0].lastPathComponent == "shot.pdf")
        #expect(PDFFixture.pageCount(result.outputs[0]) == 1)
    }

    @Test(arguments: [(1, ImageFormat.png), (3, .png), (3, .jpeg), (12, .png)])
    func toImagesMakesOneImagePerPage(pages: Int, format: ImageFormat) async throws {
        let f = try Fixtures()
        let pdf = try f.textPDF("doc.pdf", pages: pages)
        let result = try await go(f, .pdfToImages(format), [pdf])
        let out = try #require(result.outputs.first)
        var files: [URL]
        if pages == 1 {
            files = [out]
        } else {
            #expect(out.lastPathComponent == "doc-pages")
            let names = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
            #expect(names.count == pages)
            #expect(names == (1...pages).map { String(format: "page-%02d.%@", $0, format.fileExtension) }, "zero-padded and ordered")
            files = names.map { out.appendingPathComponent($0) }
        }
        // Compare with the PDF's own page, not A4: the fixture uses the system
        // paper size, which is US Letter on GitHub's runners.
        let box = try #require(CGPDFDocument(pdf as CFURL)?.page(at: 1)).getBoxRect(.cropBox)
        for file in files {
            #expect(decodes(file))
            let (w, h) = imageSize(file)
            #expect(abs(Double(w) / Double(h) - box.width / box.height) < 0.01, "\(w)x\(h) for a \(box.size) page")
            #expect(abs(Double(w) - box.width * 300 / 72) <= 1, "rendered at 300 dpi")
        }
    }

    @Test(arguments: [PDFCompression.balanced, .strong])
    func compressKeepsTextAndNeverGrows(level: PDFCompression) async throws {
        let f = try Fixtures()
        let report = try f.illustratedPDF()
        let result = try await go(f, .pdfCompress(level), [report])
        let out = result.outputs[0]
        #expect(out.fileSize < report.fileSize)
        #expect(PDFFixture.pageCount(out) == 1)
        #expect(pdfText(out).contains("sharp vector text survives compression"))
    }

    @Test(arguments: [PDFCompression.balanced, .strong])
    func compressedScanKeepsEveryPage(level: PDFCompression) async throws {
        let f = try Fixtures()
        let scan = try f.scannedPDF(pages: 2)
        let result = try await go(f, .pdfCompress(level), [scan])
        #expect(PDFFixture.pageCount(result.outputs[0]) == 2)
        #expect(result.outputs[0].fileSize <= scan.fileSize)
    }

    @Test func compressNeverWritesAGrowingFile() async throws {
        let f = try Fixtures()
        let text = try f.textPDF("t.pdf", pages: 2) // nothing to squeeze
        do {
            let result = try await go(f, .pdfCompress(.strong), [text])
            #expect(result.outputBytes <= text.fileSize)
        } catch let error as ConversionError {
            #expect(error.isInformational)
            #expect(listing(f.dir) == ["t.pdf"], "nothing may be written when it would not help")
        }
    }

    private static let operations: [EngineOp] = [
        .pdfCompress(.balanced), .pdfCompress(.strong), .pdfToImages(.png), .pdfToText, .pdfSplit, .pdfRotate,
        .pdfProtect(password: "pw"), .combinePDF,
    ]

    /// Split and merge of a locked PDF are covered by the test below.
    private static let lockedOperations = operations.filter { $0 != .pdfSplit && $0 != .combinePDF }

    @Test(arguments: lockedOperations)
    func passwordProtectedPDFFailsCleanly(operation: EngineOp) async throws {
        let f = try Fixtures()
        let source = try f.textPDF("plain.pdf", pages: 3)
        let locked = try await go(f, .pdfProtect(password: "s3cret"), [source]).outputs[0]
        #expect(PDFDocument(url: locked)?.isLocked == true)
        try FileManager.default.removeItem(at: source)
        let before = listing(f.dir)
        let error = await #expect(throws: ConversionError.self) { try await go(f, operation, [locked]) }
        #expect(error?.isInformational == false, "\(operation): \(String(describing: error))")
        #expect(listing(f.dir) == before, "\(operation) left files: \(listing(f.dir).subtracting(before))")
    }

    @Test(arguments: [EngineOp.pdfSplit, .combinePDF])
    func lockedPDFIsNotSplitOrMerged(operation: EngineOp) async throws {
        let f = try Fixtures()
        let locked = try await go(f, .pdfProtect(password: "s3cret"), [try f.textPDF("plain.pdf", pages: 3)]).outputs[0]
        await #expect(throws: ConversionError.self) { try await go(f, operation, [locked]) }
    }

    @Test func protectedPDFRequiresPassword() async throws {
        let f = try Fixtures()
        let locked = try await go(f, .pdfProtect(password: "abc"), [try f.textPDF("p.pdf", pages: 2)]).outputs[0]
        let doc = try #require(PDFDocument(url: locked))
        #expect(doc.isEncrypted && doc.isLocked)
        #expect(!doc.unlock(withPassword: "wrong"))
        #expect(doc.unlock(withPassword: "abc"))
        #expect(doc.pageCount == 2)
    }

    @Test(arguments: operations)
    func corruptPDFFailsCleanly(operation: EngineOp) async throws {
        let f = try Fixtures()
        var rng = SplitMix(seed: 7)
        let garbage = f.dir.appendingPathComponent("garbage.pdf")
        try (Data("%PDF-1.7\n".utf8) + rng.bytes(3000, compressible: false)).write(to: garbage)
        let empty = f.dir.appendingPathComponent("empty.pdf")
        try Data().write(to: empty)
        let before = listing(f.dir)
        for bad in [garbage, empty] {
            await #expect(throws: ConversionError.self, "\(operation) on \(bad.lastPathComponent)") { try await go(f, operation, [bad]) }
        }
        #expect(listing(f.dir) == before)
    }

    @Test func truncatedPDFEitherRepairsOrErrors() async throws {
        let f = try Fixtures()
        let full = try Data(contentsOf: try f.textPDF("full.pdf", pages: 3))
        let cut = f.dir.appendingPathComponent("cut.pdf")
        try full.prefix(full.count / 2).write(to: cut)
        let before = listing(f.dir)
        do {
            let out = try await go(f, .pdfRotate, [cut]).outputs[0]
            #expect(PDFFixture.pageCount(out) > 0)
        } catch is ConversionError {
            #expect(listing(f.dir) == before)
        }
    }

    @Test func splitMakesOneFilePerPage() async throws {
        let f = try Fixtures()
        let result = try await go(f, .pdfSplit, [try f.textPDF("doc.pdf", pages: 11)])
        let names = try FileManager.default.contentsOfDirectory(atPath: result.outputs[0].path).sorted()
        #expect(names.count == 11)
        for (index, name) in names.enumerated() {
            let page = result.outputs[0].appendingPathComponent(name)
            #expect(PDFFixture.pageCount(page) == 1)
            #expect(pdfText(page).contains("Page \(index + 1) of"), "\(name) holds the wrong page")
        }
    }

    @Test func cancelledPDFJobsLeaveNothingBehind() async throws {
        let f = try Fixtures()
        let scan = try f.scannedPDF(pages: 2)
        let before = listing(f.dir)
        let task = start(f, .pdfToImages(.png), [scan])
        task.cancel()
        if case .failure = await task.result {
            #expect(listing(f.dir) == before)
        }
    }
}

// MARK: - Archives

private struct TreeSnapshot: Equatable {
    var entries: [String: Data?] // nil means directory
}

private func snapshot(_ root: URL) throws -> TreeSnapshot {
    let fm = FileManager.default
    var result: [String: Data?] = [:]
    for sub in try fm.subpathsOfDirectory(atPath: root.path) {
        var isDirectory: ObjCBool = false
        let path = root.appendingPathComponent(sub).path
        _ = fm.fileExists(atPath: path, isDirectory: &isDirectory)
        result[sub.precomposedStringWithCanonicalMapping] = isDirectory.boolValue ? .some(nil) : .some(try Data(contentsOf: URL(fileURLWithPath: path)))
    }
    return TreeSnapshot(entries: result)
}

/// A random nested tree with awkward names, empty files, empty folders and mixed compressibility.
@discardableResult
private func makeTree(at root: URL, seed: UInt64) throws -> Int {
    var rng = SplitMix(seed: seed)
    let names = ["alpha", "beta gamma", "café", "日本語", "emoji 🎉 party", "Ünï cödé", "two  spaces", "dot.name.ext", "UPPER", ".hidden file", "x"]
    let sizes = [0, 1, 255, 4096, 20_000, 70_000]
    let fm = FileManager.default
    var count = 0
    func fill(_ dir: URL, depth: Int) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<(1 + rng.int(5)) {
            let name = names[rng.int(names.count)] + (index > 0 ? " \(index)" : "")
            let url = dir.appendingPathComponent(name)
            if depth < 3, rng.int(3) == 0 {
                try fill(url, depth: depth + 1)
            } else {
                try rng.bytes(sizes[rng.int(sizes.count)], compressible: rng.int(2) == 0).write(to: url)
            }
            count += 1
        }
    }
    try fill(root, depth: 0)
    return count
}

@Suite("Engines: archives")
struct ArchiveEngineTests {
    static let treeCases: [(ArchiveFormat, UInt64)] = [ArchiveFormat.zip, .tarGz].flatMap { format in
        (1...6).map { (format, UInt64($0)) }
    }

    @Test(arguments: treeCases)
    func randomTreeRoundTripsByteForByte(format: ArchiveFormat, seed: UInt64) async throws {
        let f = try Fixtures()
        let root = f.dir.appendingPathComponent("Tree Ünï \(seed)")
        try makeTree(at: root, seed: seed)
        let expected = try snapshot(root)
        let archive = try await go(f, .archiveCreate(format), [root]).outputs[0]
        #expect(archive.lastPathComponent == "Tree Ünï \(seed).\(format.fileExtension)")
        let out = f.dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let extracted = try await go(f, .archiveExtract, [archive], options: .init(outputDirectory: out)).outputs[0]
        #expect(extracted.deletingLastPathComponent().resolvingSymlinksInPath().path == out.resolvingSymlinksInPath().path)
        let actual = try snapshot(extracted)
        // Compare as sets: macOS 15's String ordering puts emoji names in a
        // different order than newer systems, and order is not what is tested.
        #expect(Set(actual.entries.keys) == Set(expected.entries.keys), "seed \(seed) \(format): entry list differs")
        for (path, data) in expected.entries where actual.entries[path] != nil {
            #expect(actual.entries[path]! == data, "seed \(seed) \(format): \(path) differs")
        }
    }

    @Test(.enabled(if: Fixtures.capabilities.sevenZip != nil))
    func sevenZipRoundTrips() async throws {
        let f = try Fixtures()
        let root = f.dir.appendingPathComponent("Seven")
        try makeTree(at: root, seed: 99)
        let expected = try snapshot(root)
        let archive = try await go(f, .archiveCreate(.sevenZip), [root]).outputs[0]
        let out = f.dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let extracted = try await go(f, .archiveExtract, [archive], options: .init(outputDirectory: out)).outputs[0]
        #expect(try snapshot(extracted) == expected)
    }

    @Test func multipleInputsKeepEachItem() async throws {
        let f = try Fixtures()
        var rng = SplitMix(seed: 5)
        let files = try (0..<4).map { index -> (URL, Data) in
            let data = rng.bytes(1000 * index, compressible: false)
            let url = f.dir.appendingPathComponent("file \(index) é.bin")
            try data.write(to: url)
            return (url, data)
        }
        for format in [ArchiveFormat.zip, .tarGz] {
            let archive = try await go(f, .archiveCreate(format), files.map(\.0)).outputs[0]
            let out = f.dir.appendingPathComponent("out-\(format.rawValue)")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let folder = try await go(f, .archiveExtract, [archive], options: .init(outputDirectory: out)).outputs[0]
            for (url, data) in files {
                #expect(try Data(contentsOf: folder.appendingPathComponent(url.lastPathComponent)) == data, "\(format) \(url.lastPathComponent)")
            }
        }
    }

    @Test(arguments: [1, 2, 3])
    func gzipRoundTrips(seed: UInt64) async throws {
        let f = try Fixtures()
        var rng = SplitMix(seed: seed)
        let data = rng.bytes(5000 + rng.int(150_000), compressible: seed % 2 == 0)
        let plain = f.dir.appendingPathComponent("payload \(seed).dat")
        try data.write(to: plain)
        let result = ProcessRunner.runSync(ArchiveEngine.gzip, ["-k", plain.path])
        #expect(result?.status == 0)
        let gz = f.dir.appendingPathComponent("payload \(seed).dat.gz")
        try FileManager.default.removeItem(at: plain)
        let out = try await go(f, .archiveExtract, [gz]).outputs[0]
        #expect(out.lastPathComponent == "payload \(seed).dat")
        #expect(try Data(contentsOf: out) == data)
    }

    // MARK: hostile archives

    /// A minimal ustar tar with arbitrary entry names.
    private func tar(_ entries: [(name: String, body: Data, type: Character, link: String)]) -> Data {
        var archive = Data()
        for entry in entries {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at offset: Int, max: Int) {
                for (index, byte) in text.utf8.prefix(max).enumerated() { header[offset + index] = byte }
            }
            put(entry.name, at: 0, max: 100)
            put("0000644", at: 100, max: 7)
            put("0000000", at: 108, max: 7)
            put("0000000", at: 116, max: 7)
            put(String(entry.body.count, radix: 8).leftPad(11), at: 124, max: 11)
            put("00000000000", at: 136, max: 11)
            put("        ", at: 148, max: 8)
            header[156] = entry.type.asciiValue!
            put(entry.link, at: 157, max: 100)
            put("ustar", at: 257, max: 5)
            put("00", at: 263, max: 2)
            let sum = header.reduce(0) { $0 + Int($1) }
            put(String(sum, radix: 8).leftPad(6), at: 148, max: 6)
            header[154] = 0
            header[155] = 0x20
            archive.append(contentsOf: header)
            archive.append(entry.body)
            archive.append(Data(repeating: 0, count: (512 - entry.body.count % 512) % 512))
        }
        archive.append(Data(repeating: 0, count: 1024))
        return archive
    }

    /// A stored (uncompressed) zip with arbitrary entry names.
    private func zip(_ entries: [(name: String, body: Data)]) -> Data {
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
            }
            return ~crc
        }
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var out = Data(), central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8), crc = crc32(entry.body), offset = UInt32(out.count)
            out += le(UInt32(0x0403_4b50)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0x21))
            out += le(crc) + le(UInt32(entry.body.count)) + le(UInt32(entry.body.count)) + le(UInt16(name.count)) + le(UInt16(0)) + name + entry.body
            central += le(UInt32(0x0201_4b50)) + le(UInt16(20)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0x21))
            central += le(crc) + le(UInt32(entry.body.count)) + le(UInt32(entry.body.count)) + le(UInt16(name.count))
            central += le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0)) + le(offset) + name
        }
        let start = UInt32(out.count)
        out += central
        out += le(UInt32(0x0605_4b50)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(entries.count)) + le(UInt16(entries.count))
        out += le(UInt32(central.count)) + le(start) + le(UInt16(0))
        return out
    }

    @Test(arguments: ["tar", "zip"])
    func traversalEntriesNeverEscape(kind: String) async throws {
        let f = try Fixtures()
        let token = UUID().uuidString
        let evilRelative = "escape-\(token).txt"
        let evilAbsolute = "/tmp/drop-abs-\(token).txt"
        defer { try? FileManager.default.removeItem(atPath: evilAbsolute) }
        let body = Data("pwned".utf8), ok = Data("fine".utf8)
        let inDir = f.dir.appendingPathComponent("in"), outDir = f.dir.appendingPathComponent("out")
        for dir in [inDir, outDir] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let archive = inDir.appendingPathComponent("evil.\(kind)")
        let names = ["../\(evilRelative)", "../../\(evilRelative)", "a/../../\(evilRelative)", evilAbsolute]
        if kind == "tar" {
            try tar(names.map { ($0, body, "0", "") } + [("ok.txt", ok, "0", "")]).write(to: archive)
        } else {
            try zip(names.map { ($0, body) } + [("ok.txt", ok)]).write(to: archive)
        }
        // Either refusing the archive or skipping the bad entries is acceptable; writing outside is not.
        let result = try? await go(f, .archiveExtract, [archive], options: .init(outputDirectory: outDir))
        let fm = FileManager.default
        let candidates = [fm.temporaryDirectory, f.dir, inDir, outDir, outDir.appendingPathComponent("evil"),
                          fm.temporaryDirectory.deletingLastPathComponent()]
        for dir in candidates {
            #expect(!fm.fileExists(atPath: dir.appendingPathComponent(evilRelative).path), "escaped into \(dir.path)")
        }
        #expect(!fm.fileExists(atPath: evilAbsolute), "absolute path honoured")
        if let result {
            for output in result.outputs where output.hasDirectoryPath || (try? output.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for sub in (try? fm.subpathsOfDirectory(atPath: output.path)) ?? [] {
                    #expect(!sub.contains(evilRelative), "kept hostile entry \(sub)")
                }
            }
        }
        #expect(!listing(fm.temporaryDirectory).contains { $0.hasPrefix("escape-") && $0.contains(token) })
    }

    @Test func escapingSymlinksAreRemovedByExtract() async throws {
        let f = try Fixtures()
        let pack = f.dir.appendingPathComponent("Pack")
        try FileManager.default.createDirectory(at: pack.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: pack.appendingPathComponent("docs/a.txt"))
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: pack.appendingPathComponent("abs").path, withDestinationPath: "/etc/hosts")
        try fm.createSymbolicLink(atPath: pack.appendingPathComponent("rel").path, withDestinationPath: "../../../../etc")
        try fm.createSymbolicLink(atPath: pack.appendingPathComponent("docs/up").path, withDestinationPath: "../../outside")
        try fm.createSymbolicLink(atPath: pack.appendingPathComponent("fine").path, withDestinationPath: "docs/a.txt")
        let archive = f.dir.appendingPathComponent("pack.tar.gz")
        let made = ProcessRunner.runSync(ArchiveEngine.tar, ["--no-mac-metadata", "-czf", archive.path, "-C", f.dir.path, "Pack"])
        #expect(made?.status == 0)
        try fm.removeItem(at: pack)
        let out = f.dir.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let extracted = try await go(f, .archiveExtract, [archive], options: .init(outputDirectory: out)).outputs[0]
        #expect(fm.fileExists(atPath: extracted.appendingPathComponent("docs/a.txt").path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: extracted.appendingPathComponent("fine").path)) == "docs/a.txt")
        for gone in ["abs", "rel"] {
            #expect((try? fm.destinationOfSymbolicLink(atPath: extracted.appendingPathComponent(gone).path)) == nil, "\(gone) survived")
        }
    }

    @Test
    func linksLeavingTheExtractedFolderAreRemoved() async throws {
        let f = try Fixtures()
        let pack = f.dir.appendingPathComponent("Pack")
        try FileManager.default.createDirectory(at: pack.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: pack.appendingPathComponent("docs/a.txt"))
        try FileManager.default.createSymbolicLink(atPath: pack.appendingPathComponent("docs/up").path, withDestinationPath: "../../outside")
        let archive = f.dir.appendingPathComponent("pack.tar.gz")
        _ = ProcessRunner.runSync(ArchiveEngine.tar, ["--no-mac-metadata", "-czf", archive.path, "-C", f.dir.path, "Pack"])
        try FileManager.default.removeItem(at: pack)
        let extracted = try await go(f, .archiveExtract, [archive]).outputs[0]
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: extracted.appendingPathComponent("docs/up").path)) == nil)
    }

    @Test func corruptAndEmptyArchivesFailCleanly() async throws {
        let f = try Fixtures()
        var rng = SplitMix(seed: 3)
        let before = ["bad.zip", "bad.tar.gz", "bad.gz", "empty.zip"]
        try rng.bytes(2000, compressible: false).write(to: f.dir.appendingPathComponent("bad.zip"))
        try rng.bytes(2000, compressible: false).write(to: f.dir.appendingPathComponent("bad.tar.gz"))
        try rng.bytes(2000, compressible: false).write(to: f.dir.appendingPathComponent("bad.gz"))
        try Data().write(to: f.dir.appendingPathComponent("empty.zip"))
        for name in before {
            await #expect(throws: ConversionError.self, "\(name)") { try await go(f, .archiveExtract, [f.dir.appendingPathComponent(name)]) }
        }
        #expect(listing(f.dir) == Set(before))
    }

    @Test func cancelledArchiveLeavesNothingBehind() async throws {
        let f = try Fixtures()
        let root = f.dir.appendingPathComponent("Big")
        try makeTree(at: root, seed: 11)
        let before = listing(f.dir)
        let task = start(f, .archiveCreate(.zip), [root])
        task.cancel()
        if case .failure = await task.result { #expect(listing(f.dir) == before) }
    }
}

private extension String {
    func leftPad(_ width: Int) -> String { String(repeating: "0", count: max(0, width - count)) + self }
}

// MARK: - Documents

@Suite("Engines: documents")
struct DocumentEngineTests {
    struct Source: Sendable, CustomTestStringConvertible {
        let name: String
        let contents: String
        let keyword: String
        var testDescription: String { name }
    }

    static let sources = [
        Source(name: "note.txt", contents: "Drop engine check: café 日本語 naïve\nSecond line here.\n", keyword: "Drop engine"),
        Source(name: "notes.md", contents: "# Heading Drop\n\nBody with **bold** café 日本語 and a list:\n\n- one\n- two\n", keyword: "Heading Drop"),
        Source(name: "table.csv", contents: "name,qty\nApple,3\n\"Banana, ripe\",5\n", keyword: "Banana, ripe"),
        Source(name: "page.html", contents: "<html><head><meta charset=\"utf-8\"></head><body><h1>Drop page</h1><p>café 日本語</p></body></html>", keyword: "Drop page"),
    ]

    private static func text(of url: URL, format: DocumentFormat) -> String {
        switch format {
        case .pdf: return pdfText(url)
        case .txt: return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        case .html:
            // Read as text: NSAttributedString's HTML import runs WebKit, which
            // is not reliable from parallel test threads.
            return ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
        default:
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
        }
    }

    @Test(arguments: sources, DocumentFormat.allCases)
    func conversionKeepsTheText(source: Source, format: DocumentFormat) async throws {
        let f = try Fixtures()
        let input = try f.file(source.name, source.contents)
        guard input.pathExtension != format.fileExtension else { return }
        let result = try await go(f, .documentConvert(format), [input])
        let out = try #require(result.outputs.first)
        #expect(out.pathExtension == format.fileExtension)
        #expect(out.fileSize > 20, "\(source.name) -> \(format): \(out.fileSize) bytes")
        let text = Self.text(of: out, format: format).precomposedStringWithCanonicalMapping
        #expect(text.contains(source.keyword), "\(source.name) -> \(format): text lost; got \(text.prefix(120))")
        if format != .pdf, source.contents.contains("日本語") {
            #expect(text.contains("café") && text.contains("日本語"), "\(source.name) -> \(format): unicode lost")
        }
        if format == .pdf { #expect(PDFFixture.pageCount(out) >= 1) }
    }

    @Test
    func htmlWithoutCharsetKeepsUnicode() async throws {
        let f = try Fixtures()
        let input = try f.file("bare.html", "<html><body><p>café 日本語</p></body></html>")
        let out = try await go(f, .documentConvert(.txt), [input]).outputs[0]
        #expect(try String(contentsOf: out, encoding: .utf8).contains("café 日本語"))
    }

    @Test(arguments: [DocumentFormat.docx, .rtf, .odt, .html])
    func officeFormatsReadBackToText(format: DocumentFormat) async throws {
        let f = try Fixtures()
        let input = try f.file("note.txt", "Drop engine check: café 日本語\nSecond line.\n")
        let made = try await go(f, .documentConvert(format), [input]).outputs[0]
        let back = try await go(f, .documentConvert(.txt), [made]).outputs[0]
        let text = try String(contentsOf: back, encoding: .utf8).precomposedStringWithCanonicalMapping
        #expect(text.contains("Drop engine check: café 日本語"), "\(format) -> txt: \(text)")
        #expect(text.contains("Second line."))
    }

    @Test func csvKeepsEveryCell() async throws {
        let f = try Fixtures()
        var rng = SplitMix(seed: 21)
        let cells = (0..<30).map { "cell\($0)x\(rng.int(1000))" }
        let rows = stride(from: 0, to: 30, by: 3).map { cells[$0..<$0 + 3].joined(separator: ",") }
        let csv = try f.file("grid.csv", rows.joined(separator: "\n") + "\n")
        let html = try String(contentsOf: try await go(f, .documentConvert(.html), [csv]).outputs[0], encoding: .utf8)
        for cell in cells { #expect(html.contains(cell), "\(cell) missing from HTML") }
    }
}

// MARK: - JobContext

@Suite("Engines: JobContext")
struct JobContextTests {
    private func context(_ options: ConversionOptions = .init()) -> JobContext {
        JobContext(options: options, capabilities: Fixtures.capabilities, progress: { _ in })
    }

    private func subdirectory(_ f: Fixtures, _ name: String) throws -> URL {
        let url = f.dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func commitMovesEveryStagedFileIntoPlace() throws {
        let f = try Fixtures()
        let ctx = context()
        let input = f.dir.appendingPathComponent("photo.jpg")
        var staged: [URL] = []
        for index in 0..<4 {
            let url = ctx.output(for: input, suffix: "n\(index)", ext: "txt")
            try Data("\(index)".utf8).write(to: url)
            staged.append(url)
        }
        #expect(staged.allSatisfy { $0.lastPathComponent.hasPrefix(".drop-") }, "staging paths are hidden")
        let done = try ctx.commit()
        #expect(done.map(\.lastPathComponent) == (0..<4).map { "photo-n\($0).txt" })
        for (index, url) in done.enumerated() { #expect(try String(contentsOf: url, encoding: .utf8) == "\(index)") }
        #expect(listing(f.dir) == Set(done.map(\.lastPathComponent)), "no staging files remain")
    }

    @Test(arguments: [true, false]) // whether the failing output is staged first or last
    func commitIsAllOrNothing(failingFirst: Bool) throws {
        let f = try Fixtures()
        let good = try subdirectory(f, "good"), locked = try subdirectory(f, "locked")
        let ctx = context()
        let order = failingFirst ? [locked, good, good] : [good, good, locked]
        for (index, dir) in order.enumerated() {
            let url = ctx.output(named: "out\(index)", ext: "txt", in: dir)
            try Data("x".utf8).write(to: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try ctx.commit() }
        #expect(listing(good).isEmpty, "partial results left in good: \(listing(good))")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        #expect(listing(locked).filter { !$0.hasPrefix(".drop-") }.isEmpty, "nothing may have been moved into locked")
    }

    @Test func rollbackRemovesStagingAndFreesNames() throws {
        let f = try Fixtures()
        let ctx = context()
        let input = f.dir.appendingPathComponent("a.png")
        let first = ctx.output(for: input, suffix: nil, ext: "jpg")
        try Data("x".utf8).write(to: first)
        let scratch = ctx.temporaryURL(ext: "bin")
        try Data("y".utf8).write(to: scratch)
        ctx.rollback()
        #expect(listing(f.dir).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scratch.path), "scratch deleted")
        let final = try { let c = context(); let u = c.output(for: input, suffix: nil, ext: "jpg"); try Data("z".utf8).write(to: u); return try c.commit()[0] }()
        #expect(final.lastPathComponent == "a.jpg", "rolled-back name is reusable")
    }

    @Test func stagedButNeverWrittenOutputsAreSkipped() throws {
        let f = try Fixtures()
        let ctx = context()
        let input = f.dir.appendingPathComponent("a.png")
        _ = ctx.output(for: input, suffix: "ghost", ext: "txt")
        let real = ctx.output(for: input, suffix: "real", ext: "txt")
        try Data("r".utf8).write(to: real)
        #expect(try ctx.commit().map(\.lastPathComponent) == ["a-real.txt"])
    }

    @Test func collidingNamesGetNumberedAndNeverOverwrite() throws {
        let f = try Fixtures()
        let input = f.dir.appendingPathComponent("photo.jpg")
        try Data("original".utf8).write(to: f.dir.appendingPathComponent("photo-100kb.jpg"))
        let ctx = context()
        var names: [String] = []
        for index in 0..<3 {
            let url = ctx.output(for: input, suffix: "100kb", ext: "jpg")
            try Data("new\(index)".utf8).write(to: url)
        }
        names = try ctx.commit().map(\.lastPathComponent)
        #expect(names == ["photo-100kb-2.jpg", "photo-100kb-3.jpg", "photo-100kb-4.jpg"])
        #expect(try String(contentsOf: f.dir.appendingPathComponent("photo-100kb.jpg"), encoding: .utf8) == "original")
    }

    @Test func nameTakenAfterReservationIsNotOverwritten() throws {
        let f = try Fixtures()
        let ctx = context()
        let input = f.dir.appendingPathComponent("doc.txt")
        let staging = ctx.output(for: input, suffix: nil, ext: "pdf")
        try Data("mine".utf8).write(to: staging)
        try Data("theirs".utf8).write(to: f.dir.appendingPathComponent("doc.pdf")) // appears mid-job
        let done = try ctx.commit()
        #expect(done[0].lastPathComponent != "doc.pdf")
        #expect(try String(contentsOf: f.dir.appendingPathComponent("doc.pdf"), encoding: .utf8) == "theirs")
        #expect(try String(contentsOf: done[0], encoding: .utf8) == "mine")
    }

    @Test func concurrentJobsNeverShareAName() async throws {
        let f = try Fixtures()
        let input = f.dir.appendingPathComponent("same.png")
        let urls = await withTaskGroup(of: [URL].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let ctx = JobContext(options: .init(), capabilities: Fixtures.capabilities, progress: { _ in })
                    for _ in 0..<10 { try? Data("x".utf8).write(to: ctx.output(for: input, suffix: nil, ext: "jpg")) }
                    return (try? ctx.commit()) ?? []
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        #expect(urls.count == 80)
        #expect(Set(urls.map(\.lastPathComponent)).count == 80, "duplicate output names handed out")
        #expect(listing(f.dir).count == 80)
    }

    @Test func outputLocationIsHonouredByTheContext() throws {
        let f = try Fixtures()
        let out = try subdirectory(f, "elsewhere")
        let ctx = context(.init(outputDirectory: out))
        let input = f.dir.appendingPathComponent("a.png")
        try Data("x".utf8).write(to: ctx.output(for: input, suffix: "s", ext: "jpg"))
        try Data("x".utf8).write(to: ctx.output(named: "named", ext: "txt", in: out))
        let done = try ctx.commit()
        #expect(done.allSatisfy { $0.deletingLastPathComponent().path == out.path })
        #expect(listing(f.dir) == ["elsewhere"])
    }

    @Test(arguments: [
        ("photo.jpg", "photo", "jpg"), ("a.b.c.png", "a.b.c", "png"), ("backup.tar.gz", "backup", "tar.gz"),
        ("BACKUP.TAR.GZ", "BACKUP", "TAR.GZ"), ("noext", "noext", ""), ("日本 語.tar.xz", "日本 語", "tar.xz"), (".hidden", ".hidden", ""),
    ])
    func nameSplitting(name: String, base: String, ext: String) {
        let url = URL(fileURLWithPath: "/x/\(name)")
        #expect(JobContext.baseName(of: url) == base)
        #expect(JobContext.fullExtension(of: url) == ext)
    }

    @Test(arguments: [
        EngineOp.imageConvert(.jpeg), .imageResize(maxPixels: 200), .imageUnder(bytes: 20_000), .imageStripMetadata,
        .combinePDF, .pdfCompress(.balanced), .pdfToImages(.png), .pdfToText, .pdfSplit, .pdfRotate, .pdfProtect(password: "x"),
        .documentConvert(.pdf), .documentConvert(.html), .archiveCreate(.zip), .archiveCreate(.tarGz), .archiveExtract,
    ])
    func everyEngineWritesIntoTheChosenFolder(operation: EngineOp) async throws {
        let f = try Fixtures()
        let inputs = f.dir.appendingPathComponent("inputs"), out = f.dir.appendingPathComponent("chosen")
        for dir in [inputs, out] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let photo = try f.photo("p.jpg", width: 800, height: 600)
        let pdf = try (operation == .pdfSplit ? f.textPDF("r.pdf", pages: 2) : f.illustratedPDF("r.pdf"))
        let text = try f.file("t.txt", "hello café")
        let zipSource = try f.file("z.txt", "zip me")
        var input: URL
        switch operation {
        case .imageConvert, .imageResize, .imageUnder, .imageStripMetadata: input = photo
        case .combinePDF, .pdfCompress, .pdfToImages, .pdfToText, .pdfSplit, .pdfRotate, .pdfProtect: input = pdf
        case .documentConvert: input = text
        case .archiveCreate: input = zipSource
        default:
            input = try await go(f, .archiveCreate(.zip), [zipSource]).outputs[0]
        }
        for url in [photo, pdf, text, zipSource, input] where url.deletingLastPathComponent() != inputs {
            try? FileManager.default.moveItem(at: url, to: inputs.appendingPathComponent(url.lastPathComponent))
        }
        input = inputs.appendingPathComponent(input.lastPathComponent)
        let before = listing(inputs)
        let result = try await go(f, operation, [input], options: .init(outputDirectory: out))
        #expect(!result.outputs.isEmpty)
        for output in result.outputs {
            #expect(output.deletingLastPathComponent().resolvingSymlinksInPath().path == out.resolvingSymlinksInPath().path, "\(operation): \(output.path)")
        }
        #expect(listing(inputs) == before, "\(operation) wrote next to the input")
        #expect(listing(out).allSatisfy { !$0.hasPrefix(".drop-") }, "staging files left in output folder")
    }

    @Test func outputsGoNextToTheInputByDefault() async throws {
        let f = try Fixtures()
        let result = try await go(f, .imageConvert(.png), [try f.photo("p.jpg", width: 300, height: 200)])
        #expect(result.outputs[0].deletingLastPathComponent().path == f.dir.path)
    }
}

private func start(_ f: Fixtures, _ operation: EngineOp, _ inputs: [URL]) -> Task<ConversionResult, any Error> {
    let converter = f.converter, act = action(operation)
    return Task { try await converter.run(act, inputs: inputs) }
}
