// Finding ffmpeg and ffprobe, and reading a file's duration, size and streams.

import Foundation

public struct MediaInfo: Sendable {
    public var duration: Double
    public var hasVideo: Bool
    public var hasAudio: Bool
    public var width: Int
    public var height: Int
    public var videoCodec: String?
    public var audioCodec: String?
    /// 10-bit or higher video (HDR from iPhones, ProRes, etc.).
    public var tenBit: Bool = false
    /// Display rotation in degrees, counter-clockwise, as stored in the file.
    public var rotation: Int = 0
    /// Bit depth of lossless audio (0 when unknown or lossy).
    public var audioBits: Int = 0
    public var sampleRate: Int = 0
}

/// Thin wrapper around the ffmpeg and ffprobe binaries.
public struct FFmpeg: Sendable {
    public let ffmpeg: URL
    public let ffprobe: URL?
    public let encoders: Set<String>

    public static func locate() -> FFmpeg? {
        guard let ffmpeg = ToolLocator.find(["ffmpeg"], env: "DROP_FFMPEG") else { return nil }
        let sibling = ffmpeg.deletingLastPathComponent().appendingPathComponent("ffprobe")
        let ffprobe = FileManager.default.isExecutableFile(atPath: sibling.path)
            ? sibling : ToolLocator.find(["ffprobe"], env: "DROP_FFPROBE")
        var encoders = Set<String>()
        if let output = ProcessRunner.runSync(ffmpeg, ["-hide_banner", "-encoders"]) {
            for line in output.stdoutString.split(separator: "\n") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2, parts[0].count == 6 { encoders.insert(String(parts[1])) }
            }
        }
        return FFmpeg(ffmpeg: ffmpeg, ffprobe: ffprobe, encoders: encoders)
    }

    public func has(_ encoder: String) -> Bool { encoders.contains(encoder) }

    public func probe(_ url: URL) async throws -> MediaInfo {
        guard let ffprobe else { throw ConversionError.toolMissing("ffprobe") }
        let output = try await ProcessRunner.run(ffprobe, [
            "-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path,
        ])
        guard output.status == 0,
              let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any]
        else { throw ConversionError.cannotRead(url) }

        let format = json["format"] as? [String: Any] ?? [:]
        let streams = json["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" && (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int ?? 0) == 0 }
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" }
        var width = video?["width"] as? Int ?? 0
        var height = video?["height"] as? Int ?? 0
        let rotation = Self.rotation(of: video)
        if rotation % 180 != 0 { swap(&width, &height) }
        let pixelFormat = (video?["pix_fmt"] as? String) ?? ""
        let rawBits = Int(audio?["bits_per_raw_sample"] as? String ?? "") ?? 0
        let sampleBits = audio?["bits_per_sample"] as? Int ?? 0
        return MediaInfo(
            duration: Double(format["duration"] as? String ?? "") ?? 0,
            hasVideo: video != nil,
            hasAudio: audio != nil,
            width: width,
            height: height,
            videoCodec: video?["codec_name"] as? String,
            audioCodec: audio?["codec_name"] as? String,
            tenBit: Self.isDeep(pixelFormat),
            rotation: rotation,
            audioBits: max(rawBits, sampleBits),
            sampleRate: Int(audio?["sample_rate"] as? String ?? "") ?? 0
        )
    }

    /// Whether a pixel format holds more than 8 bits per sample. Deep formats
    /// end in a bit depth and byte order (yuv420p10le, p010le, gbrp12be) or are
    /// one of a few packed names; "yuv410p" and "nv12" are 8-bit.
    static func isDeep(_ pixelFormat: String) -> Bool {
        let f = pixelFormat.lowercased()
        return f.range(of: #"(1[0-6])(le|be)$"#, options: .regularExpression) != nil
            || ["v210", "x2rgb10", "x2bgr10", "y210", "y212", "y216"].contains { f.hasPrefix($0) }
    }

    private static func rotation(of stream: [String: Any]?) -> Int {
        guard let stream else { return 0 }
        if let sideData = stream["side_data_list"] as? [[String: Any]] {
            for item in sideData {
                if let r = item["rotation"] as? Int { return r }
                if let r = item["rotation"] as? Double { return Int(r.rounded()) }
            }
        }
        // The legacy tag is clockwise; side data is counter-clockwise.
        if let tags = stream["tags"] as? [String: Any], let r = Int(tags["rotate"] as? String ?? "") { return -r }
        return 0
    }

    /// Runs ffmpeg and reports progress from its `-progress` stream.
    /// Returns stderr so callers can parse filter output (loudnorm).
    @discardableResult
    public func run(_ arguments: [String], duration: Double?, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let args = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"] + arguments
        let total = duration ?? 0
        let output = try await ProcessRunner.run(ffmpeg, args) { line in
            guard total > 0, line.hasPrefix("out_time_us="),
                  let micros = Double(line.dropFirst("out_time_us=".count)) else { return }
            progress(min(max(micros / 1_000_000 / total, 0), 1))
        }
        guard output.status == 0 else {
            let message = output.stderrString
                .split(separator: "\n").suffix(3).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConversionError.failed(message.isEmpty ? "ffmpeg exited with status \(output.status)" : message)
        }
        return output.stderrString
    }
}
