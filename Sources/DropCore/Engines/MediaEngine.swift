// Video and audio, all through ffmpeg.
//
// Notes:
// - If the streams already fit the target, they're copied, not re-encoded.
// - "Under N MB" works out the bitrate from the duration, checks the real size,
//   and goes again with a lower bitrate if it missed.

import Foundation

/// Video and audio on ffmpeg, using Apple's VideoToolbox and AudioToolbox
/// hardware encoders when ffmpeg was built with them.
enum MediaEngine {
    // MARK: Video

    static func convertVideo(_ input: URL, to format: VideoFormat, codec: VideoCodec?, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.hasVideo else { throw ConversionError.failed("\(input.lastPathComponent) has no video track") }
        let output = ctx.output(for: input, suffix: codec == .hevc ? "hevc" : nil, ext: format.fileExtension)
        let progress: @Sendable (Double) -> Void = { ctx.progress($0) }

        switch format {
        case .mkv:
            do {
                try await ff.run(["-i", input.path, "-map", "0:v?", "-map", "0:a?", "-c", "copy", output.path], duration: info.duration, progress: progress)
                return "Remuxed without re-encoding"
            } catch {
                try await ff.run(["-i", input.path] + videoArgs(.h264, ff: ff) + audioArgsForMP4(info, ff: ff) + [output.path], duration: info.duration, progress: progress)
                return nil
            }
        case .webm:
            guard ff.has("libvpx-vp9") else { throw ConversionError.toolMissing("ffmpeg with libvpx") }
            let audio: [String] = info.hasAudio ? (ff.has("libopus") ? ["-c:a", "libopus", "-b:a", "160k"] : ["-c:a", "libvorbis"]) : ["-an"]
            try await ff.run([
                "-i", input.path, "-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1",
                "-deadline", "good", "-cpu-used", "4",
            ] + audio + [output.path], duration: info.duration, progress: progress)
            return nil
        case .mp4, .mov:
            let canRemux = codec == nil
                && ["h264", "hevc"].contains(info.videoCodec ?? "")
                && (!info.hasAudio || ["aac", "mp3", "alac"].contains(info.audioCodec ?? ""))
            if canRemux {
                var args = ["-i", input.path, "-map", "0:v:0", "-map", "0:a?", "-c", "copy"]
                if info.videoCodec == "hevc" { args += ["-tag:v", "hvc1"] }
                if format == .mp4 { args += ["-movflags", "+faststart"] }
                try await ff.run(args + [output.path], duration: info.duration, progress: progress)
                return "Remuxed without re-encoding (instant, lossless)"
            }
            var args = ["-i", input.path, "-map", "0:v:0", "-map", "0:a?"] + videoArgs(codec ?? .h264, ff: ff, tenBit: info.tenBit) + audioArgsForMP4(info, ff: ff)
            if format == .mp4 { args += ["-movflags", "+faststart"] }
            try await ff.run(args + [output.path], duration: info.duration, progress: progress)
            return hardwareNote(codec ?? .h264, ff: ff)
        }
    }

    /// Encodes at a bitrate computed from the target size, then checks the real
    /// size and retries with a corrected bitrate, so the result is always under it.
    static func shrinkVideo(_ input: URL, under bytes: Int, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.hasVideo, info.duration > 0 else { throw ConversionError.cannotRead(input) }
        if input.fileSize <= Int64(bytes) {
            throw ConversionError.alreadyOptimal("\(input.lastPathComponent) is already under \(ByteFormat.target(bytes))")
        }
        let output = ctx.output(for: input, suffix: ByteFormat.suffix(bytes), ext: "mp4")
        let containerOverhead = 0.97
        var totalBitrate = Double(bytes) * 8 / info.duration * containerOverhead
        let audioBitrate: Double = info.hasAudio ? min(128_000, max(32_000, totalBitrate * 0.12)) : 0

        for attempt in 0..<4 {
            let videoBitrate = totalBitrate - audioBitrate
            guard videoBitrate > 40_000 else {
                throw ConversionError.targetUnreachable("\(ByteFormat.target(bytes)) is too small for a \(Int(info.duration))-second video")
            }
            let height = targetHeight(for: videoBitrate, source: info.height)
            var args = ["-i", input.path, "-map", "0:v:0", "-map", "0:a:0?"]
            if height < info.height { args += ["-vf", "scale=-2:\(height):flags=lanczos"] }
            args += bitrateVideoArgs(Int(videoBitrate), ff: ff)
            args += info.hasAudio ? ["-c:a", ff.has("aac_at") ? "aac_at" : "aac", "-b:a", "\(Int(audioBitrate))", "-ac", "2"] : ["-an"]
            args += ["-movflags", "+faststart", output.path]
            let base = Double(attempt) / 4
            try await ff.run(args, duration: info.duration) { ctx.progress(base + $0 / 4) }

            let actual = Double(output.fileSize)
            if actual <= Double(bytes) {
                return "\(height)p at \(Int(videoBitrate / 1000)) kbps"
            }
            totalBitrate *= (Double(bytes) / actual) * 0.93
        }
        throw ConversionError.targetUnreachable("Could not get \(input.lastPathComponent) under \(ByteFormat.target(bytes))")
    }

