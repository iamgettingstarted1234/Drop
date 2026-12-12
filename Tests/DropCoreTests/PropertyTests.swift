// Seeded random inputs, a few hundred per rule. Whatever comes in, these rules must
// hold. If one fails it prints the seed, so you can replay that exact case.

import AppKit
import Foundation
import Testing
@testable import DropCore

// Seeded property tests for the pure logic. Every property runs hundreds of
// generated cases from a fixed seed, so a failure repeats; the seed and the
// input are in every failure message.

/// SplitMix64: tiny, fast, good enough to drive generators.
struct SplitMix64 {
    private(set) var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool(_ chance: Double = 0.5) -> Bool { Double(next() % 10_000) / 10_000 < chance }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }

    mutating func subset<T>(_ items: [T]) -> [T] { items.filter { _ in bool() } }

    /// Flips the case of each letter at random.
    mutating func mixCase(_ s: String) -> String {
        String(s.map { bool() ? Character($0.uppercased()) : Character($0.lowercased()) })
    }
}

/// Runs `body` for `cases` generated cases. The case seed is in every message.
func forAll(seed: UInt64, cases: Int, _ body: (inout SplitMix64, String) -> Void) {
    var master = SplitMix64(seed: seed)
    for _ in 0..<cases {
        let caseSeed = master.next()
        var rng = SplitMix64(seed: caseSeed)
        body(&rng, "seed \(seed) case \(caseSeed)")
    }
}

// MARK: - FileKind

@Suite("Properties: FileKind")
struct FileKindProperties {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-props-\(UUID().uuidString)")

    static let known: [(String, FileKind)] =
        FileKind.imageExtensions.map { ($0, .image) } + FileKind.videoExtensions.map { ($0, .video) }
        + FileKind.audioExtensions.map { ($0, .audio) } + FileKind.documentExtensions.map { ($0, .document) }
        + FileKind.archiveExtensions.map { ($0, .archive) } + [("pdf", .pdf)]

    /// Invariant: the kind depends on the extension, never on its letter case.
    @Test func kindIgnoresCase() {
        forAll(seed: 0xF11E, cases: 600) { rng, tag in
            let (ext, kind) = rng.pick(Self.known)
            let mixed = rng.mixCase(ext)
            let url = Self.dir.appendingPathComponent("file-\(rng.int(0...999)).\(mixed)")
            #expect(FileKind.of(url) == kind, "\(tag): \(url.lastPathComponent)")
        }
    }

    /// Invariant: an extension nothing on the system knows is `.other`.
    @Test func unknownExtensionIsOther() {
        let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        forAll(seed: 0x07E5, cases: 400) { rng, tag in
            // A "zq" prefix keeps these clear of every real UTType extension.
            let ext = "zq" + String((0..<rng.int(2...8)).map { _ in rng.pick(letters) })
            let url = Self.dir.appendingPathComponent("x.\(rng.mixCase(ext))")
            #expect(FileKind.of(url) == .other, "\(tag): \(url.lastPathComponent)")
        }
    }
}

// MARK: - ActionCatalog

@Suite("Properties: ActionCatalog")
struct ActionCatalogProperties {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-props-\(UUID().uuidString)")
    static let extensions = ["jpg", "PNG", "heic", "webp", "tiff", "gif", "pdf", "mp4", "MOV", "mkv", "webm",
                             "mp3", "m4a", "wav", "flac", "opus", "docx", "txt", "md", "html", "rtf", "csv",
                             "zip", "tar.gz", "7z", "dmg", "xyzunknown", "bin"]
    static let imageTypes = ImageFormat.allCases.map(\.utType.identifier)
    static let encoders = ["libvpx-vp9", "libopus", "libwebp", "libx264", "libx265"]

    static func capabilities(_ rng: inout SplitMix64) -> Capabilities {
        let ffmpeg: FFmpeg? = rng.bool()
            ? FFmpeg(ffmpeg: URL(fileURLWithPath: "/nonexistent/ffmpeg"), ffprobe: nil, encoders: Set(rng.subset(encoders)))
            : nil
        return Capabilities(
            ffmpeg: ffmpeg,
            sevenZip: rng.bool() ? URL(fileURLWithPath: "/nonexistent/7zz") : nil,
            cwebp: rng.bool() ? URL(fileURLWithPath: "/nonexistent/cwebp") : nil,
            writableImageTypes: Set(rng.subset(imageTypes))
        )
    }

