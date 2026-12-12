// The catalog, naming, and the basics of each kind of file.

import Foundation
import ImageIO
import PDFKit
import Testing
@testable import DropCore

@Suite("Catalog and naming")
struct CatalogTests {
    @Test func kindsFromExtensions() throws {
        let f = try Fixtures()
        #expect(FileKind.of(f.dir.appendingPathComponent("a.HEIC")) == .image)
        #expect(FileKind.of(f.dir.appendingPathComponent("a.mkv")) == .video)
        #expect(FileKind.of(f.dir.appendingPathComponent("a.flac")) == .audio)
        #expect(FileKind.of(f.dir.appendingPathComponent("a.pdf")) == .pdf)
        #expect(FileKind.of(f.dir.appendingPathComponent("a.md")) == .document)
        #expect(FileKind.of(f.dir.appendingPathComponent("a.tar.gz")) == .archive)
        #expect(FileKind.of(f.dir) == .folder)
    }

    @Test func imageActionsSkipTheSourceFormat() throws {
        let f = try Fixtures()
        let ids = f.catalog.actions(for: [f.dir.appendingPathComponent("x.jpg")]).map(\.id)
        #expect(!ids.contains("image.jpeg"))
        #expect(ids.contains("image.png"))
        #expect(ids.contains("image.under-100kb"))
        #expect(ids.contains("image.cutout"))
    }

    @Test func mixedImagesAndPDFsCanBeMerged() throws {
        let f = try Fixtures()
        let ids = f.catalog.actions(for: [f.dir.appendingPathComponent("a.jpg"), f.dir.appendingPathComponent("b.pdf")]).map(\.id)
        #expect(ids.first == "pdf.combine")
        #expect(ids.contains("archive.zip"))
    }

    @Test func customSizeIds() throws {
        let f = try Fixtures()
        #expect(f.catalog.action(id: "image.under-250kb")?.operation == .imageUnder(bytes: 250_000))
        #expect(f.catalog.action(id: "video.under-8mb")?.operation == .videoUnder(bytes: 8_000_000))
        #expect(f.catalog.action(id: "image.max-1600")?.operation == .imageResize(maxPixels: 1600))
        #expect(f.catalog.action(id: "video.480p")?.operation == .videoScale(height: 480))
        #expect(f.catalog.action(id: "nope") == nil)
    }

    @Test func bytes() {
        #expect(ByteFormat.parse("100kb") == 100_000)
        #expect(ByteFormat.parse("2.5 MB") == 2_500_000)
        #expect(ByteFormat.suffix(1_000_000) == "1mb")
        #expect(ByteFormat.target(2_500_000) == "2.5 MB")
    }

    @Test func namesNeverOverwrite() async throws {
        let f = try Fixtures()
        let photo = try f.photo(width: 400, height: 300)
        let first = try await f.run("image.png", [photo])
        let second = try await f.run("image.png", [photo])
        #expect(first.outputs[0].lastPathComponent == "photo.png")
        #expect(second.outputs[0].lastPathComponent == "photo-2.png")
    }

    @Test func failedJobsLeaveNoFiles() async throws {
        let f = try Fixtures()
        let broken = try f.file("broken.jpg", "not an image")
        await #expect(throws: (any Error).self) { try await f.run("image.png", [broken]) }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.dir.path).filter { $0 != "broken.jpg" }
        #expect(leftovers.isEmpty)
    }
}

