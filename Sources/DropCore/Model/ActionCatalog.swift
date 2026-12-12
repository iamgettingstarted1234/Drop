// Which actions show up for which files. This is the file to read first if you
// want to know what Drop can do, and where a new action gets added.
//
// Notes:
// - Only actions that will actually work on this Mac are offered (see Capabilities).
// - Ids are stable, the CLI and saved settings depend on them.

import Foundation

/// User-editable presets that shape the wheel.
public struct CatalogPreferences: Sendable, Codable, Hashable {
    public var imageSizeTargets: [Int]
    public var videoSizeTargets: [Int]
    public var imageResizeTargets: [Int]

    public init(
        imageSizeTargets: [Int] = [100_000, 500_000, 1_000_000],
        videoSizeTargets: [Int] = [10_000_000, 25_000_000],
        imageResizeTargets: [Int] = [2048]
    ) {
        self.imageSizeTargets = imageSizeTargets
        self.videoSizeTargets = videoSizeTargets
        self.imageResizeTargets = imageResizeTargets
    }
}

/// Decides which actions make sense for a set of files on this Mac.
public struct ActionCatalog: Sendable {
    public var preferences: CatalogPreferences
    public var capabilities: Capabilities

    public init(preferences: CatalogPreferences = .init(), capabilities: Capabilities) {
        self.preferences = preferences
        self.capabilities = capabilities
    }

    public func actions(for urls: [URL]) -> [Action] {
        guard !urls.isEmpty else { return [] }
        let kinds = Set(urls.map(FileKind.of))
        let extensions = Set(urls.map { $0.pathExtension.lowercased() })
        var result: [Action] = []

        if kinds.count == 1, let kind = kinds.first {
            switch kind {
            case .image: result = imageActions(extensions: extensions, count: urls.count)
            case .pdf: result = pdfActions(count: urls.count)
            case .video: result = videoActions(extensions: extensions)
            case .audio: result = audioActions(extensions: extensions, count: urls.count)
            case .document: result = documentActions(extensions: extensions)
            case .archive: result = [Self.extract]
            case .folder, .other: break
            }
        } else if kinds.isSubset(of: [.image, .pdf]) {
            result = [Self.combinePDF(count: urls.count)]
        }

        let wantsArchive = urls.count > 1 || kinds.contains(.folder) || kinds.contains(.other) || kinds.contains(.document)
        if wantsArchive && !(kinds == [.archive] && urls.count == 1) {
            result += archiveActions(includeDiskImage: kinds.contains(.folder) || urls.count > 1)
        }
        // Presets typed in Settings can repeat ("100kb, 100.4kb" are both
        // under-100kb): keep the first of each id.
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    /// Every action, for `drop actions --all` and for looking up ids.
    public var allActions: [Action] {
        let all = imageActions(extensions: [], count: 2) + pdfActions(count: 2) + videoActions(extensions: [])
            + audioActions(extensions: [], count: 2) + documentActions(extensions: [])
            + [Self.extract] + archiveActions(includeDiskImage: true)
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }  // Combine PDF appears under images and PDFs.
    }

    /// Looks up an action id, including custom sizes such as `image.under-250kb`,
    /// `video.under-8mb` or `image.max-1600`.
    public func action(id: String) -> Action? {
        if let found = allActions.first(where: { $0.id == id }) { return found }
        if id.hasPrefix("image.under-"), let bytes = ByteFormat.parse(String(id.dropFirst("image.under-".count))) {
            return Self.imageUnder(bytes)
        }
        if id.hasPrefix("video.under-"), let bytes = ByteFormat.parse(String(id.dropFirst("video.under-".count))) {
            return Self.videoUnder(bytes)
        }
        if id.hasPrefix("image.max-"), let pixels = Int(id.dropFirst("image.max-".count)), pixels > 0 {
            return Self.imageResize(pixels)
        }
        if id.hasPrefix("video.") , id.hasSuffix("p"), let height = Int(id.dropFirst("video.".count).dropLast()), height > 0 {
            return Self.videoScale(height)
        }
        return nil
    }

