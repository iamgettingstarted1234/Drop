// Video and audio. Most of these use a fake ffmpeg, so they run on machines
// without it. The ones that need the real thing skip themselves and say why.

import Foundation
import Testing
@testable import DropCore

// MARK: - Test doubles

/// Seeded generator so every property run is reproducible.
fileprivate struct MediaRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Stand-in ffmpeg/ffprobe: ffprobe prints `<input>.json` (or a default), ffmpeg
/// records its arguments, creates the output file and prints progress.
fileprivate final class FakeMediaTools: @unchecked Sendable {
    let dir: URL
    let out: URL
    let capabilities: Capabilities

    static let defaultProbe = #"{"format":{"duration":"4.0"},"streams":[{"codec_type":"video","codec_name":"h264","width":1280,"height":720,"pix_fmt":"yuv420p"},{"codec_type":"audio","codec_name":"aac"}]}"#

    init(encoders: Set<String> = []) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-fake-\(UUID().uuidString)")
        out = dir.appendingPathComponent("out")
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let probe = bin.appendingPathComponent("ffprobe")
        let ffmpeg = bin.appendingPathComponent("ffmpeg")
        try """
        #!/bin/sh
        for last; do :; done
        if [ -f "$last.json" ]; then cat "$last.json"; else cat <<'EOF2'
        \(Self.defaultProbe)
        EOF2
        fi
        """.replacingOccurrences(of: "\n        ", with: "\n").write(to: probe, atomically: true, encoding: .utf8)
        try #"""
        #!/bin/bash
        D="$(cd "$(dirname "$0")/.." && pwd)"
        out="${@: -1}"
        echo "S $$" >> "$D/events"
        echo "$*" >> "$D/args"
        n=$(wc -l < "$D/args" | tr -d ' ')
        SP=""
        trap 'kill $SP 2>/dev/null; echo "K $$" >> "$D/events"; exit 143' TERM
        case "$*" in *failme*) echo "first line" >&2; echo "decoder exploded on $(basename "$out")" >&2; echo "E $$" >> "$D/events"; exit 1;; esac
        : > "$out"
        nap=$(cat "$D/nap" 2>/dev/null || echo 0)
        for i in 1 2 3 4; do
          echo "out_time_us=$((i*1000000))"
          if [ "$nap" != 0 ]; then sleep "$nap" & SP=$!; wait $SP; fi
        done
        if [ -f "$D/outsize.$n" ]; then size=$(cat "$D/outsize.$n"); else size=$(cat "$D/outsize" 2>/dev/null || echo 10); fi
        head -c "$size" /dev/zero > "$out"
        echo "E $$" >> "$D/events"
        """#.write(to: ffmpeg, atomically: true, encoding: .utf8)
        for url in [probe, ffmpeg] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        capabilities = Capabilities(ffmpeg: FFmpeg(ffmpeg: ffmpeg, ffprobe: probe, encoders: encoders),
                                    sevenZip: nil, cwebp: nil, writableImageTypes: [])
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    /// Creates an input file (sparse, `bytes` long) whose probe result is `json`.
    func input(_ name: String, bytes: Int64 = 1000, probe json: String? = nil) throws -> URL {
        let url = dir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        if let json { try json.write(toFile: url.path + ".json", atomically: true, encoding: .utf8) }
        return url
    }

    func setOutputSize(_ bytes: Int, attempt: Int? = nil) throws {
        try "\(bytes)".write(to: dir.appendingPathComponent(attempt.map { "outsize.\($0)" } ?? "outsize"), atomically: true, encoding: .utf8)
    }

    /// One entry per ffmpeg invocation.
    var invocations: [[String]] {
        ((try? String(contentsOf: dir.appendingPathComponent("args"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
    }

    func context(progress: @escaping @Sendable (Double) -> Void = { _ in }) -> JobContext {
        JobContext(options: ConversionOptions(outputDirectory: out), capabilities: capabilities, progress: progress)
    }

    var ff: FFmpeg { capabilities.ffmpeg! }
}

fileprivate func probeJSON(duration: String? = "4.0", video: String? = nil, audio: String? = nil) -> String {
    var streams: [String] = []
    if let video { streams.append(video) }
    if let audio { streams.append(audio) }
    let format = duration.map { #""format":{"duration":"\#($0)"},"# } ?? ""
    return "{\(format)\"streams\":[\(streams.joined(separator: ","))]}"
}

fileprivate func videoStream(width: Int = 1920, height: Int = 1080, pix: String = "yuv420p", codec: String = "h264", extra: String = "") -> String {
    #"{"codec_type":"video","codec_name":"\#(codec)","width":\#(width),"height":\#(height),"pix_fmt":"\#(pix)"\#(extra)}"#
}

fileprivate func audioStream(codec: String = "aac", extra: String = "") -> String {
    #"{"codec_type":"audio","codec_name":"\#(codec)"\#(extra)}"#
}

// MARK: - ffprobe parsing

@Suite("FFmpeg probe parsing")
struct MediaProbeParsingTests {
    func probe(_ json: String) async throws -> MediaInfo {
        let tools = try FakeMediaTools()
        return try await tools.ff.probe(try tools.input("clip.mp4", probe: json))
    }

    @Test func eightBitVideoAndAudio() async throws {
        let info = try await probe(probeJSON(duration: "12.5",
            video: videoStream(width: 1920, height: 1080),
            audio: audioStream(codec: "flac", extra: #","bits_per_raw_sample":"24","sample_rate":"96000""#)))
        #expect(info.duration == 12.5)
        #expect(info.hasVideo && info.hasAudio)
        #expect(info.width == 1920 && info.height == 1080)
        #expect(info.videoCodec == "h264" && info.audioCodec == "flac")
        #expect(!info.tenBit)
        #expect(info.rotation == 0)
        #expect(info.audioBits == 24)
        #expect(info.sampleRate == 96000)
    }

    @Test(arguments: [("yuv420p10le", true), ("yuv420p12le", true), ("p010le", true), ("yuv444p10le", true),
                      ("yuv420p", false), ("yuvj420p", false), ("", false)])
    func bitDepthFromPixelFormat(pix: String, tenBit: Bool) async throws {
        let info = try await probe(probeJSON(video: videoStream(pix: pix, codec: "hevc")))
        #expect(info.tenBit == tenBit, "pix_fmt \(pix)")
    }

    @Test(arguments: ["yuv410p", "nv12"])
    func eightBitFormatsWithDigitsAreEightBit(pix: String) async throws {
        let info = try await probe(probeJSON(video: videoStream(pix: pix)))
        #expect(!info.tenBit)
    }

    @Test func missingPixelFormatIsEightBit() async throws {
        let info = try await probe(probeJSON(video: #"{"codec_type":"video","codec_name":"h264","width":10,"height":20}"#))
        #expect(!info.tenBit)
        #expect(info.width == 10 && info.height == 20)
    }

    @Test func sideDataRotationIsCounterClockwiseAndSwapsDimensions() async throws {
        let info = try await probe(probeJSON(video: videoStream(width: 1920, height: 1080,
            extra: #","side_data_list":[{"side_data_type":"Display Matrix","rotation":-90}]"#)))
        #expect(info.rotation == -90)
        #expect(info.width == 1080 && info.height == 1920)
    }

    @Test(arguments: [(90, true), (-90, true), (270, true), (180, false), (-180, false), (0, false)])
    func sideDataRotationSwapsOnlyQuarterTurns(rotation: Int, swaps: Bool) async throws {
        let info = try await probe(probeJSON(video: videoStream(width: 640, height: 360,
            extra: #","side_data_list":[{"rotation":\#(rotation)}]"#)))
        #expect(info.rotation == rotation)
        #expect((info.width, info.height) == (swaps ? (360, 640) : (640, 360)))
    }

    @Test func fractionalSideDataRotationRounds() async throws {
        let info = try await probe(probeJSON(video: videoStream(
            extra: #","side_data_list":[{"rotation":-89.6}]"#)))
        #expect(info.rotation == -90)
    }

    @Test func sideDataWithoutRotationIsSkipped() async throws {
        let info = try await probe(probeJSON(video: videoStream(
            extra: #","side_data_list":[{"side_data_type":"Mastering display metadata"},{"rotation":90}]"#)))
        #expect(info.rotation == 90)
    }

    @Test(arguments: [("90", -90), ("270", -270), ("180", -180), ("0", 0)])
    func legacyRotateTagIsClockwiseSoItIsNegated(tag: String, expected: Int) async throws {
        let info = try await probe(probeJSON(video: videoStream(width: 1920, height: 1080,
            extra: #","tags":{"rotate":"\#(tag)"}"#)))
        #expect(info.rotation == expected)
        let quarter = expected % 180 != 0
        #expect((info.width, info.height) == (quarter ? (1080, 1920) : (1920, 1080)))
    }

    @Test func sideDataWinsOverLegacyTag() async throws {
        let info = try await probe(probeJSON(video: videoStream(
            extra: #","tags":{"rotate":"90"},"side_data_list":[{"rotation":180}]"#)))
        #expect(info.rotation == 180)
    }

    @Test func unparseableRotateTagIsIgnored() async throws {
        let info = try await probe(probeJSON(video: videoStream(extra: #","tags":{"rotate":"sideways"}"#)))
        #expect(info.rotation == 0)
    }

    @Test func audioBitsTakeTheLargerOfRawAndContainerValue() async throws {
        var info = try await probe(probeJSON(audio: audioStream(codec: "pcm_s24le", extra: #","bits_per_sample":24,"bits_per_raw_sample":"0","sample_rate":"44100""#)))
        #expect(info.audioBits == 24 && info.sampleRate == 44100)
        info = try await probe(probeJSON(audio: audioStream(codec: "flac", extra: #","bits_per_sample":0,"bits_per_raw_sample":"16""#)))
        #expect(info.audioBits == 16)
        info = try await probe(probeJSON(audio: audioStream(codec: "mp3")))
        #expect(info.audioBits == 0 && info.sampleRate == 0)
    }

    @Test func audioOnlyFile() async throws {
        let info = try await probe(probeJSON(duration: "30", audio: audioStream(codec: "mp3")))
        #expect(!info.hasVideo && info.hasAudio)
        #expect(info.width == 0 && info.height == 0 && info.videoCodec == nil)
    }

    @Test func videoOnlyFile() async throws {
        let info = try await probe(probeJSON(video: videoStream()))
        #expect(info.hasVideo && !info.hasAudio && info.audioCodec == nil)
    }

    @Test func coverArtIsNotVideo() async throws {
        let cover = videoStream(codec: "mjpeg", extra: #","disposition":{"attached_pic":1}"#)
        let info = try await probe(probeJSON(video: cover, audio: audioStream(codec: "mp3")))
        #expect(!info.hasVideo)
        #expect(info.hasAudio)
    }

    @Test func coverArtBeforeRealVideoPicksTheVideo() async throws {
        let json = #"{"format":{"duration":"2"},"streams":[{"codec_type":"video","codec_name":"mjpeg","width":5,"height":5,"disposition":{"attached_pic":1}},{"codec_type":"video","codec_name":"hevc","width":640,"height":480,"disposition":{"attached_pic":0}}]}"#
        let info = try await probe(json)
        #expect(info.videoCodec == "hevc" && info.width == 640)
    }

    @Test func noStreamsAndNoFormat() async throws {
        let info = try await probe("{}")
        #expect(!info.hasVideo && !info.hasAudio)
        #expect(info.duration == 0)
    }

    @Test func missingOrNonNumericDurationIsZero() async throws {
        #expect(try await probe(probeJSON(duration: nil, video: videoStream())).duration == 0)
        #expect(try await probe(probeJSON(duration: "N/A", video: videoStream())).duration == 0)
    }

    @Test(arguments: ["", "not json", "{", "[1,2,3]", "null", "\"text\"", "<html>", "{\"streams\": 5}\u{0}"])
    func garbageOutputIsCannotRead(garbage: String) async throws {
        let tools = try FakeMediaTools()
        let url = try tools.input("clip.mp4", probe: garbage)
        do {
            let info = try await tools.ff.probe(url)
            // Valid-but-wrong shapes ("{\"streams\": 5}") must at least not invent streams.
            #expect(!info.hasVideo && !info.hasAudio, "garbage \(garbage.debugDescription) produced \(info)")
        } catch let error as ConversionError {
            #expect(error == .cannotRead(url))
        }
    }

    @Test func nonZeroExitIsCannotRead() async throws {
        let tools = try FakeMediaTools()
        let failing = tools.dir.appendingPathComponent("bin/ffprobe")
        try "#!/bin/sh\necho 'Invalid data' >&2\nexit 1\n".write(to: failing, atomically: true, encoding: .utf8)
        let url = try tools.input("broken.mp4")
        await #expect(throws: ConversionError.cannotRead(url)) { try await tools.ff.probe(url) }
    }

    @Test func missingFFprobeIsReported() async throws {
        let tools = try FakeMediaTools()
        let ff = FFmpeg(ffmpeg: tools.ff.ffmpeg, ffprobe: nil, encoders: [])
        await #expect(throws: ConversionError.toolMissing("ffprobe")) { try await ff.probe(try tools.input("a.mp4")) }
        #expect(ConversionError.toolMissing("ffprobe").localizedDescription.contains("brew install ffmpeg"))
    }

    @Test func runReportsLastStderrLinesOnFailure() async throws {
        let tools = try FakeMediaTools()
        let url = try tools.input("failme.mp4")
        do {
            try await tools.ff.run(["-i", url.path, tools.out.appendingPathComponent("x.mp4").path], duration: 4) { _ in }
            Issue.record("expected failure")
        } catch let error as ConversionError {
            #expect(error == .failed("first line decoder exploded on x.mp4"))
        }
    }

    @Test func runProgressIsFractionOfDurationAndClamped() async throws {
        let tools = try FakeMediaTools()
        let seen = MediaLocked<[Double]>([])
        try await tools.ff.run(["-i", "x", tools.out.appendingPathComponent("y.mp4").path], duration: 2) { v in seen.mutate { $0.append(v) } }
        #expect(seen.value == [0.5, 1, 1, 1])
        let none = MediaLocked<[Double]>([])
        try await tools.ff.run(["-i", "x", tools.out.appendingPathComponent("z.mp4").path], duration: nil) { v in none.mutate { $0.append(v) } }
        #expect(none.value.isEmpty)
    }
}

fileprivate final class MediaLocked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func mutate(_ body: (inout T) -> Void) { lock.lock(); body(&stored); lock.unlock() }
}

// MARK: - Pure encoder decisions

@Suite("Media encoder decisions")
struct MediaEncoderDecisionTests {
    static let allEncoders: Set<String> = ["libmp3lame", "aac_at", "libopus", "h264_videotoolbox", "hevc_videotoolbox", "libx265"]
    static let codecs: [String?] = ["mp3", "aac", "alac", "flac", "opus", "vorbis", "pcm_s16le", "pcm_s24le", "wmav2", nil]

    func ff(_ encoders: Set<String>) -> FFmpeg {
        FFmpeg(ffmpeg: URL(fileURLWithPath: "/nonexistent"), ffprobe: nil, encoders: encoders)
    }

    /// Invariant: a stream is copied exactly when the source is already in the target codec.
    @Test func audioCopyOnlyWhenSourceMatchesTarget() {
        let copyable: [AudioFormat: Set<String>] = [.mp3: ["mp3"], .m4a: ["aac", "alac"], .flac: ["flac"], .opus: ["opus"], .wav: [], .aiff: []]
        for encoders in [Set<String>(), Self.allEncoders] {
            for format in AudioFormat.allCases {
                for codec in Self.codecs {
                    for bits in [0, 8, 16, 24, 32] {
                        let args = MediaEngine.audioArgs(format, sourceCodec: codec, bits: bits, ff: ff(encoders))
                        let copies = args == ["-c:a", "copy"]
                        let expected = codec.map { copyable[format]!.contains($0) } ?? false
                        #expect(copies == expected, "\(format) from \(codec ?? "nil") bits \(bits): \(args)")
                        #expect(args.first == "-c:a" && args.count >= 2)
                    }
                }
            }
        }
    }

    @Test func deepSourcesKeep24BitInLosslessTargets() {
        let f = ff([])
        #expect(MediaEngine.audioArgs(.wav, sourceCodec: "flac", bits: 24, ff: f) == ["-c:a", "pcm_s24le"])
        #expect(MediaEngine.audioArgs(.wav, sourceCodec: "flac", bits: 16, ff: f) == ["-c:a", "pcm_s16le"])
        #expect(MediaEngine.audioArgs(.wav, sourceCodec: "mp3", bits: 0, ff: f) == ["-c:a", "pcm_s16le"])
        #expect(MediaEngine.audioArgs(.aiff, sourceCodec: "pcm_s24le", bits: 24, ff: f) == ["-c:a", "pcm_s24be"])
        #expect(MediaEngine.audioArgs(.aiff, sourceCodec: nil, bits: 16, ff: f) == ["-c:a", "pcm_s16be"])
        let deepFlac = MediaEngine.audioArgs(.flac, sourceCodec: "pcm_s24le", bits: 24, ff: f)
        #expect(deepFlac.contains("-sample_fmt") && deepFlac.contains("s32"))
        let shallowFlac = MediaEngine.audioArgs(.flac, sourceCodec: "pcm_s16le", bits: 16, ff: f)
        #expect(!shallowFlac.contains("-sample_fmt"))
    }

    @Test func encoderChoiceFallsBackWhenLibrariesAreMissing() {
        #expect(MediaEngine.audioArgs(.mp3, sourceCodec: "aac", ff: ff([])).contains("mp3"))
        #expect(MediaEngine.audioArgs(.mp3, sourceCodec: "aac", ff: ff(["libmp3lame"])).contains("libmp3lame"))
        #expect(MediaEngine.audioArgs(.m4a, sourceCodec: "mp3", ff: ff([])).contains("aac"))
        #expect(MediaEngine.audioArgs(.m4a, sourceCodec: "mp3", ff: ff(["aac_at"])).contains("aac_at"))
        #expect(MediaEngine.audioArgs(.opus, sourceCodec: "mp3", ff: ff([])).contains("opus"))
        #expect(MediaEngine.audioArgs(.opus, sourceCodec: "mp3", ff: ff(["libopus"])).contains("libopus"))
    }

    @Test func mp4AudioKeepsAACAndReencodesTheRest() {
        var info = MediaInfo(duration: 1, hasVideo: true, hasAudio: true, width: 1, height: 1, videoCodec: "h264", audioCodec: "aac")
        #expect(MediaEngine.audioArgsForMP4(info, ff: ff([])) == ["-c:a", "copy"])
        info.audioCodec = "opus"
        #expect(MediaEngine.audioArgsForMP4(info, ff: ff([])) == ["-c:a", "aac", "-b:a", "192k"])
        #expect(MediaEngine.audioArgsForMP4(info, ff: ff(["aac_at"])).contains("aac_at"))
        info.hasAudio = false
        #expect(MediaEngine.audioArgsForMP4(info, ff: ff([])) == ["-an"])
    }

    @Test(arguments: [Set<String>(), MediaEncoderDecisionTests.allEncoders, ["hevc_videotoolbox"], ["libx265"]])
    func tenBitHEVCStaysMain10(encoders: Set<String>) {
        let args = MediaEngine.videoArgs(.hevc, ff: ff(encoders), tenBit: true)
        let pix = args.firstIndex(of: "-pix_fmt").map { args[$0 + 1] }
        #expect(pix == "p010le" || pix == "yuv420p10le", "\(args)")
        #expect(args.contains("hvc1"))
        if encoders.contains("hevc_videotoolbox") {
            #expect(args.contains("main10"))
        } else {
            #expect(args.contains("libx265"))
        }
    }

    @Test func eightBitArgsNeverPromiseTenBit() {
        for encoders in [Set<String>(), Self.allEncoders] {
            for codec in [VideoCodec.h264, .hevc] {
                let args = MediaEngine.videoArgs(codec, ff: ff(encoders))
                #expect(!args.contains("main10") && !args.contains("p010le") && !args.contains("yuv420p10le"), "\(args)")
            }
            #expect(!MediaEngine.videoArgs(.h264, ff: ff(encoders), tenBit: true).contains("main10"),
                    "H.264 has no 10-bit hardware path here, tenBit must not leak into it")
        }
        #expect(MediaEngine.videoArgs(.hevc, ff: ff([])).contains("hvc1"))
    }
}

// MARK: - Seeded properties over the real pipeline code with fake tools

@Suite("Media pipeline properties")
struct MediaPipelinePropertyTests {
    static let sourceHeights = [144, 240, 360, 480, 540, 720, 1080, 1440, 2160, 4320]

    struct Case: Sendable {
        let seed: UInt64, index: Int
        let duration: Double, target: Int, height: Int, hasAudio: Bool
        var label: String { "seed \(seed) #\(index): duration \(duration)s target \(target)B height \(height) audio \(hasAudio)" }
    }

    static func cases(seed: UInt64, count: Int) -> [Case] {
        var rng = MediaRNG(seed: seed)
        func logUniform(_ lo: Double, _ hi: Double) -> Double { exp(Double.random(in: log(lo)...log(hi), using: &rng)) }
        var result: [Case] = []
        // Edge cases on purpose: tiny target for a long video, huge target, around the unreachable boundary.
        let edges: [(Double, Int)] = [(3600, 20_000), (7200, 20_000), (0.5, 20_000), (1, 2_000_000_000), (60, 100_000), (100, 50_000), (10, 52_000)]
        for (i, e) in edges.enumerated() {
            result.append(Case(seed: seed, index: i, duration: e.0, target: e.1, height: 1080, hasAudio: i % 2 == 0))
        }
        while result.count < count {
            result.append(Case(seed: seed, index: result.count, duration: logUniform(0.5, 7200),
                               target: Int(logUniform(20_000, 2_000_000_000)),
                               height: sourceHeights.randomElement(using: &rng)!, hasAudio: Bool.random(using: &rng)))
        }
        return result
    }

    static func number(after flag: String, in args: [String]) -> Double? {
        args.firstIndex(of: flag).flatMap { Double(args[$0 + 1]) }
    }

    /// Runs one shrink and checks the invariants. Returns nil when it passes.
    static func check(_ c: Case) async -> String? {
        do {
            let tools = try FakeMediaTools()
            let json = probeJSON(duration: "\(c.duration)", video: videoStream(width: c.height * 16 / 9, height: c.height),
                                 audio: c.hasAudio ? audioStream() : nil)
            let input = try tools.input("in.mp4", bytes: Int64(c.target) + 1000, probe: json)
            let ctx = tools.context()
            defer { ctx.rollback() }
            let rate = Double(c.target) * 8 / c.duration   // bits per second the target allows
            do {
                let note = try await MediaEngine.shrinkVideo(input, under: c.target, ctx: ctx)
                guard let args = tools.invocations.first else { return "\(c.label): no ffmpeg call" }
                guard let video = number(after: "-b:v", in: args) else { return "\(c.label): no video bitrate" }
                let audio = number(after: "-b:a", in: args) ?? 0
                if c.hasAudio != (number(after: "-b:a", in: args) != nil) { return "\(c.label): audio flag mismatch \(args)" }
                if video <= 0 { return "\(c.label): non-positive video bitrate" }
                let bytes = (video + audio) * c.duration / 8
                if bytes > Double(c.target) * 0.98 { return "\(c.label): planned \(Int(bytes)) bytes, no headroom" }
                let digits = note?.prefix { $0.isNumber } ?? ""
                guard let reported = Int(digits) else { return "\(c.label): bad note \(note ?? "nil")" }
                if reported > c.height { return "\(c.label): upscaled to \(reported)p" }
                if let vf = args.firstIndex(of: "-vf") {
                    let scale = args[vf + 1]
                    guard let h = Int(scale.dropFirst("scale=-2:".count).prefix { $0.isNumber }), h == reported, h < c.height
                    else { return "\(c.label): bad scale \(scale)" }
                } else if reported != c.height {
                    return "\(c.label): no scaling but reported \(reported)p" 
                }
                if rate < 40_000 { return "\(c.label): should have been rejected as too small" }
            } catch let error as ConversionError {
                guard case .targetUnreachable(let message) = error else { return "\(c.label): unexpected \(error)" }
                if !message.contains(ByteFormat.target(c.target)) { return "\(c.label): unfriendly message \(message)" }
                if tools.invocations.count > 0 && rate * 0.97 <= 168_000 { return nil } // retries exhausted is fine
                if rate * 0.97 > 168_000 + 1 { return "\(c.label): rejected although \(Int(rate)) bps is plenty" }
            }
            return nil
        } catch {
            return "\(c.label): harness error \(error)"
        }
    }

    @Test func shrinkNeverUpscalesAndAlwaysFitsOrExplains() async {
        let all = Self.cases(seed: 0xC0FFEE, count: 300)
        var failures: [String] = []
        for start in stride(from: 0, to: all.count, by: 10) {
            await withTaskGroup(of: String?.self) { group in
                for c in all[start..<min(start + 10, all.count)] { group.addTask { await Self.check(c) } }
                for await failure in group { if let failure { failures.append(failure) } }
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(5).joined(separator: "\n"))")
    }

    @Test func tooSmallTargetsGiveTheFriendlyError() async throws {
        for (duration, target) in [(3600.0, 20_000), (600, 30_000), (60, 40_000), (7200, 1_000_000)] {
            let tools = try FakeMediaTools()
            let input = try tools.input("in.mp4", bytes: Int64(target) + 5000, probe: probeJSON(duration: "\(duration)", video: videoStream()))
            let ctx = tools.context()
            defer { ctx.rollback() }
            do {
                _ = try await MediaEngine.shrinkVideo(input, under: target, ctx: ctx)
                Issue.record("\(target) bytes over \(duration)s should be unreachable")
            } catch ConversionError.targetUnreachable(let message) {
                #expect(message.contains(ByteFormat.target(target)) && message.contains("too small"), "\(message)")
                #expect(tools.invocations.isEmpty, "must fail before spawning ffmpeg")
            }
        }
    }

    @Test func plentyOfBitrateSucceedsInOneAttempt() async throws {
        let tools = try FakeMediaTools()
        let input = try tools.input("in.mp4", bytes: 50_000_000, probe: probeJSON(duration: "10", video: videoStream(height: 2160)))
        let ctx = tools.context()
        defer { ctx.rollback() }
        let note = try await MediaEngine.shrinkVideo(input, under: 5_000_000, ctx: ctx)
        #expect(tools.invocations.count == 1)
        #expect(note != nil)
    }

    @Test
    func oversizedResultRetriesWithLowerBitrate() async throws {
        let tools = try FakeMediaTools()
        let target = 1_000_000
        let input = try tools.input("in.mp4", bytes: 9_000_000, probe: probeJSON(duration: "10", video: videoStream(height: 1080)))
        try tools.setOutputSize(target * 2, attempt: 1)
        try tools.setOutputSize(target * 2, attempt: 2)
        try tools.setOutputSize(target / 2, attempt: 3)
        let ctx = tools.context()
        defer { ctx.rollback() }
        _ = try await MediaEngine.shrinkVideo(input, under: target, ctx: ctx)
        let rates = tools.invocations.compactMap { Self.number(after: "-b:v", in: $0) }
        #expect(rates.count == 3)
        #expect(zip(rates, rates.dropFirst()).allSatisfy { $0 > $1 }, "bitrate must fall on each retry: \(rates)")
    }

    @Test
    func fileSizeSeesRewrittenFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: 100).write(to: url)
        #expect(url.fileSize == 100)
        try Data(count: 10).write(to: url)
        #expect(url.fileSize == 10)
    }

    @Test func givesUpAfterFourAttempts() async throws {
        let tools = try FakeMediaTools()
        let input = try tools.input("in.mp4", bytes: 9_000_000, probe: probeJSON(duration: "10", video: videoStream()))
        try tools.setOutputSize(1_050_000)
        let ctx = tools.context()
        defer { ctx.rollback() }
        await #expect(throws: ConversionError.self) { try await MediaEngine.shrinkVideo(input, under: 1_000_000, ctx: ctx) }
        #expect(tools.invocations.count == 4)
    }

    @Test func alreadySmallEnoughIsInformational() async throws {
        let tools = try FakeMediaTools()
        let input = try tools.input("in.mp4", bytes: 500, probe: probeJSON(duration: "10", video: videoStream()))
        let ctx = tools.context()
        do {
            _ = try await MediaEngine.shrinkVideo(input, under: 1000, ctx: ctx)
            Issue.record("expected alreadyOptimal")
        } catch let error as ConversionError {
            #expect(error.isInformational)
        }
        #expect(tools.invocations.isEmpty)
    }

    @Test func zeroDurationCannotBeShrunk() async throws {
        let tools = try FakeMediaTools()
        let input = try tools.input("in.mp4", bytes: 5000, probe: probeJSON(duration: nil, video: videoStream()))
        await #expect(throws: ConversionError.cannotRead(input)) { try await MediaEngine.shrinkVideo(input, under: 1000, ctx: tools.context()) }
    }

    @Test func scaleNeverUpscalesOrWidensTheLadder() async throws {
        for source in [240, 480, 720, 721, 1080, 2160] {
            let tools = try FakeMediaTools()
            let input = try tools.input("in.mp4", probe: probeJSON(video: videoStream(width: source * 2, height: source)))
            let ctx = tools.context()
            defer { ctx.rollback() }
            do {
                _ = try await MediaEngine.scaleVideo(input, height: 720, ctx: ctx)
                #expect(source > 720, "\(source)p should not be scaled to 720p")
                #expect(tools.invocations[0].contains("scale=-2:720:flags=lanczos"))
            } catch let error as ConversionError {
                #expect(error.isInformational && source <= 720)
                #expect(tools.invocations.isEmpty)
            }
        }
    }

    @Test func tenBitSourcesScaleToMain10HEVC() async throws {
        for encoders: Set<String> in [[], ["hevc_videotoolbox"]] {
            let tools = try FakeMediaTools(encoders: encoders)
            let input = try tools.input("hdr.mov", probe: probeJSON(video: videoStream(pix: "yuv420p10le", codec: "hevc")))
            let ctx = tools.context()
            defer { ctx.rollback() }
            _ = try await MediaEngine.scaleVideo(input, height: 720, ctx: ctx)
            let args = tools.invocations[0].joined(separator: " ")
            #expect(args.contains("hvc1") && (args.contains("main10") || args.contains("yuv420p10le")), "\(args)")
            #expect(!args.contains("libx264") && !args.contains("h264_videotoolbox"))
        }
        let tools = try FakeMediaTools()
        let input = try tools.input("sdr.mp4", probe: probeJSON(video: videoStream()))
        let ctx = tools.context()
        defer { ctx.rollback() }
        _ = try await MediaEngine.scaleVideo(input, height: 720, ctx: ctx)
        #expect(tools.invocations[0].contains("libx264"))
    }

    @Test(arguments: ["mp4", "mov", "m4v", "MP4", "MOV"])
    func rotateIsLosslessForAppleContainers(ext: String) async throws {
        for rotation in [-270, -180, -90, 0, 90, 180, 270] {
            let tools = try FakeMediaTools()
            let side = #","side_data_list":[{"rotation":\#(rotation)}]"#
            let input = try tools.input("clip.\(ext)", probe: probeJSON(video: videoStream(extra: side)))
            let ctx = tools.context()
            defer { ctx.rollback() }
            let note = try await MediaEngine.rotateVideo(input, ctx: ctx)
            let args = tools.invocations[0]
            #expect(note == "Rotated without re-encoding")
            #expect(args.contains("copy") && !args.contains("-vf") && !args.contains("libx264"), "\(args)")
            let angle = try #require(Self.number(after: "-display_rotation:v:0", in: args))
            // Clockwise quarter turn is -90 in the counter-clockwise convention, normalised to (-180, 180].
            #expect(angle > -180 && angle <= 180, "rotation \(rotation) -> \(angle)")
            #expect(((Int(angle) - (rotation - 90)) % 360 + 360) % 360 == 0, "rotation \(rotation) -> \(angle)")
        }
    }

    @Test func otherContainersAreReencodedWithTranspose() async throws {
        for ext in ["mkv", "webm", "avi"] {
            let tools = try FakeMediaTools()
            let input = try tools.input("clip.\(ext)", probe: probeJSON(video: videoStream()))
            let ctx = tools.context()
            defer { ctx.rollback() }
            _ = try await MediaEngine.rotateVideo(input, ctx: ctx)
            let args = tools.invocations[0]
            #expect(args.contains("transpose=1") && !args.contains("-display_rotation:v:0"), "\(ext): \(args)")
        }
    }

    @Test func remuxRulesPickCopyOnlyForCompatibleStreams() async throws {
        let cases: [(video: String, audio: String?, copies: Bool)] = [
            ("h264", "aac", true), ("hevc", "mp3", true), ("h264", nil, true), ("hevc", "alac", true),
            ("vp9", "aac", false), ("h264", "opus", false), ("prores", "pcm_s16le", false),
        ]
        for c in cases {
            let tools = try FakeMediaTools()
            let input = try tools.input("in.mkv", probe: probeJSON(video: videoStream(codec: c.video), audio: c.audio.map { audioStream(codec: $0) }))
            let ctx = tools.context()
            defer { ctx.rollback() }
            let note = try await MediaEngine.convertVideo(input, to: .mp4, codec: nil, ctx: ctx)
            let args = tools.invocations[0]
            #expect(args.contains("-c") == c.copies, "\(c): \(args)")
            #expect((note?.hasPrefix("Remuxed") == true) == c.copies)
            if c.copies && c.video == "hevc" { #expect(args.contains("hvc1")) }
            #expect(args.contains("+faststart"))
        }
        // An explicit codec choice always re-encodes.
        let tools = try FakeMediaTools()
        let input = try tools.input("in.mp4", probe: probeJSON(video: videoStream(codec: "h264"), audio: audioStream()))
        let ctx = tools.context()
        defer { ctx.rollback() }
        _ = try await MediaEngine.convertVideo(input, to: .mp4, codec: .hevc, ctx: ctx)
        #expect(tools.invocations[0].contains("libx265"))
    }

    @Test func tracklessInputsAreRejectedBeforeEncoding() async throws {
        let tools = try FakeMediaTools()
        let audioOnly = try tools.input("song.mp3", probe: probeJSON(audio: audioStream(codec: "mp3")))
        let silent = try tools.input("silent.mp4", probe: probeJSON(video: videoStream()))
        let ctx = tools.context()
        defer { ctx.rollback() }
        await #expect(throws: ConversionError.self) { try await MediaEngine.convertVideo(audioOnly, to: .mp4, codec: nil, ctx: ctx) }
        await #expect(throws: ConversionError.self) { try await MediaEngine.extractAudio(silent, format: .mp3, ctx: ctx) }
        await #expect(throws: ConversionError.cannotRead(silent)) { try await MediaEngine.convertAudio(silent, to: .flac, ctx: ctx) }
        #expect(tools.invocations.isEmpty)
    }
}

// MARK: - End to end with a real ffmpeg (1 second clips)

@Suite("Media end to end", .enabled(if: hasFFmpeg))
struct MediaRealFFmpegTests {
    func clip(_ f: Fixtures, _ name: String = "clip.mp4", extra: [String] = []) async throws -> URL {
        let ff = Fixtures.capabilities.ffmpeg!
        let url = f.dir.appendingPathComponent(name)
        try await ff.run(["-f", "lavfi", "-i", "testsrc2=size=320x240:rate=15:duration=1",
                          "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=1",
                          "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest"] + extra + [url.path],
                         duration: nil) { _ in }
        return url
    }

    @Test func probeReadsARealFile() async throws {
        let f = try Fixtures()
        let info = try await Fixtures.capabilities.ffmpeg!.probe(try await clip(f))
        #expect(abs(info.duration - 1) < 0.2)
        #expect(info.hasVideo && info.hasAudio)
        #expect(info.width == 320 && info.height == 240)
        #expect(info.videoCodec == "h264" && info.audioCodec == "aac")
        #expect(info.sampleRate == 44100 && !info.tenBit && info.rotation == 0)
    }

    @Test func rotatingTwiceFollowsTheSignConvention() async throws {
        let f = try Fixtures()
        let ff = Fixtures.capabilities.ffmpeg!
        let once = try await f.run("video.rotate", [try await clip(f)]).outputs[0]
        var info = try await ff.probe(once)
        #expect(info.rotation == -90)
        #expect(info.width == 240 && info.height == 320)
        let named = f.dir.appendingPathComponent("again.mp4")
        try FileManager.default.moveItem(at: once, to: named)
        let twice = try await f.run("video.rotate", [named]).outputs[0]
        info = try await ff.probe(twice)
        #expect(abs(info.rotation) == 180)
        #expect(info.width == 320 && info.height == 240)
    }

    @Test func rotatingMKVReencodesToUprightMP4() async throws {
        let f = try Fixtures()
        let mkv = try await clip(f, "clip.mkv")
        let out = try await f.run("video.rotate", [mkv]).outputs[0]
        #expect(out.pathExtension == "mp4")
        let info = try await Fixtures.capabilities.ffmpeg!.probe(out)
        #expect(info.width == 240 && info.height == 320 && info.rotation == 0)
    }

    @Test func tenBitStaysTenBitThroughScale() async throws {
        let f = try Fixtures()
        let ff = Fixtures.capabilities.ffmpeg!
        guard ff.has("libx265") || ff.has("hevc_videotoolbox") else { return }
        let src = f.dir.appendingPathComponent("hdr.mp4")
        let encoder = ff.has("libx265") ? ["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le"]
                                        : ["-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le"]
        try await ff.run(["-f", "lavfi", "-i", "testsrc2=size=1280x960:rate=15:duration=1"] + encoder + ["-tag:v", "hvc1", src.path], duration: nil) { _ in }
        #expect(try await ff.probe(src).tenBit)
        let out = try await f.run("video.720p", [src])
        let info = try await ff.probe(out.outputs[0])
        #expect(info.tenBit && info.videoCodec == "hevc")
    }

    @Test
    func shrinkFitsAndNeverUpscales() async throws {
        let f = try Fixtures()
        let src = try await clip(f)
        let target = Int(src.fileSize) / 2
        let result = try await f.run("video.under-\(target)b", [src])
        #expect(result.outputBytes <= Int64(target))
        let info = try await Fixtures.capabilities.ffmpeg!.probe(result.outputs[0])
        #expect(info.height <= 240 && info.width <= 320)
    }

    @Test func impossibleTargetFailsWithFriendlyMessage() async throws {
        let f = try Fixtures()
        let src = try await clip(f)
        await #expect(throws: ConversionError.self) { try await f.run("video.under-3000b", [src]) }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.dir.path).filter { $0 != "clip.mp4" }
        #expect(leftovers.isEmpty, "\(leftovers)")
    }

    @Test func extractedAudioMatchesTargetCodecs() async throws {
        let f = try Fixtures()
        let ff = Fixtures.capabilities.ffmpeg!
        let src = try await clip(f)
        let m4a = try await f.run("video.m4a", [src]).outputs[0]
        #expect(try await ff.probe(m4a).audioCodec == "aac")
        let mp3 = try await f.run("video.mp3", [src]).outputs[0]
        let info = try await ff.probe(mp3)
        #expect(info.audioCodec == "mp3" && info.sampleRate == 44100)
    }
}