@Suite("Images")
struct ImageTests {
    @Test func strippingKeepsOrientation() async throws {
        let f = try Fixtures()
        let upright = try f.photo("portrait.jpg", width: 800, height: 600, gps: true)
        // Re-tag the photo as "rotate 90° on display", like a portrait iPhone shot.
        let source = CGImageSourceCreateWithURL(upright as CFURL, nil)!
        let tagged = f.dir.appendingPathComponent("tagged.jpg")
        let destination = CGImageDestinationCreateWithURL(tagged as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
        CGImageDestinationFinalize(destination)

        let result = try await f.run("image.clean", [tagged])
        let out = CGImageSourceCreateWithURL(result.outputs[0] as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as! [CFString: Any]
        #expect(props[kCGImagePropertyOrientation] as? Int == 6)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func resizeSkipsSmallImages() async throws {
        let f = try Fixtures()
        let small = try f.photo("small.jpg", width: 900, height: 600)
        await #expect(throws: ConversionError.self) { try await f.run("image.max-2048", [small]) }
    }

    @Test func webpKeepsColourProfile() async throws {
        let f = try Fixtures()
        guard Fixtures.capabilities.cwebp != nil else { return }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: p3, components: [1, 0.2, 0.1, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let photo = f.dir.appendingPathComponent("p3.png")
        let destination = CGImageDestinationCreateWithURL(photo as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let result = try await f.run("image.webp", [photo])
        let out = CGImageSourceCreateWithURL(result.outputs[0] as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as! [CFString: Any]
        #expect((props[kCGImagePropertyProfileName] as? String)?.contains("P3") == true)
    }

    @Test func convertsToEveryWritableFormat() async throws {
        let f = try Fixtures()
        let photo = try f.photo(width: 800, height: 600)
        let caps = Capabilities.detect()
        let ids = ["image.png"] + (caps.canWrite(.heic) ? ["image.heic"] : []) + (caps.canWrite(.avif) ? ["image.avif"] : [])
        for id in ids {
            let result = try await f.run(id, [photo])
            #expect(imageSize(result.outputs[0]) == (800, 600), "\(id)")
        }
    }

    @Test(.enabled(if: Fixtures.capabilities.canWrite(.webp)))
    func writesWebP() async throws {
        let f = try Fixtures()
        let result = try await f.run("image.webp", [try f.photo(width: 800, height: 600)])
        #expect(result.outputs[0].pathExtension == "webp")
        #expect(imageSize(result.outputs[0]) == (800, 600))
    }

    @Test(arguments: [100_000, 500_000])
    func shrinksUnderTarget(bytes: Int) async throws {
        let f = try Fixtures()
        let photo = try f.photo()
        let result = try await f.run("image.under-\(ByteFormat.suffix(bytes))", [photo])
        #expect(result.outputBytes <= Int64(bytes))
        #expect(result.outputBytes > Int64(bytes) / 3, "should use most of the budget for quality")
        #expect(result.outputs[0].lastPathComponent.contains(ByteFormat.suffix(bytes)))
    }

    @Test func pngWithTargetBecomesJPEG() async throws {
        let f = try Fixtures()
        let png = try f.photo("shot.png", width: 1600, height: 1000)
        let result = try await f.run("image.under-100kb", [png])
        #expect(result.outputs[0].pathExtension == "jpg")
        #expect(result.outputBytes <= 100_000)
    }

    @Test func resizesLongestSide() async throws {
        let f = try Fixtures()
        let result = try await f.run("image.max-1000", [try f.photo()])
        #expect(imageSize(result.outputs[0]) == (1000, 667))
    }

    @Test func stripsLocation() async throws {
        let f = try Fixtures()
        let photo = try f.photo(width: 600, height: 400, gps: true)
        #expect(ImageEngine.hasPrivateMetadata(photo))
        let result = try await f.run("image.clean", [photo])
        #expect(!ImageEngine.hasPrivateMetadata(result.outputs[0]))
    }

    @Test func keepsLocationUnlessAsked() async throws {
        let f = try Fixtures()
        let photo = try f.photo(width: 600, height: 400, gps: true)
        let kept = try await f.run("image.png", [photo])
        #expect(ImageEngine.hasPrivateMetadata(kept.outputs[0]))
        let stripped = try await f.run("image.heic", [photo], options: .init(stripMetadata: true))
        #expect(!ImageEngine.hasPrivateMetadata(stripped.outputs[0]))
    }

    @Test func readsTextInPictures() async throws {
        let f = try Fixtures()
        let sign = try f.photo("sign.png", width: 1600, height: 600, text: "OPEN SOURCE 2026")
        let result = try await f.run("image.text", [sign])
        let text = try String(contentsOf: result.outputs[0], encoding: .utf8)
        #expect(text.uppercased().contains("OPEN SOURCE"))
    }
}

@Suite("PDF")
struct PDFTests {
    @Test func compressesScans() async throws {
        let f = try Fixtures()
        let scan = try f.scannedPDF()
        let result = try await f.run("pdf.compress-strong", [scan])
        #expect(result.savings > 0.3)
        #expect(PDFFixture.pageCount(result.outputs[0]) == 3)
    }

    @Test func compressionKeepsVectorText() async throws {
        let f = try Fixtures()
        let report = try f.illustratedPDF()
        let result = try await f.run("pdf.compress", [report])
        #expect(result.savings > 0.3)
        let text = PDFDocument(url: result.outputs[0])?.string ?? ""
        #expect(text.contains("sharp vector text survives compression"))
    }

    @Test func pagesToImages() async throws {
        let f = try Fixtures()
        let result = try await f.run("pdf.jpg", [try f.textPDF(pages: 3)])
        let folder = result.outputs[0]
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["page-01.jpg", "page-02.jpg", "page-03.jpg"])
    }

    @Test func textSplitRotateMerge() async throws {
        let f = try Fixtures()
        let pdf = try f.textPDF(pages: 2)

        let text = try String(contentsOf: try await f.run("pdf.text", [pdf]).outputs[0], encoding: .utf8)
        #expect(text.contains("Page 2 of the Drop test document"))

        let split = try await f.run("pdf.split", [pdf]).outputs[0]
        #expect(try FileManager.default.contentsOfDirectory(atPath: split.path).count == 2)

        let rotated = try await f.run("pdf.rotate", [pdf]).outputs[0]
        #expect(PDFFixture.pageCount(rotated) == 2)

        let photo = try f.photo(width: 800, height: 600)
        let merged = try await f.run("pdf.combine", [pdf, photo, pdf]).outputs[0]
        #expect(PDFFixture.pageCount(merged) == 5)
        #expect(merged.lastPathComponent == "text-combined.pdf")
    }

    @Test func scannedTextIsReadWithOCR() async throws {
        let f = try Fixtures()
        let sign = try f.photo("sign.png", width: 1600, height: 600, text: "INVOICE 4417")
        let pdf = try await f.run("pdf.combine", [sign]).outputs[0]
        let text = try String(contentsOf: try await f.run("pdf.text", [pdf]).outputs[0], encoding: .utf8)
        #expect(text.contains("4417"))
    }
}

@Suite("Documents")
struct DocumentTests {
    @Test func markdownNeverReachesTheNetwork() {
        let html = Markdown.body("![chart](img/chart.png) ![tracker](https://example.com/p.gif) [site](https://example.com) [bad](javascript:alert(1))")
        #expect(html.contains(#"<img src="img/chart.png""#))
        #expect(!html.contains("example.com/p.gif"))
        #expect(html.contains(#"<a href="https://example.com">site</a>"#))
        #expect(!html.contains("javascript:"))
    }

    @Test func actionIdsAreUnique() {
        let ids = ActionCatalog(capabilities: Fixtures.capabilities).allActions.map(\.id)
        #expect(ids.count == Set(ids).count)
    }

    let markdown = """
    # Release notes

    Some **bold** and *italic* text with `code` and a [link](https://example.com).

    - one
    - two

    | Name | Size |
    |------|------|
    | a    | 1    |

    ```swift
    let x = 1 < 2
    ```
    """

    @Test func markdownToHTML() {
        let html = Markdown.body(markdown)
        #expect(html.contains("<h1>Release notes</h1>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<em>italic</em>"))
        #expect(html.contains("<code>code</code>"))
        #expect(html.contains("<a href=\"https://example.com\">link</a>"))
        #expect(html.contains("<li>two</li>"))
        #expect(html.contains("<th>Name</th>"))
        #expect(html.contains("let x = 1 &lt; 2"))
    }

    @Test func csvQuotes() {
        let rows = CSV.parse("a,\"b, c\",\"say \"\"hi\"\"\"\n1,2,3\n")
        #expect(rows == [["a", "b, c", "say \"hi\""], ["1", "2", "3"]])
    }

    @Test func markdownToEveryFormat() async throws {
        let f = try Fixtures()
        let md = try f.file("notes.md", markdown)
        for id in ["doc.pdf", "doc.html", "doc.txt", "doc.docx", "doc.rtf", "doc.odt"] {
            let result = try await f.run(id, [md])
            #expect(result.outputBytes > 100, "\(id)")
        }
        let docx = f.dir.appendingPathComponent("notes.docx")
        let back = try await f.run("doc.txt", [docx]).outputs[0]
        #expect(try String(contentsOf: back, encoding: .utf8).contains("Release notes"))
    }

    @Test func longTextPaginates() async throws {
        let f = try Fixtures()
        let long = try f.file("long.txt", String(repeating: "A line of text that goes on for a while.\n", count: 400))
        let pdf = try await f.run("doc.pdf", [long]).outputs[0]
        #expect(PDFFixture.pageCount(pdf) > 3)
    }
}

@Suite("Archives")
struct ArchiveTests {
    @Test func dropsLinksThatEscapeTheArchive() throws {
        let f = try Fixtures()
        let root = f.dir.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try "hi".write(to: root.appendingPathComponent("docs/readme.txt"), atomically: true, encoding: .utf8)
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("ssh").path, withDestinationPath: "/Users/someone/.ssh")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("up").path, withDestinationPath: "../../etc")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("readme").path, withDestinationPath: "docs/readme.txt")
        try ArchiveEngine.rejectEscapingLinks(in: root)
        let left = try fm.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == ["docs", "readme"])
    }

