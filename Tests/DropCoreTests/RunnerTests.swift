// ProcessRunner: output, exit codes, cancelling, and lingering child processes.
// No upper time limits on purpose, CI machines are too slow to time reliably.

import Foundation
import Testing
@testable import DropCore

private let sh = URL(fileURLWithPath: "/bin/sh")
private let sleepTool = URL(fileURLWithPath: "/bin/sleep")

private final class LineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Polls until `condition` holds or the deadline passes.
private func eventually(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

private func processExists(_ pid: pid_t) -> Bool {
    // Zombies still answer kill(0); ps tells them apart.
    guard kill(pid, 0) == 0 else { return false }
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "stat=", "-p", "\(pid)"]
    let pipe = Pipe()
    ps.standardOutput = pipe
    try? ps.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    let stat = out.trimmingCharacters(in: .whitespacesAndNewlines)
    return !stat.isEmpty && !stat.hasPrefix("Z")
}

@Suite("Process runner")
struct ProcessRunnerTests {
    @Test(arguments: [0, 1, 2, 7, 42, 255])
    func reportsExitCodes(code: Int) async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "exit \(code)"])
        #expect(out.status == Int32(code))
        #expect(out.stdout.isEmpty && out.stderr.isEmpty)
    }

    @Test func nonZeroExitStillReturnsOutput() async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "echo partial; echo oops >&2; exit 3"])
        #expect(out.status == 3)
        #expect(out.stdoutString == "partial\n")
        #expect(out.stderrString == "oops\n")
    }

    @Test func killedBySignalHasNonZeroStatus() async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "kill -9 $$"])
        #expect(out.status != 0)
    }

    @Test func separatesStdoutAndStderr() async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "echo out1; echo err1 >&2; echo out2; echo err2 >&2"])
        #expect(out.stdoutString == "out1\nout2\n")
        #expect(out.stderrString == "err1\nerr2\n")
    }

    @Test func passesArgumentsVerbatim() async throws {
        let tricky = ["a b", "", "quote\"d", "$HOME", "tab\there", "ünï"]
        let out = try await ProcessRunner.run(sh, ["-c", "for a in \"$@\"; do printf '[%s]' \"$a\"; done", "sh"] + tricky)
        #expect(out.stdoutString == tricky.map { "[\($0)]" }.joined())
    }

    @Test func honoursCurrentDirectory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = try await ProcessRunner.run(sh, ["-c", "pwd -P"], currentDirectory: dir)
        #expect(out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "/private" + dir.path || out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == dir.path)
    }

    @Test func stdinIsClosedSoReadersFinish() async throws {
        let out = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/cat"), [])
        #expect(out.status == 0 && out.stdout.isEmpty)
    }

    @Test func binaryOutputSurvivesUntouched() async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "printf '\\000\\001\\377\\376abc'"])
        #expect(Array(out.stdout) == [0, 1, 255, 254, 97, 98, 99])
    }

    @Test func largeStdoutAndStderrTogetherDoNotDeadlock() async throws {
        // Far more than a pipe buffer (64 KB) on both streams at once.
        let script = "(head -c 6000000 /dev/zero | tr '\\000' 'e' >&2) & head -c 6000000 /dev/zero | tr '\\000' 'o'; wait"
        let out = try await withThrowingTaskGroup(of: ProcessOutput.self) { group in
            group.addTask { try await ProcessRunner.run(sh, ["-c", script]) }
            group.addTask { try await Task.sleep(for: .seconds(60)); throw CancellationError() }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        #expect(out.status == 0)
        #expect(out.stdout.count == 6_000_000 && out.stdout.allSatisfy { $0 == UInt8(ascii: "o") })
        #expect(out.stderr.count == 6_000_000 && out.stderr.allSatisfy { $0 == UInt8(ascii: "e") })
    }

    @Test func outputIsNotReorderedOrLost() async throws {
        let out = try await ProcessRunner.run(sh, ["-c", "i=0; while [ $i -lt 20000 ]; do echo $i; i=$((i+1)); done"])
        let numbers = out.stdoutString.split(separator: "\n").compactMap { Int($0) }
        #expect(numbers == Array(0..<20000))
    }

    @Test func lineCallbackSeesEveryLineInOrderIncludingTheUnterminatedLast() async throws {
        let sink = LineSink()
        let out = try await ProcessRunner.run(sh, ["-c", "i=0; while [ $i -lt 5000 ]; do echo line$i; i=$((i+1)); done; printf tail"]) { sink.add($0) }
        #expect(sink.lines == (0..<5000).map { "line\($0)" } + ["tail"])
        #expect(out.stdoutString.hasSuffix("line4999\ntail"), "the callback must not consume the buffered output")
    }

    @Test func lineCallbackHandlesLongLinesAndSplitWrites() async throws {
        let sink = LineSink()
        _ = try await ProcessRunner.run(sh, ["-c", "head -c 300000 /dev/zero | tr '\\000' 'x'; echo; printf 'a'; sleep 0.2; printf 'b\\nc\\n'"]) { sink.add($0) }
        #expect(sink.lines.count == 3)
        #expect(sink.lines[0].count == 300_000)
        #expect(Array(sink.lines.dropFirst()) == ["ab", "c"])
    }

    @Test func missingExecutableThrows() async throws {
        let missing = URL(fileURLWithPath: "/nonexistent/definitely-not-here-\(UUID().uuidString)")
        await #expect(throws: (any Error).self) { try await ProcessRunner.run(missing, []) }
        // It is an ordinary launch error, not a hang or a cancellation.
        do { _ = try await ProcessRunner.run(missing, []) } catch { #expect(!(error is CancellationError)) }
    }

    @Test func nonExecutableFileThrows() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("plain-\(UUID().uuidString).txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: (any Error).self) { try await ProcessRunner.run(file, []) }
    }

    @Test func missingWorkingDirectoryThrows() async throws {
        let gone = URL(fileURLWithPath: "/nonexistent-dir-\(UUID().uuidString)")
        await #expect(throws: (any Error).self) { try await ProcessRunner.run(sh, ["-c", "true"], currentDirectory: gone) }
    }

    // MARK: Cancellation

    @Test func cancellationKillsTheChildPromptly() async throws {
        let sink = LineSink()
        let task = Task { try await ProcessRunner.run(sh, ["-c", "echo $$; exec sleep 120"]) { sink.add($0) } }
        #expect(await eventually { !sink.lines.isEmpty }, "child never started")
        let pid = try #require(pid_t(sink.lines[0]))
        #expect(processExists(pid))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await eventually(timeout: .seconds(60)) { !processExists(pid) }, "sleep \(pid) survived cancellation")
    }

    @Test func cancellingRealSleepBinary() async throws {
        let task = Task { try await ProcessRunner.run(sleepTool, ["120"]) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func alreadyCancelledTasksNeverRunTheCommand() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("never-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner.run(sh, ["-c", "touch '\(marker.path)'; sleep 30"])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func cancelRacingWithLaunchNeverHangsOrLeaks() async throws {
        // Cancel at many different moments around process start; every run must finish.
        for delayMicros in stride(from: 0, to: 20_000, by: 1_000) {
            let task = Task { try await ProcessRunner.run(sleepTool, ["60"]) }
            try await Task.sleep(for: .microseconds(delayMicros))
            task.cancel()
            let finished = Task { _ = try? await task.value; return true }
            let result = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask { await finished.value }
                group.addTask { try await Task.sleep(for: .seconds(15)); return false }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            #expect(result, "run cancelled after \(delayMicros)us hung")
        }
    }

    @Test func plainRunReturnsItsOutput() async throws {
        let task = Task { try await ProcessRunner.run(sh, ["-c", "echo done"]) }
        let out = try await task.value
        #expect(out.stdoutString == "done\n")
    }

    // MARK: Pipes and lingering children

    @Test func childThatClosesItsPipesButKeepsRunningIsAwaited() async throws {
        // A lower bound is safe under load: a busy machine only makes it longer.
        let clock = ContinuousClock()
        let start = clock.now
        let out = try await ProcessRunner.run(sh, ["-c", "echo early; exec >&- 2>&-; sleep 1.5; exit 5"])
        #expect(out.status == 5, "must wait for the exit status, not stop at pipe EOF")
        #expect(out.stdoutString == "early\n")
        #expect(clock.now - start >= .milliseconds(1400))
    }

    @Test func grandchildHoldingThePipesOnlyDelaysBriefly() async throws {
        // The shell exits at once but a background child keeps both pipes open
        // for two minutes. No clock: under a parallel test run the wait for a
        // free thread dominates any timing. Instead, the child must still be
        // running when run() returns, which proves run() did not wait for it.
        let out = try await ProcessRunner.run(sh, ["-c", "(sleep 119.25 &) ; echo hello; echo warn >&2"])
        let stillRunning = ProcessRunner.runSync(URL(fileURLWithPath: "/usr/bin/pgrep"), ["-f", "sleep 119.25"])?.status == 0
        _ = ProcessRunner.runSync(URL(fileURLWithPath: "/usr/bin/pkill"), ["-f", "sleep 119.25"])
        #expect(out.status == 0)
        #expect(out.stdoutString == "hello\n" && out.stderrString == "warn\n")
        #expect(stillRunning, "run() returned only after the grandchild holding its pipes had exited")
    }

    // MARK: Concurrency

    @Test func fiftyConcurrentRunsKeepTheirOwnOutput() async throws {
        let results = try await withThrowingTaskGroup(of: (Int, ProcessOutput).self) { group in
            for i in 0..<50 {
                group.addTask {
                    // Each run prints a distinct 100 KB payload and exits with its index.
                    let letter = String(UnicodeScalar(UInt8(97 + i % 26)))
                    let script = "head -c 100000 /dev/zero | tr '\\000' '\(letter)'; echo run\(i) >&2; exit \(i)"
                    return (i, try await ProcessRunner.run(sh, ["-c", script]))
                }
            }
            var all: [Int: ProcessOutput] = [:]
            for try await (i, out) in group { all[i] = out }
            return all
        }
        #expect(results.count == 50)
        for (i, out) in results {
            #expect(out.status == Int32(i))
            #expect(out.stderrString == "run\(i)\n")
            let letter = UInt8(97 + i % 26)
            #expect(out.stdout.count == 100_000 && out.stdout.allSatisfy { $0 == letter }, "run \(i) got mixed output")
        }
    }

    @Test func concurrentCancellationsAllReturn() async throws {
        let tasks = (0..<20).map { _ in Task { try await ProcessRunner.run(sleepTool, ["120"]) } }
        try await Task.sleep(for: .milliseconds(500))
        for t in tasks { t.cancel() }
        for t in tasks { await #expect(throws: CancellationError.self) { try await t.value } }
    }

    // MARK: runSync

    @Test func runSyncReturnsStdoutAndStatus() throws {
        let out = try #require(ProcessRunner.runSync(sh, ["-c", "echo hi; exit 4"]))
        #expect(out.stdoutString == "hi\n" && out.status == 4)
    }

    @Test func runSyncReturnsNilWhenTheToolIsMissing() {
        #expect(ProcessRunner.runSync(URL(fileURLWithPath: "/nonexistent/tool"), []) == nil)
    }

    @Test func runSyncHandlesLargeOutput() throws {
        let out = try #require(ProcessRunner.runSync(sh, ["-c", "head -c 3000000 /dev/zero | tr '\\000' z"]))
        #expect(out.stdout.count == 3_000_000)
    }
}
