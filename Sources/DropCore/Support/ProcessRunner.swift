// Runs a command (ffmpeg, ditto, ...) and gives back its output.
//
// Notes:
// - Never blocks a thread while waiting, so lots of jobs can run at once.
// - Cancelling the task kills the process.
// - Doesn't wait forever if a child process leaves a grandchild holding the pipes.

import Foundation

public struct ProcessOutput: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

/// Runs a command without blocking a thread, streams stdout lines, and
/// terminates the child process if the calling task is cancelled.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        _ arguments: [String],
        currentDirectory: URL? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessOutput {
        let box = ProcessBox(executable: executable, arguments: arguments, currentDirectory: currentDirectory, onLine: onStdoutLine)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
                box.start(continuation)
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Blocking variant for quick probes at startup (`ffmpeg -encoders`).
    public static func runSync(_ executable: URL, _ arguments: [String]) -> ProcessOutput? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessOutput(status: process.terminationStatus, stdout: data, stderr: Data())
    }
}

/// Lets exactly one caller through, from any thread.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

private final class ProcessBox: @unchecked Sendable {
    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var lineBuffer = Data()
    private var cancelled = false
    private let onLine: (@Sendable (String) -> Void)?

    init(executable: URL, arguments: [String], currentDirectory: URL?, onLine: (@Sendable (String) -> Void)?) {
        self.onLine = onLine
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
    }

    /// Resumes once the process has exited and both pipes reached end of file,
    /// so no output is lost or reordered. A helper that inherits the pipes
    /// (hdiutil does this) gets two seconds before we stop waiting for EOF.
    func start(_ continuation: CheckedContinuation<ProcessOutput, Error>) {
        let eof = DispatchGroup(), exit = DispatchGroup()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            eof.enter()
            let done = OnceFlag()
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if done.claim() { eof.leave() }
                } else if isOut {
                    self?.appendOut(data)
                } else {
                    self?.appendErr(data)
                }
            }
        }
        exit.enter()
        process.terminationHandler = { _ in exit.leave() }

        lock.lock()
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        do {
            try process.run()
        } catch {
            continuation.resume(throwing: error)
            return
        }
        // cancel() may have run between the check above and run().
        lock.lock()
        let cancelledDuringLaunch = cancelled
        lock.unlock()
        if cancelledDuringLaunch { process.terminate() }

        // Notifications, not wait(): a blocked thread per running process ran
        // GCD's pool dry when dozens of jobs ran at once, delaying them all.
        let queue = DispatchQueue.global(qos: .userInitiated)
        exit.notify(queue: queue) { [self] in
            let finished = OnceFlag()
            eof.notify(queue: queue) { [self] in
                if finished.claim() { finish(continuation) }
            }
            queue.asyncAfter(deadline: .now() + .seconds(2)) { [self] in
                guard finished.claim() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                finish(continuation)
            }
        }
    }

    private func finish(_ continuation: CheckedContinuation<ProcessOutput, Error>) {
        flushLine()
        lock.lock()
        let result = ProcessOutput(status: process.terminationStatus, stdout: stdout, stderr: stderr)
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            continuation.resume(returning: result)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        if process.isRunning { process.terminate() }
    }

    private func appendOut(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        stdout.append(data)
        var lines: [String] = []
        if onLine != nil {
            lineBuffer.append(data)
            while let newline = lineBuffer.firstIndex(of: 0x0A) {
                lines.append(String(decoding: lineBuffer[lineBuffer.startIndex..<newline], as: UTF8.self))
                lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            }
        }
        lock.unlock()
        for line in lines { onLine?(line) }
    }

    private func flushLine() {
        lock.lock()
        let rest = lineBuffer
        lineBuffer.removeAll()
        lock.unlock()
        if !rest.isEmpty { onLine?(String(decoding: rest, as: UTF8.self)) }
    }

    private func appendErr(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        stderr.append(data)
        lock.unlock()
    }
}