    @Test func zipAndExtractRoundTrip() async throws {
        let f = try Fixtures()
        let a = try f.file("a.txt", "alpha")
        let b = try f.file("b.txt", "beta")
        let zip = try await f.run("archive.zip", [a, b]).outputs[0]
        #expect(zip.lastPathComponent == "Archive.zip")
        let out = try await f.run("archive.extract", [zip]).outputs[0]
        #expect(try String(contentsOf: out.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")
    }

    @Test func singleRootIsNotDoubleWrapped() async throws {
        let f = try Fixtures()
        let folder = f.dir.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        let archive = try await f.run("archive.tar-gz", [folder]).outputs[0]
        #expect(archive.lastPathComponent == "Project.tar.gz")
        try FileManager.default.removeItem(at: folder)
        let out = try await f.run("archive.extract", [archive]).outputs[0]
        #expect(out.lastPathComponent == "Project")
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("file.txt").path))
    }

    @Test func diskImage() async throws {
        let f = try Fixtures()
        let folder = f.dir.appendingPathComponent("Disk")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "y".write(to: folder.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let dmg = try await f.run("archive.dmg", [folder]).outputs[0]
        #expect(dmg.pathExtension == "dmg")
        let out = try await f.run("archive.extract", [dmg]).outputs[0]
        #expect(out.lastPathComponent == "readme.txt")
    }
}