    // MARK: Per kind

    private func imageActions(extensions: Set<String>, count: Int) -> [Action] {
        let sources = Set(extensions.compactMap(ImageFormat.init(fileExtension:)))
        var list: [Action] = []
        for format in [ImageFormat.jpeg, .png, .heic, .webp, .avif] where capabilities.canWrite(format) {
            if sources == [format] { continue }
            list.append(Action(
                id: "image.\(format.rawValue)", title: format.title, detail: Self.plain(format),
                symbol: "photo", group: .convert, operation: .imageConvert(format)
            ))
        }
        list += preferences.imageSizeTargets.map(Self.imageUnder)
        list += preferences.imageResizeTargets.map(Self.imageResize)
        list += [
            Action(id: "image.cutout", title: "Cut out", detail: "Keep the subject, remove the background (PNG)",
                   symbol: "person.crop.rectangle", group: .edit, operation: .imageRemoveBackground),
            Action(id: "image.clean", title: "Private", detail: "Remove where and with what camera it was taken",
                   symbol: "location.slash", group: .edit, operation: .imageStripMetadata),
            Action(id: "image.text", title: "Get text", detail: "Read the words in the picture into a text file",
                   symbol: "text.viewfinder", group: .extract, operation: .imageRecognizeText),
            Self.combinePDF(count: count),
        ]
        return list
    }

    private func pdfActions(count: Int) -> [Action] {
        var list = [
            Action(id: "pdf.compress", title: "Smaller", detail: "Make the PDF smaller; text stays sharp",
                   symbol: "arrow.down.right.and.arrow.up.left", group: .shrink, operation: .pdfCompress(.balanced)),
            Action(id: "pdf.compress-strong", title: "Smallest", detail: "Make it as small as possible, for uploads",
                   symbol: "arrow.down.right.and.arrow.up.left", group: .shrink, operation: .pdfCompress(.strong)),
            Action(id: "pdf.jpg", title: "JPG", detail: "Turn every page into a picture (JPG)",
                   symbol: "photo.on.rectangle", group: .convert, operation: .pdfToImages(.jpeg)),
            Action(id: "pdf.png", title: "PNG", detail: "Turn every page into a sharp picture (PNG)",
                   symbol: "photo.on.rectangle", group: .convert, operation: .pdfToImages(.png)),
            Action(id: "pdf.text", title: "Get text", detail: "Copy all the words into a text file, even from scans",
                   symbol: "doc.plaintext", group: .extract, operation: .pdfToText),
            Action(id: "pdf.split", title: "Split", detail: "Make a separate PDF for every page",
                   symbol: "rectangle.split.3x1", group: .edit, operation: .pdfSplit),
            Action(id: "pdf.rotate", title: "Rotate", detail: "Turn every page a quarter turn to the right",
                   symbol: "rotate.right", group: .edit, operation: .pdfRotate),
        ]
        if count > 1 { list.insert(Self.combinePDF(count: count), at: 0) }
        return list
    }