    static func scaleVideo(_ input: URL, height: Int, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.height > height else {
            throw ConversionError.alreadyOptimal("\(input.lastPathComponent) is already \(info.height)p or smaller")
        }
        let output = ctx.output(for: input, suffix: "\(height)p", ext: "mp4")
        // 10-bit (HDR) sources stay 10-bit as HEVC rather than being cut to 8-bit H.264.
        try await ff.run(["-i", input.path, "-map", "0:v:0", "-map", "0:a?", "-vf", "scale=-2:\(height):flags=lanczos"]
            + videoArgs(info.tenBit ? .hevc : .h264, ff: ff, tenBit: info.tenBit) + audioArgsForMP4(info, ff: ff) + ["-movflags", "+faststart", output.path],
            duration: info.duration) { ctx.progress($0) }
        return nil
    }

    static func toGIF(_ input: URL, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        let maxSeconds = 60.0
        let output = ctx.output(for: input, suffix: nil, ext: "gif")
        let filter = "fps=20,scale='min(720,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=256:stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle"
        var args = ["-i", input.path]
        if info.duration > maxSeconds { args += ["-t", "\(Int(maxSeconds))"] }
        try await ff.run(args + ["-filter_complex", filter, "-loop", "0", output.path],
                         duration: min(info.duration, maxSeconds)) { ctx.progress($0) }
        return info.duration > maxSeconds ? "First \(Int(maxSeconds)) seconds" : nil
    }

    static func extractAudio(_ input: URL, format: AudioFormat, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.hasAudio else { throw ConversionError.failed("\(input.lastPathComponent) has no audio track") }
        let output = ctx.output(for: input, suffix: nil, ext: format.fileExtension)
        try await ff.run(["-i", input.path, "-map", "0:a:0", "-vn"] + audioArgs(format, sourceCodec: info.audioCodec, bits: info.audioBits, ff: ff) + [output.path],
                         duration: info.duration) { ctx.progress($0) }
        return nil
    }

    static func mute(_ input: URL, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        let output = ctx.output(for: input, suffix: "muted", ext: input.pathExtension)
        try await ff.run(["-i", input.path, "-map", "0:v", "-c", "copy", "-an", output.path], duration: info.duration) { ctx.progress($0) }
        return "Audio removed without re-encoding"
    }

    static func poster(_ input: URL, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        let output = ctx.output(for: input, suffix: "poster", ext: "jpg")
        let time = String(format: "%.2f", info.duration * 0.33)
        try await ff.run(["-ss", time, "-i", input.path, "-frames:v", "1", "-q:v", "2", "-update", "1", output.path], duration: nil) { _ in }
        return "Frame at \(time)s"
    }

