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

    func start(_ continuation: CheckedContinuation<ProcessOutput, Error>) {
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.appendOut(handle.availableData)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.appendErr(handle.availableData)
        }
        process.terminationHandler = { [self] process in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            appendOut(outPipe.fileHandleForReading.readDataToEndOfFile())
            appendErr(errPipe.fileHandleForReading.readDataToEndOfFile())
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