@Suite("Video and audio", .enabled(if: hasFFmpeg))
struct MediaTests {
    @Test func rotateIsLossless() async throws {
        let f = try Fixtures()
        let clip = try await f.media("wide.mp4", seconds: 1, size: "640x360")
        let result = try await f.run("video.rotate", [clip])
        #expect(result.note == "Rotated without re-encoding")
        #expect(result.outputs[0].pathExtension == "mp4")
        let info = try await Fixtures.capabilities.ffmpeg!.probe(result.outputs[0])
        #expect(info.width == 360 && info.height == 640)
    }

    @Test func keeps24BitAudio() async throws {
        let f = try Fixtures()
        let ff = Fixtures.capabilities.ffmpeg!
        let flac = f.dir.appendingPathComponent("master.flac")
        try await ff.run(["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=96000:duration=1",
                          "-c:a", "flac", "-sample_fmt", "s32", flac.path], duration: nil) { _ in }
        let wav = try await f.run("audio.wav", [flac]).outputs[0]
        let info = try await ff.probe(wav)
        #expect(info.audioBits == 24)
        #expect(info.sampleRate == 96000)
    }

    @Test func copiesAudioAlreadyInTargetCodec() async throws {
        let f = try Fixtures()
        let ff = Fixtures.capabilities.ffmpeg!
        guard ff.has("libopus") else { return }
        let opus = f.dir.appendingPathComponent("voice.ogg")
        try await ff.run(["-f", "lavfi", "-i", "sine=frequency=300:duration=2", "-c:a", "libopus", "-b:a", "64k", opus.path],
                         duration: nil) { _ in }
        let out = try await f.run("audio.opus", [opus]).outputs[0]
        // A stream copy keeps the 64 kbps bitrate; a re-encode would go to 160 kbps.
        #expect(out.fileSize < opus.fileSize * 3 / 2)
    }