    /// Turns the video 90° clockwise. MP4 and MOV files only get a new display
    /// rotation (instant, no re-encode); other containers are re-encoded.
    static func rotateVideo(_ input: URL, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        let ext = input.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) {
            var angle = (info.rotation - 90) % 360
            if angle <= -180 { angle += 360 }
            let output = ctx.output(for: input, suffix: "rotated", ext: ext)
            try await ff.run(["-display_rotation:v:0", "\(angle)", "-i", input.path, "-map", "0", "-c", "copy", output.path],
                             duration: info.duration) { ctx.progress($0) }
            return "Rotated without re-encoding"
        }
        let output = ctx.output(for: input, suffix: "rotated", ext: "mp4")
        let codec: VideoCodec = info.videoCodec == "hevc" ? .hevc : .h264
        try await ff.run(["-i", input.path, "-map", "0:v:0", "-map", "0:a?", "-vf", "transpose=1"]
            + videoArgs(codec, ff: ff, tenBit: info.tenBit) + audioArgsForMP4(info, ff: ff) + ["-movflags", "+faststart", output.path],
            duration: info.duration) { ctx.progress($0) }
        return nil
    }

    // MARK: Audio

    static func convertAudio(_ input: URL, to format: AudioFormat, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.hasAudio else { throw ConversionError.cannotRead(input) }
        let output = ctx.output(for: input, suffix: nil, ext: format.fileExtension)
        try await ff.run(["-i", input.path, "-map", "0:a:0", "-vn", "-map_metadata", "0"]
            + audioArgs(format, sourceCodec: info.audioCodec, bits: info.audioBits, ff: ff) + [output.path],
            duration: info.duration) { ctx.progress($0) }
        return nil
    }

    /// Two-pass EBU R128 loudness normalization to -16 LUFS (the podcast and streaming norm).
    static func normalize(_ input: URL, ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        let info = try await ff.probe(input)
        guard info.hasAudio else { throw ConversionError.cannotRead(input) }
        let target = "I=-16:TP=-1.5:LRA=11"
        let analysis = try await ff.run(["-loglevel", "info", "-i", input.path, "-map", "0:a:0",
                                         "-af", "loudnorm=\(target):print_format=json", "-f", "null", "-"],
                                        duration: info.duration) { ctx.progress($0 * 0.5) }
        guard let start = analysis.lastIndex(of: "{"), let end = analysis.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(analysis[start...end].utf8)) as? [String: String],
              let i = json["input_i"], let tp = json["input_tp"], let lra = json["input_lra"],
              let thresh = json["input_thresh"], let offset = json["target_offset"]
        else { throw ConversionError.failed("Loudness analysis failed") }

        let format = AudioFormat(fileExtension: input.pathExtension) ?? .m4a
        let output = ctx.output(for: input, suffix: "normalized", ext: format.fileExtension)
        let filter = "loudnorm=\(target):measured_I=\(i):measured_TP=\(tp):measured_LRA=\(lra):measured_thresh=\(thresh):offset=\(offset):linear=true"
        // loudnorm resamples to 192 kHz internally; go back to the source rate.
        let rate = info.sampleRate > 0 ? info.sampleRate : 48000
        try await ff.run(["-i", input.path, "-map", "0:a:0", "-vn", "-af", filter, "-ar", "\(rate)"]
            + audioArgs(format, sourceCodec: nil, bits: info.audioBits, ff: ff) + [output.path],
            duration: info.duration) { ctx.progress(0.5 + $0 * 0.5) }
        return "From \(i) LUFS to -16 LUFS"
    }

    static func join(_ inputs: [URL], ctx: JobContext) async throws -> String? {
        let ff = try ctx.ffmpeg()
        var total = 0.0, bits = 0
        for input in inputs {
            let info = try await ff.probe(input)
            total += info.duration
            bits = max(bits, info.audioBits)
        }
        let format = AudioFormat(fileExtension: inputs[0].pathExtension) ?? .m4a
        let output = ctx.output(for: inputs[0], suffix: "joined", ext: format.fileExtension)
        var args: [String] = []
        var filter = ""
        for (index, input) in inputs.enumerated() {
            args += ["-i", input.path]
            filter += "[\(index):a:0]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo[a\(index)];"
        }
        filter += inputs.indices.map { "[a\($0)]" }.joined() + "concat=n=\(inputs.count):v=0:a=1[out]"
        try await ff.run(args + ["-filter_complex", filter, "-map", "[out]"] + audioArgs(format, sourceCodec: nil, bits: bits, ff: ff) + [output.path],
                         duration: total) { ctx.progress($0) }
        return "\(inputs.count) files, \(Int(total.rounded())) seconds"
    }

    // MARK: Encoder choices

    static func videoArgs(_ codec: VideoCodec, ff: FFmpeg, tenBit: Bool = false) -> [String] {
        if codec == .hevc, tenBit {
            return ff.has("hevc_videotoolbox")
                ? ["-c:v", "hevc_videotoolbox", "-q:v", "62", "-profile:v", "main10", "-pix_fmt", "p010le", "-tag:v", "hvc1"]
                : ["-c:v", "libx265", "-preset", "slow", "-crf", "22", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1"]
        }
        return switch codec {
        case .h264:
            ff.has("h264_videotoolbox")
                ? ["-c:v", "h264_videotoolbox", "-q:v", "68", "-pix_fmt", "yuv420p"]
                : ["-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p"]
        case .hevc:
            ff.has("hevc_videotoolbox")
                ? ["-c:v", "hevc_videotoolbox", "-q:v", "62", "-tag:v", "hvc1"]
                : ["-c:v", "libx265", "-preset", "slow", "-crf", "22", "-tag:v", "hvc1"]
        }
    }

    static func bitrateVideoArgs(_ bitrate: Int, ff: FFmpeg) -> [String] {
        let rate = ["-b:v", "\(bitrate)", "-maxrate", "\(bitrate * 3 / 2)", "-bufsize", "\(bitrate * 2)"]
        return ff.has("h264_videotoolbox")
            ? ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p"] + rate
            : ["-c:v", "libx264", "-preset", "medium", "-pix_fmt", "yuv420p"] + rate
    }

    static func audioArgsForMP4(_ info: MediaInfo, ff: FFmpeg) -> [String] {
        guard info.hasAudio else { return ["-an"] }
        if info.audioCodec == "aac" { return ["-c:a", "copy"] }
        return ["-c:a", ff.has("aac_at") ? "aac_at" : "aac", "-b:a", "192k"]
    }

    /// Copies the stream when it is already in the target codec; keeps 24-bit
    /// depth for lossless targets when the source has it.
    static func audioArgs(_ format: AudioFormat, sourceCodec: String?, bits: Int = 0, ff: FFmpeg) -> [String] {
        let deep = bits > 16
        return switch format {
        case .mp3:
            sourceCodec == "mp3" ? ["-c:a", "copy"] : ["-c:a", ff.has("libmp3lame") ? "libmp3lame" : "mp3", "-q:a", "0"]
        case .m4a:
            ["aac", "alac"].contains(sourceCodec ?? "") ? ["-c:a", "copy"] : ["-c:a", ff.has("aac_at") ? "aac_at" : "aac", "-b:a", "256k"]
        case .wav:
            ["-c:a", deep ? "pcm_s24le" : "pcm_s16le"]
        case .aiff:
            ["-c:a", deep ? "pcm_s24be" : "pcm_s16be"]
        case .flac:
            sourceCodec == "flac" ? ["-c:a", "copy"]
                : ["-c:a", "flac", "-compression_level", "8"] + (deep ? ["-sample_fmt", "s32"] : [])
        case .opus:
            sourceCodec == "opus" ? ["-c:a", "copy"] : ["-c:a", ff.has("libopus") ? "libopus" : "opus", "-b:a", "160k"]
        }
    }

    private static func targetHeight(for videoBitrate: Double, source: Int) -> Int {
        let ladder: [(minBitrate: Double, height: Int)] = [(14_000_000, 2160), (8_000_000, 1440), (4_000_000, 1080), (1_800_000, 720), (800_000, 540), (400_000, 360), (0, 240)]
        let height = ladder.first { videoBitrate >= $0.minBitrate }?.height ?? 240
        return source > 0 ? min(source, height) : height
    }

    private static func hardwareNote(_ codec: VideoCodec, ff: FFmpeg) -> String? {
        ff.has(codec == .h264 ? "h264_videotoolbox" : "hevc_videotoolbox") ? "Hardware encoded" : nil
    }
}
