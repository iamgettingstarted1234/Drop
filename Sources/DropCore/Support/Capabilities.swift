// What this Mac can actually do: is ffmpeg there, can it write HEIC, AVIF...
// Checked once at launch so the fan never offers something that will fail.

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
        // Listed is not the same as working: virtual Macs list HEIC and AVIF
        // but have no encoder, so those two are probed with a real encode.
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
            .filter { type in
                [ImageFormat.heic, .avif].contains { $0.utType.identifier == type } ? encodes(type) : true
            }
        return Capabilities(
            ffmpeg: FFmpeg.locate(),
            sevenZip: ToolLocator.find(["7zz", "7z"], env: "DROP_7Z"),
            cwebp: ToolLocator.find(["cwebp"], env: "DROP_CWEBP"),
            writableImageTypes: writable
        )
    }

    /// Encodes an 8×8 image in memory to see whether `type` really works here.
    static func encodes(_ type: String) -> Bool {
        guard let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = context.makeImage() else { return false }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) && data.length > 0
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