    static func urls(_ rng: inout SplitMix64) -> [URL] {
        // Mostly one kind, sometimes a mix, sometimes a real folder.
        let pool = rng.bool(0.6) ? [rng.pick(extensions)] : extensions
        var list = (0..<rng.int(1...6)).map { i in dir.appendingPathComponent("f\(i).\(rng.pick(pool))") }
        if rng.bool(0.1) { list.append(FileManager.default.temporaryDirectory) }
        return list
    }

    static func isMedia(_ op: DropCore.Operation) -> Bool {
        switch op {
        case .videoConvert, .videoUnder, .videoScale, .videoToGIF, .videoExtractAudio, .videoMute, .videoPoster,
             .videoRotate, .audioConvert, .audioNormalize, .audioJoin: true
        default: false
        }
    }

    /// Invariants for every catalog and every file set: ids unique, labels non-empty,
    /// every id findable in `allActions`, no ffmpeg actions without ffmpeg, same answer twice.
    @Test func actionsAreWellFormed() {
        forAll(seed: 0xCA7A, cases: 500) { rng, tag in
            let catalog = ActionCatalog(capabilities: Self.capabilities(&rng))
            let urls = Self.urls(&rng)
            let names = urls.map(\.lastPathComponent)
            let actions = catalog.actions(for: urls)
            let ids = actions.map(\.id)
            let all = Set(catalog.allActions.map(\.id))
            #expect(Set(ids).count == ids.count, "\(tag): duplicate ids \(ids) for \(names)")
            for action in actions {
                #expect(!action.title.isEmpty && !action.detail.isEmpty, "\(tag): empty label on \(action.id)")
                #expect(all.contains(action.id), "\(tag): \(action.id) missing from allActions for \(names)")
                if catalog.capabilities.ffmpeg == nil {
                    #expect(!Self.isMedia(action.operation), "\(tag): \(action.id) offered without ffmpeg for \(names)")
                }
            }
            #expect(catalog.actions(for: urls) == actions, "\(tag): not deterministic for \(names)")
        }
    }

    /// Invariant: `allActions` itself has unique ids and each one looks itself up.
    @Test func allActionsResolve() {
        forAll(seed: 0xA11A, cases: 200) { rng, tag in
            let catalog = ActionCatalog(capabilities: Self.capabilities(&rng))
            let ids = catalog.allActions.map(\.id)
            #expect(Set(ids).count == ids.count, "\(tag): duplicate ids in allActions")
            for id in ids { #expect(catalog.action(id: id)?.id == id, "\(tag): \(id) does not resolve") }
        }
    }

    /// Invariant: size presets a person can type in Settings (parsed with
    /// ByteFormat.parse, as SettingsView does) give unique ids that resolve.
    @Test
    func typedPresetsGiveUniqueResolvableIds() {
        let typed = ["100kb", "100 KB", "100.4kb", "250kb", "500", "999", "1mb", "1.5mb", "2.54mb", "25mb", "10 MB"]
        forAll(seed: 0x5E77, cases: 300) { rng, tag in
            let image = (0..<rng.int(1...5)).compactMap { _ in ByteFormat.parse(rng.pick(typed)) }
            let video = (0..<rng.int(1...5)).compactMap { _ in ByteFormat.parse(rng.pick(typed)) }
            var caps = Self.capabilities(&rng)
            caps.ffmpeg = FFmpeg(ffmpeg: URL(fileURLWithPath: "/nonexistent/ffmpeg"), ffprobe: nil, encoders: [])
            let catalog = ActionCatalog(preferences: .init(imageSizeTargets: image, videoSizeTargets: video), capabilities: caps)
            for ext in ["jpg", "mov"] {
                let ids = catalog.actions(for: [Self.dir.appendingPathComponent("a.\(ext)")]).map(\.id)
                #expect(Set(ids).count == ids.count, "\(tag): duplicate ids \(ids) from presets \(image) \(video)")
                for id in ids { #expect(catalog.action(id: id) != nil, "\(tag): \(id) does not resolve, presets \(image) \(video)") }
            }
        }
    }

    /// Invariant: every chip title fits the chip. ChipView draws the title at
    /// 10.5 pt semibold rounded, one line, in 66 − 2×4 pt, and may shrink it to 0.7×.
    @Test func chipTitlesFitTheChip() {
        let base = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 10.5) } ?? base
        let room: CGFloat = (66 - 2 * 4) / 0.7
        let presets = [100_000, 250_000, 500_000, 999_000, 1_000_000, 2_500_000, 10_000_000, 25_000_000, 999_000_000]
        forAll(seed: 0xC41F, cases: 300) { rng, tag in
            var caps = Self.capabilities(&rng)
            if rng.bool() { caps.ffmpeg = FFmpeg(ffmpeg: URL(fileURLWithPath: "/x"), ffprobe: nil, encoders: Set(Self.encoders)) }
            let prefs = CatalogPreferences(imageSizeTargets: rng.subset(presets), videoSizeTargets: rng.subset(presets),
                                           imageResizeTargets: rng.subset([640, 1024, 2048, 4096]))
            let catalog = ActionCatalog(preferences: prefs, capabilities: caps)
            for action in catalog.actions(for: Self.urls(&rng)) + catalog.allActions {
                let width = (action.title as NSString).size(withAttributes: [.font: font]).width
                #expect(width <= room, "\(tag): '\(action.title)' is \(width) pt, room \(room) pt")
            }
        }
    }
}

