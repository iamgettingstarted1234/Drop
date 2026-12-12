// Sorts a file into image / video / audio / pdf / document / archive / other,
// from its extension and what macOS says that type is.

import Foundation
import UniformTypeIdentifiers

/// The broad family a file belongs to. Decides which actions the catalog offers.
public enum FileKind: String, Sendable, CaseIterable, Codable {
    case image, video, audio, pdf, document, archive, folder, other

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "avif",
        "jp2", "ico", "psd", "tga", "exr", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2",
    ]
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "3gp", "ts", "mts", "m2ts", "ogv",
    ]
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "oga", "opus", "wma", "caf", "m4b",
    ]
    static let documentExtensions: Set<String> = [
        "doc", "docx", "rtf", "rtfd", "odt", "txt", "text", "md", "markdown", "html", "htm", "csv", "tsv", "webarchive",
    ]
    static let archiveExtensions: Set<String> = [
        "zip", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "rar", "dmg", "cpio", "xar", "lzma", "zst",
    ]

    public static func of(_ url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        // Document packages (.rtfd) are folders on disk but documents to people.
        if documentExtensions.contains(ext) { return .document }
        if ext == "pdf" { return .pdf }

        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return .folder
        }
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        if archiveExtensions.contains(ext) { return .archive }

        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .text) { return .document }
        return .other
    }
}
