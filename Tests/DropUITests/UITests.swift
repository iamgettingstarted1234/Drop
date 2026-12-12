// Fan geometry, the queue, and snapshot renders. No windows are opened.

import AppKit
import Foundation
import DropCore
import SwiftUI
import Testing
@testable import DropUI

// Everything here runs off-screen: no windows are shown and no input events are sent.

@Suite("Fan geometry")
struct FanLayoutTests {
    @Test(arguments: ScreenCorner.allCases)
    func chipsFitAndNeverOverlap(corner: ScreenCorner) {
        for count in 1...24 {
            let layout = FanLayout(count: count, corner: corner)
            #expect(layout.points.count == count)
            let r = FanLayout.chipDiameter / 2
            for (i, p) in layout.points.enumerated() {
                #expect(p.x - r >= 0 && p.x + r <= layout.size && p.y - r >= 0 && p.y + r <= layout.size,
                        "chip \(i) of \(count) leaves the window at \(corner)")
                for q in layout.points[(i + 1)...] {
                    #expect(hypot(p.x - q.x, p.y - q.y) >= FanLayout.chipDiameter + 4, "chips overlap: \(count) at \(corner)")
                }
                #expect(hypot(p.x - layout.anchor.x, p.y - layout.anchor.y) >= FanLayout.orbDiameter / 2 + r + 20)
            }
        }
    }

    @Test(arguments: ScreenCorner.allCases)
    func hitTestingFindsEachChip(corner: ScreenCorner) {
        let layout = FanLayout(count: 13, corner: corner)
        for (i, p) in layout.points.enumerated() {
            #expect(layout.chip(at: p) == i)
            #expect(layout.chip(at: CGPoint(x: p.x + 20, y: p.y - 15)) == i)
        }
        #expect(layout.chip(at: layout.anchor) == nil, "the orb cancels")
    }

    @Test(arguments: ScreenCorner.allCases)
    func captionNeverCoversAChip(corner: ScreenCorner) {
        for count in 0...24 {
            let layout = FanLayout(count: count, corner: corner)
            let c = layout.captionPoint
            let caption = CGRect(x: c.x - FanLayout.captionWidth / 2, y: c.y - 32, width: FanLayout.captionWidth, height: 64)
            #expect(CGRect(x: 0, y: 0, width: layout.size, height: layout.size).contains(caption), "caption clipped: \(count) at \(corner)")
            for p in layout.points {
                let nearestX = min(max(p.x, caption.minX), caption.maxX)
                let nearestY = min(max(p.y, caption.minY), caption.maxY)
                #expect(hypot(p.x - nearestX, p.y - nearestY) > FanLayout.chipDiameter / 2, "caption covers a chip: \(count) at \(corner)")
            }
        }
    }

    @Test func orbStaysPutWhenTheFanOpens() {
        let orb = CGPoint(x: 1686, y: 42)
        for corner in ScreenCorner.allCases {
            for layout in [FanLayout.idle(corner: corner), FanLayout(count: 0, corner: corner), FanLayout(count: 12, corner: corner)] {
                let frame = layout.windowFrame(orbCenter: orb)
                // Window coordinates are top-left; screen coordinates are bottom-left.
                let screenAnchor = CGPoint(x: frame.minX + layout.anchor.x, y: frame.maxY - layout.anchor.y)
                #expect(abs(screenAnchor.x - orb.x) < 0.01 && abs(screenAnchor.y - orb.y) < 0.01)
            }
        }
    }
}

@Suite("Job queue")
struct QueueTests {
    @Test func limiterCapsConcurrency() async {
        let limiter = Limiter(limit: 3)
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await limiter.acquire()
                    await counter.enter()
                    try? await Task.sleep(for: .milliseconds(10))
                    await counter.leave()
                    await limiter.release()
                }
            }
        }
        #expect(await counter.peak == 3)
    }

    @MainActor @Test func batchRunsEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-ui-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inputs = try (1...4).map { try Sample.png(in: dir, name: "shot-\($0).png") }

        let capabilities = Capabilities.detect()
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 2)
        let action = try #require(ActionCatalog(capabilities: capabilities).action(id: "image.jpeg"))
        let batch = store.submit(action, urls: inputs, options: .init())

        for _ in 0..<200 where !store.summary(of: batch).isComplete {
            try await Task.sleep(for: .milliseconds(25))
        }
        let summary = store.summary(of: batch)
        #expect(summary.isComplete)
        #expect(summary.failed == 0)
        #expect(summary.outputs.map(\.lastPathComponent).sorted() == ["shot-1.jpg", "shot-2.jpg", "shot-3.jpg", "shot-4.jpg"])
    }

    @MainActor @Test func cancelStopsQueuedJobs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-ui-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inputs = try (1...6).map { try Sample.png(in: dir, name: "s\($0).png", size: 2400) }
        let capabilities = Capabilities.detect()
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 1)
        let action = try #require(ActionCatalog(capabilities: capabilities).action(id: "image.heic"))
        let batch = store.submit(action, urls: inputs, options: .init())
        for job in store.jobs where job.batch == batch { store.cancel(job.id) }
        for _ in 0..<200 where !store.summary(of: batch).isComplete {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.summary(of: batch).isComplete)
        #expect(store.summary(of: batch).outputs.count < 6)
    }
}

