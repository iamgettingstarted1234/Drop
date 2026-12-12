// What an action is: an id like "image.under-100kb", a title for the chip,
// a group (which decides its colour), and what it actually does.
// Also the little "100kb" <-> bytes parser.

import Foundation

/// What a conversion does, independent of how it is shown.
public enum Operation: Hashable, Sendable, Codable {
    // Images
    case imageConvert(ImageFormat)
    case imageUnder(bytes: Int)
    case imageResize(maxPixels: Int)
    case imageRemoveBackground
    case imageRecognizeText
    case imageStripMetadata
    // PDF (combinePDF also accepts images)
    case combinePDF
    case pdfCompress(PDFCompression)
    case pdfToImages(ImageFormat)
    case pdfToText
    case pdfSplit
    case pdfRotate
    case pdfProtect(password: String)
    // Video
    case videoConvert(VideoFormat, VideoCodec?)
    case videoUnder(bytes: Int)
    case videoScale(height: Int)
    case videoToGIF
    case videoExtractAudio(AudioFormat)
    case videoMute
    case videoPoster
    case videoRotate
    // Audio
    case audioConvert(AudioFormat)
    case audioNormalize
    case audioJoin
    // Documents
    case documentConvert(DocumentFormat)
    // Archives
    case archiveCreate(ArchiveFormat)
    case archiveExtract

    /// True when every input goes into one output (merge, join, archive).
    public var combinesInputs: Bool {
        switch self {
        case .combinePDF, .audioJoin, .archiveCreate: true
        default: false
        }
    }
}

/// One choice on the wheel: an operation plus how to show it.
public struct Action: Identifiable, Hashable, Sendable {
    public enum Group: String, Sendable, Codable, CaseIterable {
        case convert, shrink, edit, extract, combine
    }

    /// Stable id, also used by the command-line tool (e.g. `image.under-100kb`).
    public let id: String
    /// Short label that fits in a wheel chip ("JPG", "≤100 KB").
    public let title: String
    /// One sentence for tooltips and the CLI listing.
    public let detail: String
    /// SF Symbol name.
    public let symbol: String
    public let group: Group
    public let operation: Operation

    public init(id: String, title: String, detail: String, symbol: String, group: Group, operation: Operation) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.group = group
        self.operation = operation
    }

    public var combinesInputs: Bool { operation.combinesInputs }
}

public enum ByteFormat {
    /// "2.4 MB", "980 KB" (decimal units, like Finder).
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Label for size targets: "100 KB", "1 MB", "2.5 MB".
    public static func target(_ bytes: Int) -> String {
        if bytes >= 1_000_000 {
            let mb = Double(bytes) / 1_000_000
            return mb.rounded() == mb ? "\(Int(mb)) MB" : String(format: "%.1f MB", mb)
        }
        return "\(bytes / 1000) KB"
    }

    /// Filename suffix for size targets: "100kb", "2.5mb".
    public static func suffix(_ bytes: Int) -> String {
        target(bytes).replacingOccurrences(of: " ", with: "").lowercased()
    }

    /// Parses "100kb", "100 KB", "2.5mb", "500000" into bytes (decimal units).
    public static func parse(_ text: String) -> Int? {
        let s = text.lowercased().replacingOccurrences(of: " ", with: "")
        let units: [(String, Double)] = [("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1)]
        for (unit, factor) in units where s.hasSuffix(unit) {
            guard let value = Double(s.dropLast(unit.count)) else { return nil }
            return bytes(value * factor)
        }
        guard let value = Double(s) else { return nil }
        return bytes(value)
    }

    /// Rounds to whole bytes ("8.2mb" is 8,200,000, not 8,199,999) and refuses
    /// zero, negative, infinite or absurdly large sizes instead of trapping.
    private static func bytes(_ value: Double) -> Int? {
        guard value.isFinite, value >= 1, value < 1e15 else { return nil }
        return Int(value.rounded())
    }
}
