// Making and opening archives: zip, tar.gz, 7z, dmg.
//
// Notes:
// - Uses tools every Mac already has (ditto, bsdtar, hdiutil), 7z needs 7zz or 7z installed.
// - Unpacking refuses symlinks that point outside the folder it made.

import Foundation

/// Archives through the tools every Mac ships with (ditto, bsdtar, hdiutil),
/// plus 7-Zip when it is installed.
enum ArchiveEngine {
    static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
    static let tar = URL(fileURLWithPath: "/usr/bin/tar")
    static let gzip = URL(fileURLWithPath: "/usr/bin/gzip")
    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")

    static func create(_ inputs: [URL], format: ArchiveFormat, ctx: JobContext) async throws -> String? {
        let first = inputs[0]
        let directory = ctx.options.outputDirectory ?? first.deletingLastPathComponent()
        let base = inputs.count == 1 ? JobContext.baseName(of: first) : "Archive"
        let output = ctx.output(named: base, ext: format.fileExtension, in: directory)

        // Stage the inputs side by side in one folder. On APFS copies are clones,
        // so this is instant and takes no extra space, even for large folders.
        let staging = ctx.temporaryURL(ext: "")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for input in inputs {
            try FileManager.default.copyItem(at: input, to: staging.appendingPathComponent(input.lastPathComponent))
        }
        let names = inputs.map(\.lastPathComponent)
        ctx.progress(0.1)

        let result: ProcessOutput
        switch format {
        case .zip:
            result = try await ProcessRunner.run(ditto, ["-c", "-k", "--sequesterRsrc", "--zlibCompressionLevel", "9"]
                + (inputs.count == 1 ? ["--keepParent", staging.appendingPathComponent(names[0]).path] : [staging.path])
                + [output.path])
        case .tarGz:
            result = try await ProcessRunner.run(tar, ["--no-mac-metadata", "-czf", output.path, "-C", staging.path] + names)
        case .sevenZip:
            guard let sevenZip = ctx.capabilities.sevenZip else { throw ConversionError.toolMissing("sevenzip") }
            result = try await ProcessRunner.run(sevenZip, ["a", "-t7z", "-mx=9", "-bso0", "-bsp0", output.path] + names, currentDirectory: staging)
        case .dmg:
            let source: URL
            if inputs.count == 1, FileKind.of(first) == .folder {
                source = staging.appendingPathComponent(names[0])
            } else {
                source = staging
            }
            result = try await ProcessRunner.run(hdiutil, ["create", "-volname", base, "-srcfolder", source.path, "-ov", "-format", "UDZO", "-quiet", output.path])
        }
        guard result.status == 0 else { throw ConversionError.failed(failure(result, "Could not create \(format.title)")) }
        return "\(inputs.count) item\(inputs.count == 1 ? "" : "s")"
    }

    /// Extracts into a folder named after the archive. When the archive holds a
    /// single top-level item, that item is placed directly instead of being
    /// wrapped in an extra folder.
    static func extract(_ input: URL, ctx: JobContext) async throws -> String? {
        let ext = JobContext.fullExtension(of: input).lowercased()
        let scratch = ctx.temporaryURL(ext: "")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        switch ext {
        case "dmg":
            try await extractDiskImage(input, into: scratch)
        case "gz" where !input.lastPathComponent.lowercased().hasSuffix(".tar.gz"):
            // Decompress a clone in place, so a large file never has to fit in memory.
            let copy = scratch.appendingPathComponent(JobContext.baseName(of: input) + ".gz")
            try FileManager.default.copyItem(at: input, to: copy)
            let result = try await ProcessRunner.run(gzip, ["-d", "-f", copy.path])
            guard result.status == 0 else { throw ConversionError.failed(failure(result, "Could not decompress")) }
        case "7z" where ctx.capabilities.sevenZip != nil:
            let result = try await ProcessRunner.run(ctx.capabilities.sevenZip!, ["x", "-y", "-bso0", "-bsp0", "-o\(scratch.path)", input.path])
            guard result.status == 0 else { throw ConversionError.failed(failure(result, "Could not extract")) }
        default:
            // bsdtar reads zip, tar.*, 7z, rar, xar, cpio, iso and more.
            let result = try await ProcessRunner.run(tar, ["-xf", input.path, "-C", scratch.path])
            guard result.status == 0 else { throw ConversionError.failed(failure(result, "Could not extract \(input.lastPathComponent)")) }
        }
        ctx.progress(0.8)
        try rejectEscapingLinks(in: scratch)

        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }
        guard !items.isEmpty else { throw ConversionError.failed("\(input.lastPathComponent) is empty") }
        let directory = ctx.options.outputDirectory ?? input.deletingLastPathComponent()

        if items.count == 1 {
            let item = items[0]
            let output = ctx.output(named: JobContext.baseName(of: item), ext: JobContext.fullExtension(of: item), in: directory)
            try fm.moveItem(at: item, to: output)
            return nil
        }
        let output = ctx.output(named: JobContext.baseName(of: input), ext: "", in: directory)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        for item in items { try fm.moveItem(at: item, to: output.appendingPathComponent(item.lastPathComponent)) }
        return "\(items.count) items"
    }

    private static func extractDiskImage(_ input: URL, into scratch: URL) async throws {
        let mountPoint = FileManager.default.temporaryDirectory.appendingPathComponent("drop-mount-\(UUID().uuidString)")
        let attach = try await ProcessRunner.run(hdiutil, ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mountPoint.path, input.path])
        guard attach.status == 0 else { throw ConversionError.failed(failure(attach, "Could not open disk image")) }
        defer {
            _ = ProcessRunner.runSync(hdiutil, ["detach", "-quiet", "-force", mountPoint.path])
            try? FileManager.default.removeItem(at: mountPoint)
        }
        let items = try FileManager.default.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)
            .filter { item in
                // Skip hidden files and the usual "drag here to install" link to /Applications.
                let isLink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                return !item.lastPathComponent.hasPrefix(".") && !(isLink && item.lastPathComponent == "Applications")
            }
        for item in items {
            let result = try await ProcessRunner.run(ditto, [item.path, scratch.appendingPathComponent(item.lastPathComponent).path])
            guard result.status == 0 else { throw ConversionError.failed(failure(result, "Could not copy from disk image")) }
        }
    }

    /// Deletes symbolic links that point outside the extracted folder, so an
    /// archive cannot plant a link to, say, ~/.ssh next to the user's files.
    static func rejectEscapingLinks(in root: URL) throws {
        let fm = FileManager.default
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        // Several top-level items move out together, so links between them are
        // fine. A single item moves out alone (see extract), so its links must
        // stay inside that item, not merely inside root.
        let tops = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
        let base = tops.count == 1 ? rootPath + tops[0] + "/" : rootPath
        for case let item as URL in walker {
            guard (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
                  let destination = try? fm.destinationOfSymbolicLink(atPath: item.path) else { continue }
            let target = destination.hasPrefix("/")
                ? URL(fileURLWithPath: destination)
                : item.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(destination)
            let resolved = target.standardizedFileURL.path
            if !resolved.hasPrefix(base) { try fm.removeItem(at: item) }
        }
    }

    private static func failure(_ output: ProcessOutput, _ fallback: String) -> String {
        let message = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? fallback : "\(fallback): \(message.split(separator: "\n").last ?? "")"
    }
}