actor Counter {
    private var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}

enum Sample {
    static func png(in dir: URL, name: String, size: Int = 600) throws -> URL {
        let image = NSImage(size: NSSize(width: size, height: size / 2), flipped: false) { rect in
            NSGradient(colors: [.systemTeal, .systemIndigo])!.draw(in: rect, angle: 30)
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let url = dir.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }
}

/// Renders the real views to PNG files in docs/screenshots. These double as the
/// README images and as a visual check that needs no window on screen.
@Suite("Snapshots", .serialized)
@MainActor
struct SnapshotTests {
    static let output = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/screenshots")

    let capabilities = Capabilities.detect()
    var catalog: ActionCatalog { ActionCatalog(capabilities: capabilities) }

    func render<V: View>(_ view: V, size: CGSize, name: String, scheme: ColorScheme = .dark) throws -> URL {
        try FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        let framed = view
            .environment(\.solidSurfaces, true)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height)
            .background(Wallpaper(scheme: scheme))
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        // Theme colours resolve through NSAppearance, so pin it instead of
        // inheriting whatever this Mac is set to.
        var rendered: NSImage?
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            rendered = renderer.nsImage
        }
        let image = try #require(rendered)
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let url = Self.output.appendingPathComponent("\(name).png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    func fan(for files: [String], hovered: Int?, name: String, scheme: ColorScheme = .dark) throws {
        let urls = files.map { URL(fileURLWithPath: "/tmp/\($0)") }
        let model = OrbModel()
        model.actions = catalog.actions(for: urls)
        model.layout = FanLayout(count: model.actions.count, corner: .bottomRight)
        model.phase = .choosing
        model.revealed = true
        model.hovered = hovered
        model.overOrb = hovered == nil
        model.dragSummary = files.count == 1 ? "\(files[0]) · 48.2 MB" : "\(files.count) files · 31.7 MB"
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 1)
        let size = model.layout.size
        let url = try render(OrbRootView(model: model, store: store, onClick: {}), size: CGSize(width: size, height: size), name: name, scheme: scheme)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func videoFan() throws { try fan(for: ["holiday.mov"], hovered: 3, name: "fan-video") }
    @Test func photoFan() throws { try fan(for: ["IMG_4417.HEIC"], hovered: 4, name: "fan-photo") }
    @Test func pdfFan() throws { try fan(for: ["contract.pdf"], hovered: 0, name: "fan-pdf") }
    @Test func photoFanLight() throws { try fan(for: ["IMG_4417.HEIC"], hovered: 4, name: "fan-photo-light", scheme: .light) }
    @Test func mixedFan() throws { try fan(for: ["scan.pdf", "receipt.jpg", "notes.md"], hovered: 0, name: "fan-mixed") }

    @Test func landingZone() throws {
        let model = OrbModel()
        model.layout = .landing(corner: .bottomRight)
        model.phase = .armed
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 1)
        let size = model.layout.size
        _ = try render(OrbRootView(model: model, store: store, onClick: {}), size: CGSize(width: size, height: size), name: "landing")
    }

    @Test func pickingFan() throws {
        let urls = [URL(fileURLWithPath: "/tmp/holiday.mov")]
        let model = OrbModel()
        model.actions = catalog.actions(for: urls)
        model.layout = FanLayout(count: model.actions.count, corner: .bottomRight)
        model.phase = .choosing
        model.revealed = true
        model.picking = true
        model.dragSummary = "holiday.mov · 48.2 MB"
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 1)
        let size = model.layout.size
        _ = try render(OrbRootView(model: model, store: store, onClick: {}), size: CGSize(width: size, height: size), name: "fan-picking")
    }

    @Test func welcome() throws {
        _ = try render(WelcomeView(corner: .bottomRight, showMe: {}, done: {}).background(Theme.chip),
                       size: CGSize(width: 640, height: 430), name: "welcome")
    }

    @Test func idleOrb() throws {
        let model = OrbModel()
        let store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: 1)
        let size = model.layout.size
        _ = try render(OrbRootView(model: model, store: store, onClick: {}), size: CGSize(width: size, height: size), name: "orb-idle")
    }

    @Test func resultToast() throws {
        let caption = OrbRootView.resultCaption(JobStore.BatchSummary(
            total: 3, finished: 3, failed: 0, progress: 1,
            outputs: ["a", "b", "c"].map { URL(fileURLWithPath: "/tmp/\($0)-100kb.jpg") },
            inputBytes: 14_200_000, outputBytes: 296_000, message: nil))
        _ = try render(CaptionView(caption: caption).frame(width: FanLayout.captionWidth), size: CGSize(width: 260, height: 90), name: "toast-success")
    }
}

/// A calm dark backdrop so snapshots look like a desktop corner.
private struct Wallpaper: View {
    var scheme: ColorScheme = .dark

    var body: some View {
        if scheme == .dark {
            LinearGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.2), Color(red: 0.06, green: 0.07, blue: 0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            LinearGradient(colors: [Color(red: 0.86, green: 0.89, blue: 0.94), Color(red: 0.72, green: 0.77, blue: 0.85)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}