    private func videoActions(extensions: Set<String>) -> [Action] {
        guard let ff = capabilities.ffmpeg else { return [] }
        var list: [Action] = []
        if extensions != ["mp4"] {
            list.append(Action(id: "video.mp4", title: "MP4", detail: "Make an MP4 that plays everywhere (no quality lost when possible)",
                               symbol: "film", group: .convert, operation: .videoConvert(.mp4, nil)))
        }
        list.append(Action(id: "video.hevc", title: "HEVC", detail: "Same video, smaller file (HEVC)",
                           symbol: "film", group: .shrink, operation: .videoConvert(.mp4, .hevc)))
        if extensions != ["mov"] {
            list.append(Action(id: "video.mov", title: "MOV", detail: "Make a QuickTime movie (MOV)",
                               symbol: "film", group: .convert, operation: .videoConvert(.mov, nil)))
        }
        if ff.has("libvpx-vp9"), extensions != ["webm"] {
            list.append(Action(id: "video.webm", title: "WebM", detail: "Make a video for websites (WebM)",
                               symbol: "globe", group: .convert, operation: .videoConvert(.webm, nil)))
        }
        list += preferences.videoSizeTargets.map(Self.videoUnder)
        list += [
            Self.videoScale(720),
            Action(id: "video.gif", title: "GIF", detail: "Make a moving picture you can share anywhere (GIF)",
                   symbol: "photo.stack", group: .convert, operation: .videoToGIF),
            Action(id: "video.mp3", title: "MP3", detail: "Keep only the sound, as MP3",
                   symbol: "waveform", group: .extract, operation: .videoExtractAudio(.mp3)),
            Action(id: "video.m4a", title: "M4A", detail: "Keep only the sound, as M4A",
                   symbol: "waveform", group: .extract, operation: .videoExtractAudio(.m4a)),
            Action(id: "video.mute", title: "Mute", detail: "Same video with no sound",
                   symbol: "speaker.slash", group: .edit, operation: .videoMute),
            Action(id: "video.poster", title: "Photo", detail: "Save one picture from the middle of the video",
                   symbol: "camera", group: .extract, operation: .videoPoster),
            Action(id: "video.rotate", title: "Rotate", detail: "Turn it a quarter turn to the right, no quality lost",
                   symbol: "rotate.right", group: .edit, operation: .videoRotate),
        ]
        return list
    }

    private func audioActions(extensions: Set<String>, count: Int) -> [Action] {
        guard let ff = capabilities.ffmpeg else { return [] }
        let sources = Set(extensions.compactMap(AudioFormat.init(fileExtension:)))
        var list: [Action] = []
        for format in [AudioFormat.mp3, .m4a, .wav, .flac, .opus] where sources != [format] {
            if format == .opus && !ff.has("libopus") { continue }
            list.append(Action(id: "audio.\(format.rawValue)", title: format.title, detail: Self.plain(format),
                               symbol: "waveform", group: .convert, operation: .audioConvert(format)))
        }
        list.append(Action(id: "audio.normalize", title: "Even out", detail: "Make it as loud as podcasts and music apps (−16 LUFS)",
                           symbol: "speaker.wave.2", group: .edit, operation: .audioNormalize))
        if count > 1 {
            list.insert(Action(id: "audio.join", title: "Join", detail: "Put them together into one file, in this order",
                               symbol: "link", group: .combine, operation: .audioJoin), at: 0)
        }
        return list
    }

    private func documentActions(extensions: Set<String>) -> [Action] {
        DocumentFormat.allCases.compactMap { format in
            if extensions == [format.rawValue] { return nil }
            if format == .txt, extensions.isSubset(of: ["txt", "text"]), !extensions.isEmpty { return nil }
            if format == .html, extensions.isSubset(of: ["html", "htm"]), !extensions.isEmpty { return nil }
            return Action(id: "doc.\(format.rawValue)", title: format.title, detail: Self.plain(format),
                          symbol: format == .pdf ? "doc.richtext" : "doc.text", group: .convert,
                          operation: .documentConvert(format))
        }
    }

    private func archiveActions(includeDiskImage: Bool) -> [Action] {
        var list = [
            Action(id: "archive.zip", title: "ZIP", detail: "Pack into one ZIP file that works everywhere",
                   symbol: "doc.zipper", group: .combine, operation: .archiveCreate(.zip)),
            Action(id: "archive.tar-gz", title: "TAR.GZ", detail: "Pack into a .tar.gz, the usual format on Linux",
                   symbol: "archivebox", group: .combine, operation: .archiveCreate(.tarGz)),
        ]
        if capabilities.sevenZip != nil {
            list.append(Action(id: "archive.7z", title: "7Z", detail: "Pack into the smallest archive (7-Zip)",
                               symbol: "archivebox", group: .combine, operation: .archiveCreate(.sevenZip)))
        }
        if includeDiskImage {
            list.append(Action(id: "archive.dmg", title: "DMG", detail: "Pack into a Mac disk image (DMG)",
                               symbol: "externaldrive", group: .combine, operation: .archiveCreate(.dmg)))
        }
        return list
    }

