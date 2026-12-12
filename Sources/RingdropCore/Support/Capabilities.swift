import Foundation
import ImageIO

/// What this Mac can do: which external tools exist and which formats can be written.
/// Detected once at startup; the catalog only offers actions that will work.
public struct Capabilities: Sendable {
    public var ffmpeg: FFmpeg?
    public var sevenZip: URL?
    public var cwebp: URL?
    public var writableImageTypes: Set<String>

    public init(ffmpeg: FFmpeg?, sevenZip: URL?, cwebp: URL?, writableImageTypes: Set<String>) {
        self.ffmpeg = ffmpeg
        self.sevenZip = sevenZip
        self.cwebp = cwebp
        self.writableImageTypes = writableImageTypes
    }

    public static func detect() -> Capabilities {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return Capabilities(
            ffmpeg: FFmpeg.locate(),
            sevenZip: ToolLocator.find(["7zz", "7z"], env: "RINGDROP_7Z"),
            cwebp: ToolLocator.find(["cwebp"], env: "RINGDROP_CWEBP"),
            writableImageTypes: writable
        )
    }

    public func canWrite(_ format: ImageFormat) -> Bool {
        if writableImageTypes.contains(format.utType.identifier) { return true }
        if format == .webp { return cwebp != nil || ffmpeg?.has("libwebp") == true }
        return false
    }

    public var hasFFmpeg: Bool { ffmpeg != nil }
}

public enum ToolLocator {
    /// Searches, in order: an environment override, the app bundle's `bin` folder,
    /// Homebrew and MacPorts prefixes, then `PATH`. GUI apps get a minimal `PATH`,
    /// so the fixed prefixes matter.
    public static func find(_ names: [String], env: String? = nil) -> URL? {
        let fm = FileManager.default
        if let env, let override = ProcessInfo.processInfo.environment[env], fm.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        var dirs: [String] = []
        if let resources = Bundle.main.resourceURL?.appendingPathComponent("bin").path { dirs.append(resources) }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in dirs {
            for name in names {
                let path = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        return nil
    }
}
