// The front door of DropCore. Give it an action and some files, it picks the
// engine and runs it. The app and the CLI both go through here.

import Foundation

/// Runs one job: an action applied to one input, or to all inputs for actions
/// that combine them. Thread-safe; run as many jobs at once as you like.
public struct Converter: Sendable {
    public let capabilities: Capabilities

    public init(capabilities: Capabilities = .detect()) {
        self.capabilities = capabilities
    }

    /// Splits a request into jobs: one per file, or a single job for combining actions.
    public static func jobs(for action: Action, inputs: [URL]) -> [[URL]] {
        action.combinesInputs ? [inputs] : inputs.map { [$0] }
    }

    public func run(
        _ action: Action,
        inputs: [URL],
        options: ConversionOptions = .init(),
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> ConversionResult {
        guard let first = inputs.first else { throw ConversionError.failed("No input files") }
        if !action.combinesInputs && inputs.count > 1 {
            throw ConversionError.failed("\(action.title) works on one file per job")
        }
        let started = Date()
        let ctx = JobContext(options: options, capabilities: capabilities, progress: progress)
        do {
            try Task.checkCancellation()
            let note = try await perform(action.operation, inputs: inputs, first: first, ctx: ctx)
            try Task.checkCancellation()
            let outputs = try ctx.commit()
            progress(1)
            return ConversionResult(
                inputs: inputs,
                outputs: outputs,
                inputBytes: inputs.reduce(0) { $0 + $1.fileSize },
                outputBytes: outputs.reduce(0) { $0 + $1.fileSize },
                elapsed: Date().timeIntervalSince(started),
                note: note
            )
        } catch {
            ctx.rollback()
            throw error
        }
    }

    private func perform(_ operation: Operation, inputs: [URL], first: URL, ctx: JobContext) async throws -> String? {
        switch operation {
        case .imageConvert(let format): try ImageEngine.convert(first, to: format, ctx: ctx)
        case .imageUnder(let bytes): try ImageEngine.shrink(first, under: bytes, ctx: ctx)
        case .imageResize(let pixels): try ImageEngine.resize(first, maxPixels: pixels, ctx: ctx)
        case .imageRemoveBackground: try ImageEngine.removeBackground(first, ctx: ctx)
        case .imageRecognizeText: try ImageEngine.recognizeText(first, ctx: ctx)
        case .imageStripMetadata: try ImageEngine.stripMetadata(first, ctx: ctx)

        case .combinePDF: try PDFEngine.combine(inputs, ctx: ctx)
        case .pdfCompress(let level): try PDFEngine.compress(first, level: level, ctx: ctx)
        case .pdfToImages(let format): try PDFEngine.toImages(first, format: format, ctx: ctx)
        case .pdfToText: try PDFEngine.toText(first, ctx: ctx)
        case .pdfSplit: try PDFEngine.split(first, ctx: ctx)
        case .pdfRotate: try PDFEngine.rotate(first, ctx: ctx)
        case .pdfProtect(let password): try PDFEngine.protect(first, password: password, ctx: ctx)

        case .videoConvert(let format, let codec): try await MediaEngine.convertVideo(first, to: format, codec: codec, ctx: ctx)
        case .videoUnder(let bytes): try await MediaEngine.shrinkVideo(first, under: bytes, ctx: ctx)
        case .videoScale(let height): try await MediaEngine.scaleVideo(first, height: height, ctx: ctx)
        case .videoToGIF: try await MediaEngine.toGIF(first, ctx: ctx)
        case .videoExtractAudio(let format): try await MediaEngine.extractAudio(first, format: format, ctx: ctx)
        case .videoMute: try await MediaEngine.mute(first, ctx: ctx)
        case .videoPoster: try await MediaEngine.poster(first, ctx: ctx)
        case .videoRotate: try await MediaEngine.rotateVideo(first, ctx: ctx)

        case .audioConvert(let format): try await MediaEngine.convertAudio(first, to: format, ctx: ctx)
        case .audioNormalize: try await MediaEngine.normalize(first, ctx: ctx)
        case .audioJoin: try await MediaEngine.join(inputs, ctx: ctx)

        case .documentConvert(let format): try await DocumentEngine.convert(first, to: format, ctx: ctx)

        case .archiveCreate(let format): try await ArchiveEngine.create(inputs, format: format, ctx: ctx)
        case .archiveExtract: try await ArchiveEngine.extract(first, ctx: ctx)
        }
    }
}