    // MARK: Shared actions

    static let extract = Action(id: "archive.extract", title: "Extract", detail: "Unpack it right here",
                                symbol: "shippingbox", group: .extract, operation: .archiveExtract)

    static func combinePDF(count: Int) -> Action {
        Action(id: "pdf.combine", title: count > 1 ? "Merge" : "PDF",
               detail: count > 1 ? "Put them together into one PDF, in this order" : "Save it as a PDF",
               symbol: "doc.on.doc", group: .combine, operation: .combinePDF)
    }

    static func imageUnder(_ bytes: Int) -> Action {
        Action(id: "image.under-\(ByteFormat.suffix(bytes))", title: "≤\(ByteFormat.target(bytes))",
               detail: "Make it smaller than \(ByteFormat.target(bytes)), as sharp as possible",
               symbol: "arrow.down.right.and.arrow.up.left", group: .shrink, operation: .imageUnder(bytes: bytes))
    }

    static func imageResize(_ pixels: Int) -> Action {
        Action(id: "image.max-\(pixels)", title: "\(pixels)px", detail: "Make it \(pixels) pixels on its longest side",
               symbol: "aspectratio", group: .shrink, operation: .imageResize(maxPixels: pixels))
    }

    static func videoUnder(_ bytes: Int) -> Action {
        Action(id: "video.under-\(ByteFormat.suffix(bytes))", title: "≤\(ByteFormat.target(bytes))",
               detail: "Make it smaller than \(ByteFormat.target(bytes)), for email and chat",
               symbol: "arrow.down.right.and.arrow.up.left", group: .shrink, operation: .videoUnder(bytes: bytes))
    }

    static func videoScale(_ height: Int) -> Action {
        Action(id: "video.\(height)p", title: "\(height)p", detail: "Make it \(height)p, smaller and lighter",
               symbol: "aspectratio", group: .shrink, operation: .videoScale(height: height))
    }

    // MARK: Plain-language descriptions

    static func plain(_ format: ImageFormat) -> String {
        switch format {
        case .jpeg: "Change it to JPG, which opens anywhere"
        case .png: "Change it to PNG: sharp, keeps see-through parts"
        case .heic: "Change it to HEIC: small, the iPhone's own format"
        case .webp: "Change it to WebP: small, made for websites"
        case .avif: "Change it to AVIF: very small, for modern browsers"
        case .tiff: "Change it to TIFF, for print and editing"
        case .gif: "Change it to GIF"
        case .bmp: "Change it to BMP"
        }
    }

    static func plain(_ format: AudioFormat) -> String {
        switch format {
        case .mp3: "Change it to MP3, which plays everywhere"
        case .m4a: "Change it to M4A, great on Apple devices"
        case .wav: "Change it to WAV, full quality for editing"
        case .flac: "Change it to FLAC: full quality, smaller than WAV"
        case .aiff: "Change it to AIFF, full quality for Mac audio apps"
        case .opus: "Change it to Opus: tiny, great for voice"
        }
    }

    static func plain(_ format: DocumentFormat) -> String {
        switch format {
        case .pdf: "Make a PDF anyone can open and print"
        case .html: "Make a web page"
        case .txt: "Keep just the words, as plain text"
        case .docx: "Make a Word document"
        case .rtf: "Make a document any text editor opens (RTF)"
        case .odt: "Make a LibreOffice document (ODT)"
        }
    }
}
