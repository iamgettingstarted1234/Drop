// The command line tool. Same engine as the app.
//
//   drop actions photo.heic          what can this become?
//   drop run image.under-100kb *.heic
//   drop doctor                      which tools were found?

import Foundation
import DropCore

let usage = """
drop: convert and compress files on your Mac, offline.

USAGE
  drop <files...>                         List what you can do with these files
  drop run <action> <files...> [options]  Run an action
  drop actions                            List every action id
  drop doctor                             Show which tools and formats this Mac supports

OPTIONS
  -o, --output <dir>     Write results here instead of next to the originals
  --strip-metadata       Drop EXIF/GPS metadata from images
  --password <text>      Password for pdf.protect
  -j, --jobs <n>         Files to process at once (default: half your cores)

EXAMPLES
  drop run image.under-100kb ~/Desktop/*.heic
  drop run video.under-25mb clip.mov
  drop run pdf.combine scan1.pdf scan2.pdf photo.jpg
  drop run image.max-1600 -o ~/Downloads/small photos/*.jpg
"""

struct CLIError: Error, CustomStringConvertible {
    let description: String
}

func parseOptions(_ args: [String]) throws -> (files: [URL], options: ConversionOptions, password: String?, jobs: Int) {
    var files: [URL] = []
    var options = ConversionOptions()
    var password: String?
    var jobs = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    var index = 0
    func value() throws -> String {
        index += 1
        guard index < args.count else { throw CLIError(description: "\(args[index - 1]) needs a value") }
        return args[index]
    }
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "-o", "--output":
            let dir = URL(fileURLWithPath: (try value() as NSString).expandingTildeInPath)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            options.outputDirectory = dir
        case "--strip-metadata": options.stripMetadata = true
        case "--password": password = try value()
        case "-j", "--jobs": jobs = max(1, Int(try value()) ?? jobs)
        default:
            let url = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError(description: "No such file: \(arg)") }
            files.append(url)
        }
        index += 1
    }
    return (files, options, password, jobs)
}

func listActions(_ actions: [Action]) {
    let width = (actions.map(\.id.count).max() ?? 10) + 2
    for action in actions {
        print("  " + action.id.padding(toLength: width, withPad: " ", startingAt: 0) + action.detail)
    }
}

func doctor(_ caps: Capabilities) {
    func line(_ name: String, _ value: String?) {
        print("  " + name.padding(toLength: 12, withPad: " ", startingAt: 0) + (value ?? "not found"))
    }
    print("Tools")
    line("ffmpeg", caps.ffmpeg?.ffmpeg.path)
    line("ffprobe", caps.ffmpeg?.ffprobe?.path)
    line("7-Zip", caps.sevenZip?.path)
    line("cwebp", caps.cwebp?.path)
    if let ff = caps.ffmpeg {
        let hardware = ["h264_videotoolbox", "hevc_videotoolbox", "aac_at"].filter(ff.has)
        line("hardware", hardware.isEmpty ? "none" : hardware.joined(separator: ", "))
    }
    print("Image formats you can write")
    print("  " + ImageFormat.allCases.filter(caps.canWrite).map(\.title).joined(separator: ", "))
    if caps.ffmpeg == nil { print("\nVideo and audio need ffmpeg:  brew install ffmpeg") }
}

func report(_ label: String, _ result: Result<ConversionResult, Error>, failures: inout Int32) {
    switch result {
    case .success(let r):
        let outputs = r.outputs.map(\.lastPathComponent).joined(separator: ", ")
        var line = "✓ \(label) → \(outputs)  \(ByteFormat.string(r.inputBytes)) → \(ByteFormat.string(r.outputBytes))"
        if r.savings > 0.005 { line += " (−\(Int((r.savings * 100).rounded()))%)" }
        line += String(format: "  %.1fs", r.elapsed)
        if let note = r.note { line += "  · \(note)" }
        print(line)
    case .failure(let error as ConversionError) where error.isInformational:
        print("· \(label): \(error.localizedDescription)")
    case .failure(let error):
        failures += 1
        FileHandle.standardError.write(Data("✗ \(label): \(error.localizedDescription)\n".utf8))
    }
    fflush(stdout)
}

/// Caps how many conversions run at once.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ limit: Int) { free = limit }
    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

/// Runs every job with at most `jobs` in flight and prints one line per result.
func run(_ action: Action, files: [URL], options: ConversionOptions, jobs: Int, converter: Converter) async -> Int32 {
    let gate = Gate(jobs)
    var failures: Int32 = 0
    await withTaskGroup(of: (String, Result<ConversionResult, Error>).self) { group in
        for inputs in Converter.jobs(for: action, inputs: files) {
            group.addTask {
                let label = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files"
                await gate.enter()
                defer { Task { await gate.leave() } }
                do { return (label, .success(try await converter.run(action, inputs: inputs, options: options))) }
                catch { return (label, .failure(error)) }
            }
        }
        for await (label, result) in group {
            report(label, result, failures: &failures)
        }
    }
    return failures > 0 ? 1 : 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
let capabilities = Capabilities.detect()
let catalog = ActionCatalog(capabilities: capabilities)

do {
    switch arguments.first {
    case nil, "-h", "--help", "help":
        print(usage)
    case "doctor":
        doctor(capabilities)
    case "actions":
        listActions(catalog.allActions)
        print("\n  Custom sizes work too: image.under-250kb, video.under-8mb, image.max-1600, video.480p")
    case "run":
        guard arguments.count >= 3 else { throw CLIError(description: "Usage: drop run <action> <files...>") }
        let parsed = try parseOptions(Array(arguments.dropFirst(2)))
        guard !parsed.files.isEmpty else { throw CLIError(description: "No files given") }
        var action: Action
        if arguments[1] == "pdf.protect" {
            guard let password = parsed.password else { throw CLIError(description: "pdf.protect needs --password") }
            action = Action(id: "pdf.protect", title: "Protect", detail: "Add a password", symbol: "lock",
                            group: .edit, operation: .pdfProtect(password: password))
        } else {
            guard let found = catalog.action(id: arguments[1]) else {
                throw CLIError(description: "Unknown action \(arguments[1]). See: drop actions")
            }
            action = found
        }
        let code = await run(action, files: parsed.files, options: parsed.options, jobs: parsed.jobs,
                             converter: Converter(capabilities: capabilities))
        fflush(stdout)
        exit(code)
    default:
        let parsed = try parseOptions(arguments)
        let actions = catalog.actions(for: parsed.files)
        if actions.isEmpty {
            print("Nothing to do with these files yet.")
        } else {
            print("Actions for \(parsed.files.count == 1 ? parsed.files[0].lastPathComponent : "\(parsed.files.count) files"):")
            listActions(actions)
            print("\nRun one with: drop run <action> <files...>")
        }
    }
} catch {
    FileHandle.standardError.write(Data("drop: \(error)\n".utf8))
    exit(2)
}