    @Test func remuxIsLossless() async throws {
        let f = try Fixtures()
        let mp4 = try await f.media("clip.mp4")
        let result = try await f.run("video.mov", [mp4])
        #expect(result.note?.contains("Remuxed") == true)
        let info = try await Fixtures.capabilities.ffmpeg!.probe(result.outputs[0])
        #expect(info.videoCodec == "h264")
    }

    @Test func shrinkHitsTarget() async throws {
        let f = try Fixtures()
        let clip = try await f.media("big.mp4", seconds: 6, size: "1920x1080")
        let target = Int(clip.fileSize / 3)
        let result = try await f.run("video.under-\(target)b", [clip])
        #expect(result.outputBytes <= Int64(target))
    }

    @Test func hevcGifAudioFrame() async throws {
        let f = try Fixtures()
        let clip = try await f.media("clip.mp4", size: "640x360")
        let hevc = try await f.run("video.hevc", [clip])
        #expect(try await Fixtures.capabilities.ffmpeg!.probe(hevc.outputs[0]).videoCodec == "hevc")
        #expect(try await f.run("video.gif", [clip]).outputs[0].pathExtension == "gif")
        #expect(try await f.run("video.mp3", [clip]).outputs[0].pathExtension == "mp3")
        #expect(try await f.run("video.poster", [clip]).outputs[0].pathExtension == "jpg")
        let muted = try await f.run("video.mute", [clip]).outputs[0]
        #expect(try await Fixtures.capabilities.ffmpeg!.probe(muted).hasAudio == false)
    }

    @Test func audioConvertNormalizeJoin() async throws {
        let f = try Fixtures()
        let a = try await f.media("a.wav", seconds: 2, video: false)
        let b = try await f.media("b.wav", seconds: 3, video: false, frequency: 880)
        #expect(try await f.run("audio.mp3", [a]).outputs[0].pathExtension == "mp3")
        #expect(try await f.run("audio.flac", [a]).outputs[0].pathExtension == "flac")
        let normalized = try await f.run("audio.normalize", [a])
        #expect(normalized.outputs[0].lastPathComponent == "a-normalized.wav")
        let joined = try await f.run("audio.join", [a, b]).outputs[0]
        let duration = try await Fixtures.capabilities.ffmpeg!.probe(joined).duration
        #expect(abs(duration - 5) < 0.2)
    }

    @Test func cancellationStopsAndCleansUp() async throws {
        let f = try Fixtures()
        let clip = try await f.media("long.mp4", seconds: 20, size: "1920x1080")
        let action = try #require(f.catalog.action(id: "video.webm"))
        let task = Task { try await f.converter.run(action, inputs: [clip]) }
        try await Task.sleep(for: .milliseconds(600))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.dir.path).filter { $0 != "long.mp4" }
        #expect(leftovers.isEmpty)
    }
}