// MARK: - Markdown sanitizer

@Suite("Properties: Markdown sanitizer")
struct MarkdownProperties {
    /// What a browser does to an attribute value before it reads the scheme:
    /// decode entities, drop tab and newline anywhere, trim C0 controls and spaces.
    static func browserView(_ attribute: String) -> String {
        var s = Markdown.unescape(attribute)
        s.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" }
        let c0 = CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(0x20))
        return s.trimmingCharacters(in: c0).lowercased()
    }

    static func attributes(_ name: String, in html: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "\(name)=\"([^\"]*)\"")
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// Remote = has a scheme, or is a network-path reference (`//host`, which
    /// browsers also accept written with backslashes).
    static func isRemote(_ src: String) -> Bool {
        let s = browserView(src)
        if s.range(of: "^[a-z][a-z0-9+.-]*:", options: .regularExpression) != nil { return true }
        let lead = s.prefix(2)
        return lead.count == 2 && lead.allSatisfy { $0 == "/" || $0 == "\\" }
    }

    static func isDangerousLink(_ href: String) -> Bool {
        let s = browserView(href)
        return ["javascript:", "vbscript:", "file:", "data:"].contains { s.hasPrefix($0) }
    }

    static func check(_ markdown: String, _ tag: String) {
        let html = Markdown.body(markdown)
        for src in attributes("src", in: html) {
            #expect(!isRemote(src), "\(tag): remote image src '\(src)' from \(markdown.debugDescription)")
        }
        for href in attributes("href", in: html) {
            #expect(!isDangerousLink(href), "\(tag): unsafe href '\(href)' from \(markdown.debugDescription)")
        }
    }

    static let schemes = ["http://", "https://", "javascript:", "file://", "file:", "data:", "mailto:", "vbscript:", ""]
    static let paths = ["evil.example/x.png", "alert(1)", "alert%281%29", "/etc/passwd", "image/png;base64,AAAA",
                        "me@example.com", "img/a.png", "../up.png", "#top", "a b.png"]

    static func target(_ rng: inout SplitMix64) -> String {
        var scheme = rng.mixCase(rng.pick(schemes))
        if rng.bool(0.25), scheme.count > 2 {  // A tab inside the scheme ("java\tscript:").
            let at = scheme.index(scheme.startIndex, offsetBy: rng.int(1...(scheme.count - 2)))
            scheme.insert("\t", at: at)
        }
        let lead = rng.bool(0.3) ? rng.pick([" ", "  ", "\t", " \t"]) : ""
        return lead + scheme + rng.pick(paths)
    }

    static func document(_ rng: inout SplitMix64, target: (inout SplitMix64) -> String) -> String {
        (0..<rng.int(1...4)).map { _ in
            let t = target(&rng)
            let piece: String = switch rng.int(0...4) {
            case 0: "![pic](\(t))"
            case 1: "[link](\(t))"
            case 2: "[![pic](\(t))](\(target(&rng)))"
            case 3: "- item [x](\(t)) and ![y](\(target(&rng)))"
            default: "| a |\n|---|\n| ![c](\(t)) |"
            }
            return rng.bool(0.3) ? "> " + piece : "text " + piece + " end"
        }.joined(separator: "\n\n")
    }

    /// Invariant: whatever schemes, case, leading whitespace or tabs a link or image
    /// uses, the HTML has no remote image and no javascript:/file:/data: link.
    @Test func noRemoteImagesOrScriptLinks() {
        forAll(seed: 0x5AFE, cases: 800) { rng, tag in
            Self.check(Self.document(&rng, target: Self.target), tag)
        }
    }

    /// Same invariant with a C0 control character before the scheme. Browsers
    /// strip those, so "\u{2}javascript:..." is still a javascript: URL.
    @Test
    func controlCharacterBeforeScheme() {
        forAll(seed: 0xC0C0, cases: 300) { rng, tag in
            Self.check(Self.document(&rng) { rng in
                String(Character(Unicode.Scalar(UInt8(rng.int(2...8))))) + rng.mixCase(rng.pick(["javascript:", "file:", "http://"])) + rng.pick(Self.paths)
            }, tag)
        }
    }

    /// Same invariant for network-path images written with backslashes, which
    /// browsers read as `//host` (the code already blocks the `//` spelling).
    @Test
    func backslashNetworkPathImages() {
        forAll(seed: 0xBAC5, cases: 200) { rng, tag in
            Self.check(Self.document(&rng) { rng in rng.pick(["\\\\", "/\\", "\\/"]) + "evil.example/x.png" }, tag)
        }
    }

    /// Invariant: inline() never crashes, whatever the text, including the
    /// U+0001 characters it uses internally to protect code spans.
    @Test
    func bodyNeverTraps() {
        let alphabet = ["a", " ", "`", "*", "_", "[", "]", "(", ")", "!", "\u{1}", "0", "5", "\n", "#", "|", "-"]
        forAll(seed: 0x7EA9, cases: 500) { rng, _ in
            _ = Markdown.body((0..<rng.int(0...40)).map { _ in rng.pick(alphabet) }.joined())
        }
    }
}

