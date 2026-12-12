import Foundation
import RingdropCore
import Testing
@testable import RingdropUI
@testable import RingdropCore

// Everything here runs off-screen. Conversions use a fake ffmpeg/ffprobe pair
// (shell scripts) so timing, sizes and failures are fully controlled.

private final class QueueFakeTools: @unchecked Sendable {
    let dir: URL
    let inputs: URL
    let out: URL
    let capabilities: Capabilities

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ringdrop-queue-\(UUID().uuidString)")
        let bin = dir.appendingPathComponent("bin")
        inputs = dir.appendingPathComponent("inputs")
        out = dir.appendingPathComponent("out")
        for d in [bin, inputs, out] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let probe = bin.appendingPathComponent("ffprobe")
        let ffmpeg = bin.appendingPathComponent("ffmpeg")
        try """
        #!/bin/sh
        for last; do :; done
        if [ -f "$last.json" ]; then cat "$last.json"; else cat <<'EOF2'
        {"format":{"duration":"4.0"},"streams":[{"codec_type":"video","codec_name":"h264","width":1280,"height":720,"pix_fmt":"yuv420p"},{"codec_type":"audio","codec_name":"aac"}]}
        EOF2
        fi
        """.replacingOccurrences(of: "\n        ", with: "\n").write(to: probe, atomically: true, encoding: .utf8)
        try #"""
        #!/bin/bash
        D="$(cd "$(dirname "$0")/.." && pwd)"
        out="${@: -1}"
        echo "S $$" >> "$D/events"
        SP=""
        trap 'kill $SP 2>/dev/null; echo "K $$" >> "$D/events"; exit 143' TERM
        case "$*" in *failme*) echo "first line" >&2; echo "decoder exploded on $(basename "$out")" >&2; echo "E $$" >> "$D/events"; exit 1;; esac
        : > "$out"
        nap=$(cat "$D/nap" 2>/dev/null || echo 0)
        for i in 1 2 3 4; do
          echo "out_time_us=$((i*1000000))"
          if [ "$nap" != 0 ]; then sleep "$nap" & SP=$!; wait $SP; fi
        done
        size=$(cat "$D/outsize" 2>/dev/null || echo 10)
        head -c "$size" /dev/zero > "$out"
        echo "E $$" >> "$D/events"
        """#.write(to: ffmpeg, atomically: true, encoding: .utf8)
        for url in [probe, ffmpeg] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        capabilities = Capabilities(ffmpeg: FFmpeg(ffmpeg: ffmpeg, ffprobe: probe, encoders: []),
                                    sevenZip: nil, cwebp: nil, writableImageTypes: [])
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    var converter: Converter { Converter(capabilities: capabilities) }
    var options: ConversionOptions { ConversionOptions(outputDirectory: out) }
    static let mute = Action(id: "t.mute", title: "Mute", detail: "", symbol: "x", group: .edit, operation: .videoMute)
    static let scale480 = Action(id: "t.scale", title: "480p", detail: "", symbol: "x", group: .shrink, operation: .videoScale(height: 480))

    func setNap(_ seconds: Double) throws { try "\(seconds)".write(to: dir.appendingPathComponent("nap"), atomically: true, encoding: .utf8) }
    func setOutputSize(_ bytes: Int) throws { try "\(bytes)".write(to: dir.appendingPathComponent("outsize"), atomically: true, encoding: .utf8) }

    func input(_ name: String, bytes: Int = 1000, height: Int? = nil) throws -> URL {
        let url = inputs.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        if let height {
            let json = #"{"format":{"duration":"4.0"},"streams":[{"codec_type":"video","codec_name":"h264","width":\#(height * 2),"height":\#(height),"pix_fmt":"yuv420p"}]}"#
            try json.write(toFile: url.path + ".json", atomically: true, encoding: .utf8)
        }
        return url
    }

    var events: [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("events"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Highest number of fake ffmpeg processes alive at once, from the start/end log.
    var peakConcurrency: Int {
        var running = 0, peak = 0
        for line in events {
            if line.hasPrefix("S") { running += 1; peak = max(peak, running) }
            if line.hasPrefix("E") || line.hasPrefix("K") { running -= 1 }
        }
        return peak
    }

    var started: Int { events.filter { $0.hasPrefix("S") }.count }

    /// Everything in the output folder, hidden staging files included.
    var outputFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted()
    }
}

private func waitUntil(timeout: Duration = .seconds(30), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(15))
    }
    return await condition()
}

private final class Samples: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
}

// MARK: - Converter

@Suite("Converter jobs")
struct ConverterJobTests {
    @Test func combiningActionsMakeOneJobAndOthersOnePerFile() {
        let urls = (1...5).map { URL(fileURLWithPath: "/tmp/f\($0).mp4") }
        let single = Converter.jobs(for: QueueFakeTools.mute, inputs: urls)
        #expect(single.count == 5 && single.allSatisfy { $0.count == 1 })
        #expect(single.flatMap { $0 } == urls)
        let join = Action(id: "j", title: "", detail: "", symbol: "", group: .combine, operation: .audioJoin)
        #expect(Converter.jobs(for: join, inputs: urls) == [urls])
        #expect(Converter.jobs(for: QueueFakeTools.mute, inputs: []).isEmpty)
    }

    @Test func noInputsIsAnError() async throws {
        let tools = try QueueFakeTools()
        await #expect(throws: ConversionError.failed("No input files")) { try await tools.converter.run(QueueFakeTools.mute, inputs: []) }
    }

    @Test func singleFileActionsRejectSeveralInputs() async throws {
        let tools = try QueueFakeTools()
        let inputs = [try tools.input("a.mp4"), try tools.input("b.mp4")]
        await #expect(throws: ConversionError.self) { try await tools.converter.run(QueueFakeTools.mute, inputs: inputs, options: tools.options) }
        #expect(tools.started == 0)
    }

    @Test func progressIsMonotonicFromZeroToExactlyOne() async throws {
        let tools = try QueueFakeTools()
        let seen = Samples()
        let result = try await tools.converter.run(QueueFakeTools.mute, inputs: [try tools.input("clip.mp4")], options: tools.options) { seen.add($0) }
        let values = seen.all
        #expect(values.count >= 3)
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }, "progress went backwards: \(values)")
        #expect(values.last == 1)
        #expect(values.dropLast().allSatisfy { $0 < 1 }, "1 may only be reported at completion: \(values)")
        #expect(result.outputs.count == 1)
    }

    @Test func resultCountsBytesAndNamesTheOutput() async throws {
        let tools = try QueueFakeTools()
        try tools.setOutputSize(250)
        let input = try tools.input("clip.mp4", bytes: 1000)
        let result = try await tools.converter.run(QueueFakeTools.mute, inputs: [input], options: tools.options)
        #expect(result.inputBytes == 1000 && result.outputBytes == 250)
        #expect(abs(result.savings - 0.75) < 1e-9)
        #expect(result.outputs.map(\.lastPathComponent) == ["clip-muted.mp4"])
        #expect(tools.outputFiles == ["clip-muted.mp4"], "no staging leftovers: \(tools.outputFiles)")
    }

    @Test func failureLeavesNothingBehindAndKeepsTheToolMessage() async throws {
        let tools = try QueueFakeTools()
        let input = try tools.input("failme.mp4")
        do {
            _ = try await tools.converter.run(QueueFakeTools.mute, inputs: [input], options: tools.options)
            Issue.record("expected failure")
        } catch let error as ConversionError {
            #expect(error.localizedDescription.contains("first line decoder exploded"), "\(error)")
        }
        #expect(tools.outputFiles.isEmpty, "\(tools.outputFiles)")
    }

    @Test func cancellationLeavesNoOutputsAndStopsTheProcess() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(30)  // 4 naps: the job would take 120 s if not cancelled
        let input = try tools.input("clip.mp4")
        let converter = tools.converter, options = tools.options
        let task = Task { try await converter.run(QueueFakeTools.mute, inputs: [input], options: options) }
        let started = await waitUntil { tools.started == 1 }
        #expect(started)
        #expect(!tools.outputFiles.isEmpty, "the staging file should exist while running")
        let clock = ContinuousClock()
        let begin = clock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - begin < .seconds(60), "the fake job runs far longer; 60 s allows CI stalls")
        #expect(tools.outputFiles.isEmpty, "\(tools.outputFiles)")
    }

    @Test func outputNamesNeverCollideAcrossConcurrentJobs() async throws {
        let tools = try QueueFakeTools()
        let input = try tools.input("clip.mp4")
        let converter = tools.converter, options = tools.options
        let results = try await withThrowingTaskGroup(of: [URL].self) { group in
            for _ in 0..<8 { group.addTask { try await converter.run(QueueFakeTools.mute, inputs: [input], options: options).outputs } }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        #expect(Set(results.map(\.lastPathComponent)).count == 8)
        #expect(tools.outputFiles.count == 8)
    }
}

// MARK: - Limiter

@Suite("Limiter")
struct LimiterPropertyTests {
    actor Gauge {
        var current = 0, peak = 0, total = 0
        func enter() { current += 1; peak = max(peak, current) }
        func leave() { current -= 1; total += 1 }
    }

    struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Invariant: never more than `limit` holders at once, and everyone eventually gets a turn.
    @Test(arguments: [1, 2, 3, 5, 8])
    func neverExceedsTheLimitAndNeverStarves(limit: Int) async {
        var rng = RNG(state: UInt64(limit) * 7919)
        let limiter = Limiter(limit: limit)
        let gauge = Gauge()
        let delays = (0..<40).map { _ in Int.random(in: 0...6, using: &rng) }
        await withTaskGroup(of: Void.self) { group in
            for delay in delays {
                group.addTask {
                    await limiter.acquire()
                    await gauge.enter()
                    try? await Task.sleep(for: .milliseconds(delay))
                    await gauge.leave()
                    await limiter.release()
                }
            }
        }
        let peak = await gauge.peak
        #expect(peak <= limit, "peak \(peak) over limit \(limit)")
        #expect(await gauge.total == 40)
        #expect(await gauge.current == 0)
    }

    @Test func limitsBelowOneAreRaisedToOne() async {
        let limiter = Limiter(limit: 0)
        let gauge = Gauge()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    await limiter.acquire(); await gauge.enter()
                    try? await Task.sleep(for: .milliseconds(3))
                    await gauge.leave(); await limiter.release()
                }
            }
        }
        #expect(await gauge.peak == 1)
        #expect(await gauge.total == 6)
    }

    @Test func raisingTheLimitWakesWaiters() async {
        let limiter = Limiter(limit: 1)
        let gauge = Gauge()
        await limiter.acquire()   // hold the only slot
        let waiters = (0..<3).map { _ in Task { await limiter.acquire(); await gauge.enter() } }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await gauge.current == 0)
        await limiter.setLimit(4)
        for w in waiters { await w.value }
        #expect(await gauge.current == 3)
    }

    @Test func loweringTheLimitDrainsBeforeAdmittingMore() async {
        let limiter = Limiter(limit: 3)
        let gauge = Gauge()
        for _ in 0..<3 { await limiter.acquire() }
        await limiter.setLimit(1)
        let waiter = Task { await limiter.acquire(); await gauge.enter() }
        await limiter.release()
        await limiter.release()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await gauge.current == 0, "still one holder, limit is one")
        await limiter.release()
        await waiter.value
        #expect(await gauge.current == 1)
    }
}

// MARK: - JobStore

@MainActor
@Suite("Job store")
struct JobStoreQueueTests {
    func finish(_ store: JobStore, _ batch: UUID) async -> JobStore.BatchSummary {
        _ = await waitUntil { store.summary(of: batch).isComplete }
        return store.summary(of: batch)
    }

    @Test func progressNeverGoesBackwardsAndEndsAtOne() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.15)
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = try (1...4).map { try tools.input("clip\($0).mp4") }
        let batch = store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options)

        var samples: [Double] = [store.summary(of: batch).progress]
        let done = await waitUntil {
            samples.append(store.summary(of: batch).progress)
            return store.summary(of: batch).isComplete
        }
        #expect(done)
        samples.append(store.summary(of: batch).progress)
        #expect(samples.first == 0)
        #expect(samples.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 }, "progress regressed: \(samples)")
        #expect(samples.last == 1)
        #expect(samples.contains { $0 > 0 && $0 < 1 }, "never observed partial progress")
    }

    @Test func summaryCountsBytesSavedAndOutputs() async throws {
        let tools = try QueueFakeTools()
        try tools.setOutputSize(100)
        let store = JobStore(converter: tools.converter, maxConcurrent: 3)
        let inputs = try (1...5).map { try tools.input("clip\($0).mp4", bytes: 1000 * $0) }
        let batch = store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options)
        let summary = await finish(store, batch)
        #expect(summary.total == 5 && summary.finished == 5 && summary.failed == 0)
        #expect(summary.inputBytes == 15_000 && summary.outputBytes == 500)
        #expect(summary.savedBytes == 14_500)
        #expect(summary.outputs.count == 5)
        #expect(summary.progress == 1 && summary.message == nil)
        #expect(Set(summary.outputs.map(\.lastPathComponent)) == Set((1...5).map { "clip\($0)-muted.mp4" }))
    }

    @Test func savedBytesGoNegativeWhenOutputsGrow() async throws {
        let tools = try QueueFakeTools()
        try tools.setOutputSize(5000)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let batch = store.submit(QueueFakeTools.mute, urls: [try tools.input("a.mp4", bytes: 1000)], options: tools.options)
        let summary = await finish(store, batch)
        #expect(summary.savedBytes == -4000)
    }

    @Test func batchesAreSummarisedIndependently() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let a = store.submit(QueueFakeTools.mute, urls: [try tools.input("a1.mp4"), try tools.input("a2.mp4")], options: tools.options)
        let b = store.submit(QueueFakeTools.mute, urls: [try tools.input("failme.mp4")], options: tools.options)
        let sa = await finish(store, a), sb = await finish(store, b)
        #expect(sa.total == 2 && sa.failed == 0)
        #expect(sb.total == 1 && sb.failed == 1)
        #expect(store.summary(of: UUID()).total == 0 && store.summary(of: UUID()).progress == 0)
        #expect(!store.summary(of: UUID()).isComplete)
    }

    @Test func failuresAreCountedAndTheirMessageIsReported() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = [try tools.input("ok1.mp4"), try tools.input("failme.mp4"), try tools.input("ok2.mp4")]
        let batch = store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options)
        let summary = await finish(store, batch)
        #expect(summary.total == 3 && summary.finished == 3 && summary.failed == 1)
        #expect(summary.outputs.count == 2)
        #expect(summary.message?.contains("decoder exploded") == true, "\(summary.message ?? "nil")")
        #expect(summary.progress == 1)
        #expect(tools.outputFiles.sorted() == ["ok1-muted.mp4", "ok2-muted.mp4"])
    }

    @Test func allFailingBatchStillCompletes() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = try (1...3).map { try tools.input("failme\($0).mp4") }
        let summary = await finish(store, store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options))
        #expect(summary.failed == 3 && summary.finished == 3 && summary.outputs.isEmpty)
        #expect(summary.inputBytes == 0 && summary.outputBytes == 0)
        #expect(tools.outputFiles.isEmpty)
    }

    @Test func informationalErrorsAreSkippedNotFailed() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = [try tools.input("small.mp4", height: 360), try tools.input("big.mp4", height: 1080), try tools.input("tiny.mp4", height: 240)]
        let batch = store.submit(QueueFakeTools.scale480, urls: inputs, options: tools.options)
        let summary = await finish(store, batch)
        #expect(summary.failed == 0, "already-small files are not failures")
        #expect(summary.total == 3 && summary.finished == 3)
        #expect(summary.outputs.map(\.lastPathComponent) == ["big-480p.mp4"])
        #expect(summary.message?.contains("or smaller") == true)
        let states = store.jobs.filter { $0.batch == batch }.map { job -> String in
            switch job.state { case .skipped: "skipped"; case .done: "done"; default: "other" }
        }
        #expect(states.sorted() == ["done", "skipped", "skipped"])
    }

    @Test func messageIsTheLastNonSuccessInSubmissionOrder() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let batch = store.submit(QueueFakeTools.mute, urls: [try tools.input("failme.mp4"), try tools.input("fine.mp4")], options: tools.options)
        let summary = await finish(store, batch)
        #expect(summary.failed == 1)
        #expect(summary.message?.contains("decoder exploded") == true, "a later success must not erase the failure message")
    }

    @Test func concurrencyLimitIsHonoured() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.15)
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = try (1...7).map { try tools.input("clip\($0).mp4") }
        let summary = await finish(store, store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options))
        #expect(summary.finished == 7 && summary.failed == 0)
        #expect(tools.peakConcurrency <= 2, "peak \(tools.peakConcurrency)")
        #expect(tools.peakConcurrency == 2, "the limit should actually be used")
        #expect(tools.started == 7)
    }

    @Test func singleSlotRunsStrictlyOneAtATime() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.05)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let inputs = try (1...4).map { try tools.input("clip\($0).mp4") }
        _ = await finish(store, store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options))
        #expect(tools.peakConcurrency == 1)
    }

    @Test func raisingTheLimitAtRuntimeSpeedsUpTheQueue() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.4)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let inputs = try (1...5).map { try tools.input("clip\($0).mp4") }
        let batch = store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options)
        #expect(await waitUntil { tools.started >= 1 })
        store.setMaxConcurrent(5)
        let summary = await finish(store, batch)
        #expect(summary.finished == 5)
        #expect(tools.peakConcurrency >= 3, "queued jobs should start once the limit rises (peak \(tools.peakConcurrency))")
    }

    @Test func cancellingARunningJobLeavesNoOutputs() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(5)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let batch = store.submit(QueueFakeTools.mute, urls: [try tools.input("clip.mp4")], options: tools.options)
        #expect(await waitUntil { tools.started == 1 })
        let job = try #require(store.jobs.first { $0.batch == batch })
        store.cancel(job.id)
        let summary = await finish(store, batch)
        #expect(summary.finished == 1 && summary.failed == 0 && summary.outputs.isEmpty)
        guard case .cancelled = store.jobs.first(where: { $0.id == job.id })?.state else {
            Issue.record("expected .cancelled, got \(String(describing: store.jobs.first?.state))")
            return
        }
        #expect(tools.outputFiles.isEmpty, "\(tools.outputFiles)")
    }

    @Test func cancellingAQueuedJobNeverStartsIt() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.3)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let batch = store.submit(QueueFakeTools.mute, urls: [try tools.input("first.mp4"), try tools.input("second.mp4")], options: tools.options)
        #expect(await waitUntil { tools.started == 1 })
        let queued = try #require(store.jobs.first { $0.batch == batch && $0.inputs[0].lastPathComponent == "second.mp4" })
        store.cancel(queued.id)
        let summary = await finish(store, batch)
        #expect(summary.finished == 2 && summary.failed == 0)
        #expect(tools.started == 1, "the cancelled job must not spawn ffmpeg")
        #expect(summary.outputs.map(\.lastPathComponent) == ["first-muted.mp4"])
        #expect(tools.outputFiles == ["first-muted.mp4"])
    }

    @Test func cancellingEverythingLeavesNoOutputsAndEveryJobFinished() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(2)
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let inputs = try (1...6).map { try tools.input("clip\($0).mp4") }
        let batch = store.submit(QueueFakeTools.mute, urls: inputs, options: tools.options)
        #expect(await waitUntil { tools.started == 2 })
        for job in store.jobs where job.batch == batch { store.cancel(job.id) }
        let summary = await finish(store, batch)
        #expect(summary.finished == 6 && summary.outputs.isEmpty && summary.failed == 0)
        #expect(await waitUntil { tools.outputFiles.isEmpty }, "\(tools.outputFiles)")
        #expect(tools.started == 2)
    }

    @Test func cancelAfterFinishAndUnknownIdsAreHarmless() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let batch = store.submit(QueueFakeTools.mute, urls: [try tools.input("a.mp4")], options: tools.options)
        _ = await finish(store, batch)
        let job = try #require(store.jobs.first)
        store.cancel(job.id)
        store.cancel(UUID())
        try await Task.sleep(for: .milliseconds(100))
        guard case .done = store.jobs[0].state else { Issue.record("a finished job must stay done"); return }
        #expect(store.summary(of: batch).outputs.count == 1)
    }

    @Test func clearFinishedKeepsUnfinishedJobs() async throws {
        let tools = try QueueFakeTools()
        try tools.setNap(0.3)
        let store = JobStore(converter: tools.converter, maxConcurrent: 1)
        let done = store.submit(QueueFakeTools.mute, urls: [try tools.input("a.mp4")], options: tools.options)
        _ = await finish(store, done)
        let pending = store.submit(QueueFakeTools.mute, urls: [try tools.input("b.mp4"), try tools.input("c.mp4")], options: tools.options)
        store.clearFinished()
        #expect(store.jobs.count == 2 && store.jobs.allSatisfy { $0.batch == pending })
        _ = await finish(store, pending)
        store.clearFinished()
        #expect(store.jobs.isEmpty)
    }

    @Test func historyIsCappedAtTwoHundredNewestFirst() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 8)
        let url = try tools.input("clip.mp4")
        let batch = store.submit(QueueFakeTools.mute, urls: Array(repeating: url, count: 230), options: tools.options)
        #expect(store.jobs.count == 200)
        #expect(store.summary(of: batch).total == 200)
        #expect(await waitUntil(timeout: .seconds(120)) { store.jobs.allSatisfy { $0.state.isFinished } }, "queue did not drain")
    }

    @Test func combiningActionsRunAsOneJob() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let join = Action(id: "j", title: "Join", detail: "", symbol: "", group: .combine, operation: .audioJoin)
        let batch = store.submit(join, urls: [try tools.input("a.mp3"), try tools.input("b.mp3")], options: tools.options)
        #expect(store.jobs.filter { $0.batch == batch }.count == 1)
        let summary = await finish(store, batch)
        #expect(summary.total == 1 && summary.finished == 1 && summary.failed == 0)
        #expect(summary.inputBytes == 2000)
        #expect(store.jobs[0].title == "2 files")
    }

    @Test func emptySubmissionMakesNoJobs() async throws {
        let tools = try QueueFakeTools()
        let store = JobStore(converter: tools.converter, maxConcurrent: 2)
        let batch = store.submit(QueueFakeTools.mute, urls: [], options: tools.options)
        #expect(store.jobs.isEmpty)
        #expect(store.summary(of: batch).total == 0 && !store.summary(of: batch).isComplete)
    }
}
