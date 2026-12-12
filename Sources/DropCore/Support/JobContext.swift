// One running job's workspace. Engines never write the final file directly:
// they get a hidden temp path from here, and only when the job succeeds is it
// moved next to the original under a name that doesn't clash.
// On failure or cancel the temp files are deleted. The original is never touched.
// Also the error messages people actually see.

import Foundation

public enum ConversionError: LocalizedError, Equatable {
    case unsupported(String)
    case toolMissing(String)
    case cannotRead(URL)
    case failed(String)
    case targetUnreachable(String)
    case noSubject
    case noText
    /// Not a failure: the result would not be any better than the input.
    case alreadyOptimal(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let what): "This Mac can't do that yet (\(what))"
        case .toolMissing(let tool): "This needs a free helper called \(tool == "ffprobe" ? "ffmpeg" : tool). Install it in Terminal with: brew install \(tool == "ffprobe" ? "ffmpeg" : tool)"
        case .cannotRead(let url): "Couldn't open \(url.lastPathComponent). It may be damaged or still downloading."
        case .failed(let message): message
        case .targetUnreachable(let message): message
        case .noSubject: "Couldn't find a person or object to cut out"
        case .noText: "Didn't find any words in this file"
        case .alreadyOptimal(let message): message
        }
    }

    public var isInformational: Bool {
        if case .alreadyOptimal = self { return true }
        return false
    }
}

public struct ConversionOptions: Sendable {
    /// Where results go. `nil` means next to each original.
    public var outputDirectory: URL?
    /// Drop EXIF, GPS and other metadata from images.
    public var stripMetadata: Bool

    public init(outputDirectory: URL? = nil, stripMetadata: Bool = false) {
        self.outputDirectory = outputDirectory
        self.stripMetadata = stripMetadata
    }
}

public struct ConversionResult: Sendable {
    public let inputs: [URL]
    public let outputs: [URL]
    public let inputBytes: Int64
    public let outputBytes: Int64
    public let elapsed: TimeInterval
    public let note: String?

    /// Fraction saved, e.g. 0.96 for a 96% smaller result. Negative if larger.
    public var savings: Double {
        guard inputBytes > 0 else { return 0 }
        return 1 - Double(outputBytes) / Double(inputBytes)
    }
}

/// Per-job state handed to the engines. Outputs are written to hidden staging
/// paths and only moved into place when the whole job succeeds, so a failed or
/// cancelled job never leaves half-written files next to the user's originals.
final class JobContext: @unchecked Sendable {
    let options: ConversionOptions
    let capabilities: Capabilities
    private let progressHandler: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var staged: [(staging: URL, final: URL)] = []
    private var temporaryItems: [URL] = []

    init(options: ConversionOptions, capabilities: Capabilities, progress: @escaping @Sendable (Double) -> Void) {
        self.options = options
        self.capabilities = capabilities
        self.progressHandler = progress
    }

    func progress(_ value: Double) { progressHandler(min(max(value, 0), 0.999)) }

    func ffmpeg() throws -> FFmpeg {
        guard let ffmpeg = capabilities.ffmpeg else { throw ConversionError.toolMissing("ffmpeg") }
        return ffmpeg
    }

    /// Reserves `photo-100kb.jpg` (or `photo-100kb-2.jpg` …) next to the input and
    /// returns a staging URL to write to. Pass `ext: ""` for a folder output.
    func output(for input: URL, suffix: String?, ext: String) -> URL {
        let directory = options.outputDirectory ?? input.deletingLastPathComponent()
        var base = Self.baseName(of: input)
        if let suffix, !suffix.isEmpty { base += "-\(suffix)" }
        return output(named: base, ext: ext, in: directory)
    }

    func output(named base: String, ext: String, in directory: URL) -> URL {
        let final = OutputNamer.reserve(base: base, ext: ext, in: directory)
        let stagingName = ".drop-\(UUID().uuidString.prefix(8))-\(final.lastPathComponent)"
        let staging = directory.appendingPathComponent(stagingName)
        lock.lock()
        staged.append((staging, final))
        lock.unlock()
        return staging
    }

    /// A scratch file or folder that is deleted when the job ends.
    func temporaryURL(ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("drop-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        lock.lock()
        temporaryItems.append(url)
        lock.unlock()
        return url
    }

    func commit() throws -> [URL] {
        lock.lock()
        let items = staged
        staged.removeAll()
        lock.unlock()
        defer { cleanupTemporary(); OutputNamer.release(items.map(\.final)) }
        var results: [URL] = []
        let fm = FileManager.default
        for item in items where fm.fileExists(atPath: item.staging.path) {
            var destination = item.final
            if fm.fileExists(atPath: destination.path) {
                // Someone created the name after we reserved it; pick the next free one.
                destination = OutputNamer.reserve(
                    base: Self.baseName(of: destination),
                    ext: Self.fullExtension(of: destination),
                    in: destination.deletingLastPathComponent()
                )
                OutputNamer.release([destination])
            }
            do {
                try fm.moveItem(at: item.staging, to: destination)
            } catch {
                // All or nothing: take back what was moved and drop the rest of the staging files.
                for moved in results { try? fm.removeItem(at: moved) }
                for left in items { try? fm.removeItem(at: left.staging) }
                throw error
            }
            results.append(destination)
        }
        return results
    }

    func rollback() {
        lock.lock()
        let items = staged
        staged.removeAll()
        lock.unlock()
        for item in items { try? FileManager.default.removeItem(at: item.staging) }
        OutputNamer.release(items.map(\.final))
        cleanupTemporary()
    }

    private func cleanupTemporary() {
        lock.lock()
        let items = temporaryItems
        temporaryItems.removeAll()
        lock.unlock()
        for item in items { try? FileManager.default.removeItem(at: item) }
    }

    /// `archive.tar.gz` → `archive`, `photo.jpg` → `photo`.
    static func baseName(of url: URL) -> String {
        let name = url.lastPathComponent
        let ext = fullExtension(of: url)
        return ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    }

    static func fullExtension(of url: URL) -> String {
        let lower = url.lastPathComponent.lowercased()
        for compound in ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"] where lower.hasSuffix("." + compound) {
            return String(url.lastPathComponent.suffix(compound.count))
        }
        return url.pathExtension
    }
}

/// Hands out unique output names, also across jobs running at the same time.
enum OutputNamer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reserved = Set<String>()

    static func reserve(base: String, ext: String, in directory: URL) -> URL {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        var index = 1
        while true {
            let name = index == 1 ? base : "\(base)-\(index)"
            let url = directory.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            if !reserved.contains(url.path), !fm.fileExists(atPath: url.path) {
                reserved.insert(url.path)
                return url
            }
            index += 1
        }
    }

    static func release(_ urls: [URL]) {
        lock.lock()
        for url in urls { reserved.remove(url.path) }
        lock.unlock()
    }
}

extension URL {
    var fileSize: Int64 {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            // Attributes, not resourceValues: URL caches resource values, so a
            // file rewritten in place (shrink retries) would report its old size.
            return ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: self, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let file as URL in enumerator {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
}
