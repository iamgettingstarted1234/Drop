// The output formats Drop knows, with the extension and type for each.

import Foundation
import UniformTypeIdentifiers

public enum ImageFormat: String, Sendable, Codable, CaseIterable {
    case jpeg, png, heic, avif, webp, tiff, gif, bmp

    public init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "png": self = .png
        case "heic", "heif": self = .heic
        case "avif": self = .avif
        case "webp": self = .webp
        case "tif", "tiff": self = .tiff
        case "gif": self = .gif
        case "bmp": self = .bmp
        default: return nil
        }
    }

    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    public var title: String {
        switch self {
        case .jpeg: "JPG"
        case .webp: "WebP"
        default: rawValue.uppercased()
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .avif: UTType("public.avif") ?? .image
        case .webp: .webP
        case .tiff: .tiff
        case .gif: .gif
        case .bmp: .bmp
        }
    }

    public var isLossy: Bool { [.jpeg, .heic, .avif, .webp].contains(self) }
    public var supportsAlpha: Bool { [.png, .heic, .avif, .webp, .tiff, .gif].contains(self) }
}

public enum VideoFormat: String, Sendable, Codable, CaseIterable {
    case mp4, mov, mkv, webm
    public var fileExtension: String { rawValue }
    public var title: String { rawValue.uppercased() }
}

public enum VideoCodec: String, Sendable, Codable {
    case h264, hevc
}

public enum AudioFormat: String, Sendable, Codable, CaseIterable {
    case mp3, m4a, wav, flac, aiff, opus

    public init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "mp3": self = .mp3
        case "m4a", "aac", "m4b": self = .m4a
        case "wav": self = .wav
        case "flac": self = .flac
        case "aif", "aiff": self = .aiff
        case "opus", "ogg", "oga": self = .opus
        default: return nil
        }
    }

    public var fileExtension: String { rawValue }
    public var title: String { rawValue.uppercased() }
}

public enum DocumentFormat: String, Sendable, Codable, CaseIterable {
    case pdf, html, txt, docx, rtf, odt
    public var fileExtension: String { rawValue }
    public var title: String { rawValue.uppercased() }
}

public enum ArchiveFormat: String, Sendable, Codable, CaseIterable {
    case zip, tarGz, sevenZip, dmg

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .tarGz: "tar.gz"
        case .sevenZip: "7z"
        case .dmg: "dmg"
        }
    }

    public var title: String {
        switch self {
        case .zip: "ZIP"
        case .tarGz: "TAR.GZ"
        case .sevenZip: "7Z"
        case .dmg: "DMG"
        }
    }
}

public enum PDFCompression: String, Sendable, Codable {
    case balanced, strong

    /// Resolution and JPEG quality for pictures in the PDF. Text and vector
    /// art are never rasterised unless the whole page is a scan.
    var dpi: CGFloat { self == .balanced ? 200 : 150 }
    var quality: Double { self == .balanced ? 0.8 : 0.6 }
}