// MARK: - ByteFormat

@Suite("Properties: ByteFormat")
struct ByteFormatProperties {
    /// "999 KB" / "2.5 MB" / "1 byte" / "Zero KB" back to a byte count.
    static func value(_ text: String) -> Double? {
        let parts = text.replacingOccurrences(of: "\u{00A0}", with: " ").split(separator: " ")
        guard parts.count == 2 else { return nil }
        let number = parts[0] == "Zero" ? 0 : Double(parts[0].replacingOccurrences(of: ",", with: ""))
        let unit: Double? = switch parts[1].lowercased() {
        case "byte", "bytes": 1
        case "kb": 1e3
        case "mb": 1e6
        case "gb": 1e9
        case "tb": 1e12
        default: nil
        }
        guard let number, let unit else { return nil }
        return number * unit
    }

    static func randomSize(_ rng: inout SplitMix64) -> Int {
        // Log-uniform from 1 byte to 10 GB, plus exact unit boundaries.
        if rng.bool(0.3) {
            let boundary = rng.pick([1_000, 1_000_000, 1_000_000_000])
            return max(1, boundary + rng.int(-2...2))
        }
        return Int(pow(10, Double(rng.int(0...10_000)) / 1_000))
    }

    /// Invariant: a bigger file never shows a smaller size.
    @Test func stringIsMonotonic() {
        forAll(seed: 0xB17E, cases: 400) { rng, tag in
            let a = Int64(Self.randomSize(&rng)), b = Int64(Self.randomSize(&rng))
            let (lo, hi) = (min(a, b), max(a, b))
            let (sLo, sHi) = (ByteFormat.string(lo), ByteFormat.string(hi))
            guard let vLo = Self.value(sLo), let vHi = Self.value(sHi) else {
                Issue.record("\(tag): cannot read '\(sLo)' or '\(sHi)'"); return
            }
            #expect(vLo <= vHi, "\(tag): \(lo) → '\(sLo)' but \(hi) → '\(sHi)'")
        }
    }

    /// Invariants for size targets: monotonic, MB from exactly 1,000,000 up, KB below.
    @Test func targetIsMonotonicWithBoundaryUnits() {
        #expect(ByteFormat.target(999_999) == "999 KB")
        #expect(ByteFormat.target(1_000_000) == "1 MB")
        forAll(seed: 0x7A26, cases: 600) { rng, tag in
            let a = Self.randomSize(&rng), b = Self.randomSize(&rng)
            let (lo, hi) = (min(a, b), max(a, b))
            for n in [lo, hi] where n >= 1000 {
                let shown = ByteFormat.target(n)
                #expect(shown.hasSuffix(n >= 1_000_000 ? " MB" : " KB"), "\(tag): \(n) → '\(shown)'")
            }
            guard let vLo = Self.value(ByteFormat.target(lo)), let vHi = Self.value(ByteFormat.target(hi)) else {
                Issue.record("\(tag): unreadable target for \(lo) or \(hi)"); return
            }
            #expect(vLo <= vHi, "\(tag): target(\(lo)) = \(vLo) > target(\(hi)) = \(vHi)")
        }
    }

