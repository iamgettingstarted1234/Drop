// The queue. Every conversion you start lands here, runs a few at a time, and
// reports progress and the result back to the circle and the menu.

import Foundation
import Observation
import DropCore

/// The app's queue: every conversion the user started, newest first, with live
/// progress. Runs a bounded number of jobs at once.
@MainActor @Observable
public final class JobStore {
    struct Job: Identifiable {
        let id = UUID()
        let batch: UUID
        let action: Action
        let inputs: [URL]
        var state: State = .queued

        var title: String { inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files" }
    }

    enum State {
        case queued
        case running(Double)
        case done(ConversionResult)
        case skipped(String)
        case failed(String)
        case cancelled

        var isFinished: Bool {
            switch self {
            case .queued, .running: false
            default: true
            }
        }
    }

    struct BatchSummary {
        var total = 0
        var finished = 0
        var failed = 0
        var progress = 0.0
        var outputs: [URL] = []
        var inputBytes: Int64 = 0
        var outputBytes: Int64 = 0
        var message: String?

        var isComplete: Bool { total > 0 && finished == total }
        var savedBytes: Int64 { inputBytes - outputBytes }
    }

    private(set) var jobs: [Job] = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let converter: Converter
    @ObservationIgnored private let limiter: Limiter

    public init(converter: Converter, maxConcurrent: Int) {
        self.converter = converter
        self.limiter = Limiter(limit: maxConcurrent)
    }

    public func setMaxConcurrent(_ value: Int) {
        Task { await limiter.setLimit(value) }
    }

    /// Queues the action for the files and returns the batch id the orb tracks.
    @discardableResult
    public func submit(_ action: Action, urls: [URL], options: ConversionOptions) -> UUID {
        let batch = UUID()
        let newJobs = Converter.jobs(for: action, inputs: urls).map { Job(batch: batch, action: action, inputs: $0) }
        jobs.insert(contentsOf: newJobs, at: 0)
        if jobs.count > 200 { jobs.removeLast(jobs.count - 200) }
        for job in newJobs { start(job, options: options) }
        return batch
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
    }

    func clearFinished() {
        jobs.removeAll { $0.state.isFinished }
    }

    func summary(of batch: UUID) -> BatchSummary {
        var summary = BatchSummary()
        var progress = 0.0
        for job in jobs where job.batch == batch {
            summary.total += 1
            switch job.state {
            case .queued: break
            case .running(let p): progress += p
            case .done(let result):
                summary.finished += 1
                progress += 1
                summary.outputs += result.outputs
                summary.inputBytes += result.inputBytes
                summary.outputBytes += result.outputBytes
            case .skipped(let message):
                summary.finished += 1
                progress += 1
                summary.message = message
            case .failed(let message):
                summary.finished += 1
                summary.failed += 1
                progress += 1
                summary.message = message
            case .cancelled:
                summary.finished += 1
                progress += 1
            }
        }
        summary.progress = summary.total > 0 ? progress / Double(summary.total) : 0
        return summary
    }

    private func start(_ job: Job, options: ConversionOptions) {
        let converter = self.converter
        let limiter = self.limiter
        let id = job.id
        // The store lives as long as the app, so jobs hold it strongly.
        tasks[id] = Task {
            await limiter.acquire()
            guard !Task.isCancelled else {
                await limiter.release()
                self.update(id, .cancelled)
                return
            }
            self.update(id, .running(0))
            let state: State
            do {
                let result = try await converter.run(job.action, inputs: job.inputs, options: options) { progress in
                    Task { @MainActor in self.updateProgress(id, progress) }
                }
                state = .done(result)
            } catch is CancellationError {
                state = .cancelled
            } catch let error as ConversionError where error.isInformational {
                state = .skipped(error.localizedDescription)
            } catch {
                state = .failed(error.localizedDescription)
            }
            await limiter.release()
            self.update(id, state)
            self.tasks[id] = nil
        }
    }

    private func update(_ id: UUID, _ state: State) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
    }

    private func updateProgress(_ id: UUID, _ value: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case .running = jobs[index].state else { return }
        jobs[index].state = .running(value)
    }
}

/// An async semaphore whose limit can change while jobs are waiting.
actor Limiter {
    private var limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if !waiters.isEmpty, running <= limit {
            waiters.removeFirst().resume()
        } else {
            running -= 1
        }
    }

    func setLimit(_ value: Int) {
        limit = max(1, value)
        while running < limit, !waiters.isEmpty {
            running += 1
            waiters.removeFirst().resume()
        }
    }
}