    /// Invariant: the filename suffix parses back to exactly the bytes shown
    /// ("32.3mb" is 32,300,000 bytes).
    @Test
    func suffixParsesBackExactly() {
        forAll(seed: 0x7A27, cases: 400) { rng, tag in
            let n = Self.randomSize(&rng)
            guard n >= 1000, let shown = Self.value(ByteFormat.target(n)) else { return }
            #expect(ByteFormat.parse(ByteFormat.suffix(n)) == Int(shown.rounded()),
                    "\(tag): \(n) → suffix '\(ByteFormat.suffix(n))' → \(ByteFormat.parse(ByteFormat.suffix(n)) ?? -1), shown \(ByteFormat.target(n))")
        }
    }

    /// Invariant: KB and whole-MB targets survive the id round trip through the catalog.
    @Test func sizeIdsRoundTrip() {
        let catalog = ActionCatalog(capabilities: Capabilities(ffmpeg: nil, sevenZip: nil, cwebp: nil, writableImageTypes: []))
        forAll(seed: 0x1D5, cases: 400) { rng, tag in
            let bytes = rng.bool() ? rng.int(1...999) * 1000 : rng.int(1...999) * 1_000_000
            let action = catalog.action(id: ActionCatalog.imageUnder(bytes).id)
            #expect(action?.operation == .imageUnder(bytes: bytes), "\(tag): \(bytes) → \(ActionCatalog.imageUnder(bytes).id)")
        }
    }

    /// Invariant: parse never traps; it returns nil or a positive count.
    @Test
    func parseNeverTraps() {
        let pieces = ["1", "0", "9", ".", "e", "-", "+", "inf", "nan", "kb", "mb", "gb", " ", "x", "19", "400"]
        forAll(seed: 0x9A25, cases: 500) { rng, tag in
            let text = (0..<rng.int(0...6)).map { _ in rng.pick(pieces) }.joined()
            if let n = ByteFormat.parse(text) { #expect(n > 0, "\(tag): '\(text)' → \(n)") }
        }
    }
}

// MARK: - Output naming

@Suite("Properties: Output naming")
struct OutputNamingProperties {
    /// Invariant: N reservations for the same name give N different paths, all
    /// in the folder, all keeping the extension, numbered base, base-2, base-3 …
    @Test func reservationsAreUniqueAndKeepTheExtension() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bases = ["photo", "photo-100kb", "my file", "a.b", "résumé", "x-2"]
        let exts = ["jpg", "tar.gz", "PDF", "", "7z"]
        forAll(seed: 0x9A3E, cases: 120) { rng, tag in
            let base = rng.pick(bases) + "-\(rng.int(0...1_000_000))"
            let ext = rng.pick(exts)
            // Some names already exist on disk.
            let existing = rng.int(0...3)
            for i in 0..<existing {
                let name = i == 0 ? base : "\(base)-\(i + 1)"
                FileManager.default.createFile(atPath: dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)").path, contents: nil)
            }
            let n = rng.int(1...12)
            let urls = (0..<n).map { _ in OutputNamer.reserve(base: base, ext: ext, in: dir) }
            defer { OutputNamer.release(urls) }
            #expect(Set(urls.map(\.path)).count == n, "\(tag): duplicates for \(base).\(ext)")
            for (i, url) in urls.enumerated() {
                #expect(url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL, "\(tag): \(url.path)")
                #expect(!FileManager.default.fileExists(atPath: url.path), "\(tag): \(url.lastPathComponent) already exists")
                if !ext.isEmpty { #expect(url.lastPathComponent.hasSuffix(".\(ext)"), "\(tag): \(url.lastPathComponent) lost .\(ext)") }
                let index = existing + i + 1
                let name = index == 1 ? base : "\(base)-\(index)"
                #expect(url.lastPathComponent == (ext.isEmpty ? name : "\(name).\(ext)"), "\(tag): got \(url.lastPathComponent)")
            }
        }
    }

    /// Invariant: baseName + "." + fullExtension rebuilds the file name.
    @Test func baseNameAndExtensionRebuildTheName() {
        let stems = ["photo", "my.file", "archive", "a b", "x"]
        let exts = ["jpg", "tar.gz", "TAR.GZ", "tar.bz2", "pdf", "md", ""]
        forAll(seed: 0xBA5E, cases: 300) { rng, tag in
            let ext = rng.pick(exts)
            let name = rng.pick(stems) + (ext.isEmpty ? "" : ".\(ext)")
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            let base = JobContext.baseName(of: url), full = JobContext.fullExtension(of: url)
            #expect((full.isEmpty ? base : "\(base).\(full)") == name, "\(tag): \(name) → '\(base)' + '\(full)'")
            if ["tar.gz", "TAR.GZ", "tar.bz2"].contains(ext) { #expect(full == ext, "\(tag): \(name) → '\(full)'") }
        }
    }
}
