// The corner circle. Owns its window and everything that happens to it:
// noticing a drag, opening the fan, running the pick, moving the circle,
// and letting clicks through to whatever is underneath.
//
// Notes:
// - Drags are noticed with a global mouse monitor, which needs no permission.
// - The window is a non-activating panel, so using it never steals focus.

import AppKit
import Observation
import DropCore
import SwiftUI
import UniformTypeIdentifiers

/// What the orb is showing right now.
@MainActor @Observable
final class OrbModel {
    enum Phase: Equatable {
        case idle
        /// A file drag is happening somewhere on screen.
        case armed
        /// Files are over the orb and the fan is open.
        case choosing
        case working(UUID)
        case finished(UUID)
    }

    var phase: Phase = .idle
    var layout = FanLayout.idle(corner: .bottomRight)
    var actions: [Action] = []
    var hovered: Int?
    var overOrb = false
    var dragSummary = ""
    var revealed = false
    var mouseInside = false
    /// The files were let go on the orb: the choices stay open to be clicked.
    var picking = false
    /// Nothing to offer because video or audio needs ffmpeg, which is missing.
    var needsFFmpeg = false
}

/// Owns the floating orb window and turns drags onto it into jobs.
@MainActor
public final class OrbController {
    let model = OrbModel()
    private let store: JobStore
    private let prefs: Preferences
    private let catalog: () -> ActionCatalog
    /// Opens the welcome window; set by the app.
    public var showHelp: () -> Void = {}
    private let openMenu: () -> Void
    private var panel: NSPanel?
    private var dropView: DropView?
    private var monitors: [Any] = []
    private var dragBaseline = 0
    private var draggedURLs: [URL] = []
    private var finishTask: Task<Void, Never>?

    public init(store: JobStore, prefs: Preferences, catalog: @escaping () -> ActionCatalog, openMenu: @escaping () -> Void) {
        self.store = store
        self.prefs = prefs
        self.catalog = catalog
        self.openMenu = openMenu
    }

    // MARK: Window

    public func show() {
        if panel == nil { build() }
        model.layout = .idle(corner: prefs.corner)
        applyFrame()
        panel?.orderFrontRegardless()
        installMonitors()
    }

    /// Lights the target up for a few seconds so a new user can find it.
    public func pointOut() {
        show()
        guard model.phase == .idle else { return }
        shrinkTask?.cancel()
        model.layout = .landing(corner: prefs.corner)
        applyFrame()
        withAnimation(.spring(duration: 0.34, bounce: 0.3)) { model.phase = .armed }
        finishTask?.cancel()
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.model.phase == .armed else { return }
            withAnimation(Theme.fold) { self.model.phase = .idle }
            self.shrinkAfterFade(to: .idle(corner: self.prefs.corner))
        }
    }

    public func hide() {
        panel?.orderOut(nil)
        removeMonitors()
    }

    /// Re-anchors after a corner change or a display change.
    public func relayout() {
        guard panel?.isVisible == true else { return }
        model.layout = FanLayout(count: model.phase == .choosing ? model.actions.count : 0, corner: prefs.corner)
        if model.phase == .idle { model.layout = .idle(corner: prefs.corner) }
        if model.phase == .armed { model.layout = .landing(corner: prefs.corner) }
        applyFrame()
    }

    private func build() {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true

        let dropView = DropView(controller: self)
        let hosting = FirstMouseHostingView(rootView: OrbRootView(
            model: model, store: store,
            onClick: { [weak self] in self?.orbClicked() },
            onPick: { [weak self] index in self?.pick(index) },
            onMove: { [weak self] ended in self?.moveOrb(ended: ended) },
            orbMenu: orbMenu()
        ))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        dropView.addSubview(hosting)
        hosting.unregisterDraggedTypes()
        panel.contentView = dropView
        self.panel = panel
        self.dropView = dropView

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    /// The display the user last dragged the orb to; the main display otherwise.
    private var orbScreen: NSScreen?

    private func orbCenter() -> CGPoint {
        let screen = orbScreen.flatMap { s in NSScreen.screens.first { $0 == s } } ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let offset = FanLayout.inset - 6
        let corner = prefs.corner
        return CGPoint(x: corner.isRight ? frame.maxX - offset : frame.minX + offset,
                       y: corner.isTop ? frame.maxY - offset : frame.minY + offset)
    }

    private func applyFrame() {
        guard let panel else { return }
        let frame = model.layout.windowFrame(orbCenter: orbCenter())
        panel.setFrame(frame, display: true)
        dropView?.subviews.first?.frame = CGRect(origin: .zero, size: frame.size)
        updateClickThrough()
    }

    // MARK: Staying out of the way

    /// The orb's centre on screen, from the window's real position (it moves
    /// while being dragged).
    private func currentOrbCenter() -> CGPoint? {
        guard let panel else { return nil }
        let anchor = model.layout.anchor
        return CGPoint(x: panel.frame.minX + anchor.x, y: panel.frame.maxY - anchor.y)
    }

    /// Clicks go to whatever is under the window, except on the orb itself.
    /// While files are being dragged or the choices are open, the window takes
    /// everything, because that is where the drop and the click have to land.
    func updateClickThrough() {
        guard let panel else { return }
        // Idle, the window hugs the circle, so it can always take clicks.
        // Working or showing a result, the window is fan-sized: track the
        // pointer (a few times a second, only for those seconds) so clicks
        // beside the circle still reach the app underneath.
        let tracking: Bool
        let busy: Bool
        switch model.phase {
        case .armed, .choosing: busy = true; tracking = false
        case .idle: busy = true; tracking = false
        case .working, .finished: busy = moveStart != nil || model.picking; tracking = true
        }
        if tracking, clickThroughTask == nil {
            clickThroughTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    self?.updateClickThrough()
                }
            }
        } else if !tracking, let task = clickThroughTask {
            task.cancel()
            clickThroughTask = nil
        }
        var overOrb = false
        if let center = currentOrbCenter() {
            let mouse = NSEvent.mouseLocation
            overOrb = hypot(mouse.x - center.x, mouse.y - center.y) <= FanLayout.orbDiameter / 2 + 4
        }
        panel.ignoresMouseEvents = !(busy || overOrb)
        // Idle hover comes from SwiftUI; while tracking it comes from here,
        // because an ignoring window gets no hover events.
        if tracking, model.mouseInside != overOrb {
            withAnimation(Theme.fade) { model.mouseInside = overOrb }
        }
    }

    private var clickThroughTask: Task<Void, Never>?

    // MARK: Moving the orb

    private var moveStart: (mouse: CGPoint, origin: CGPoint)?

    /// Follows the pointer while the orb is dragged; on release it springs to
    /// the nearest corner of whichever display it was let go on, and stays there.
    func moveOrb(ended: Bool) {
        guard let panel else { return }
        switch model.phase {
        case .idle, .finished, .working: break
        case .armed, .choosing: return
        }
        let mouse = NSEvent.mouseLocation
        if moveStart == nil {
            moveStart = (mouse, panel.frame.origin)
            finishTask?.cancel()
            updateClickThrough()
        }
        guard let start = moveStart else { return }
        if !ended {
            panel.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                         y: start.origin.y + mouse.y - start.mouse.y))
            return
        }
        moveStart = nil
        guard let center = currentOrbCenter() else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? panel.frame
        let corner: ScreenCorner = switch (center.x > visible.midX, center.y > visible.midY) {
        case (true, true): .topRight
        case (false, true): .topLeft
        case (true, false): .bottomRight
        case (false, false): .bottomLeft
        }
        orbScreen = screen
        let target = FanLayout.idle(corner: corner)
        model.layout = target
        let offset = FanLayout.inset - 6
        let orb = CGPoint(x: corner.isRight ? visible.maxX - offset : visible.minX + offset,
                          y: corner.isTop ? visible.maxY - offset : visible.minY + offset)
        let frame = target.windowFrame(orbCenter: orb)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.05)
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.prefs.corner != corner { self.prefs.corner = corner } else { self.applyFrame() }
                self.rebuildMenu()
            }
        }
    }

    // MARK: Drag lifecycle (called by DropView)

    func dragEntered(urls: [URL]) -> Bool {
        let actions = catalog().actions(for: urls)
        draggedURLs = urls
        finishTask?.cancel()
        shrinkTask?.cancel()
        model.actions = actions
        let catalogNow = catalog()
        model.needsFFmpeg = actions.isEmpty && catalogNow.capabilities.ffmpeg == nil
            && urls.contains { [.video, .audio].contains(FileKind.of($0)) }
        model.hovered = nil
        model.overOrb = true
        model.dragSummary = Self.summary(urls)
        model.revealed = false
        model.picking = false
        model.phase = .choosing
        model.layout = FanLayout(count: actions.count, corner: prefs.corner)
        applyFrame()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { model.revealed = true }
        return !actions.isEmpty
    }

    func dragMoved(to point: CGPoint) {
        let index = model.layout.chip(at: point)
        let overOrb = hypot(point.x - model.layout.anchor.x, point.y - model.layout.anchor.y) < FanLayout.orbDiameter / 2 + 8
        if index != model.hovered {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { model.hovered = index }
            if index != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        model.overOrb = overOrb
    }

    func dragExited() {
        guard !model.picking else { return }
        collapse()
    }

    /// Dropping on a choice starts it. Dropping anywhere else in the fan keeps
    /// the choices open so they can be clicked: nobody has to aim precisely.
    func drop(promises: [NSFilePromiseReceiver]) -> Bool {
        guard !model.actions.isEmpty else {
            collapse()
            return false
        }
        if let index = model.hovered, model.actions.indices.contains(index) {
            let action = model.actions[index]
            if promises.isEmpty {
                start(action, urls: draggedURLs)
            } else {
                receive(promises) { [weak self] urls in self?.start(action, urls: urls) }
            }
            return true
        }
        if !promises.isEmpty {
            receive(promises) { [weak self] urls in self?.draggedURLs = urls }
        }
        withAnimation(Theme.fade) {
            model.picking = true
            model.hovered = nil
            model.overOrb = false
        }
        return true
    }

    /// A choice clicked while the fan is waiting for one.
    func pick(_ index: Int) {
        guard model.picking, model.actions.indices.contains(index) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        start(model.actions[index], urls: draggedURLs)
    }

    private func start(_ action: Action, urls: [URL]) {
        guard !urls.isEmpty else {
            NSSound.beep()  // Every promised file failed to arrive.
            collapse()
            return
        }
        let batch = store.submit(action, urls: urls, options: prefs.conversionOptions)
        Self.announce("Working on it")
        model.picking = false
        model.phase = .working(batch)
        defer { updateClickThrough() }
        model.revealed = false
        model.hovered = nil
        shrinkAfterFade(to: FanLayout(count: 0, corner: prefs.corner))
        watch(batch)
    }

    private func collapse() {
        model.picking = false
        model.revealed = false
        model.hovered = nil
        model.phase = .idle
        shrinkAfterFade(to: .idle(corner: prefs.corner))
    }

    private var shrinkTask: Task<Void, Never>?

    private func shrinkAfterFade(to layout: FanLayout) {
        shrinkTask?.cancel()
        shrinkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self, self.model.phase != .choosing else { return }
            self.model.layout = layout
            self.applyFrame()
        }
    }

    /// Follows a batch until it finishes, then shows the result for a few seconds.
    private func watch(_ batch: UUID) {
        withObservationTracking {
            _ = store.jobs
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.model.phase == .working(batch) else { return }
                if self.store.summary(of: batch).isComplete {
                    self.finish(batch)
                } else {
                    self.watch(batch)
                }
            }
        }
    }

    private func finish(_ batch: UUID) {
        model.phase = .finished(batch)
        updateClickThrough()
        let summary = store.summary(of: batch)
        let caption = OrbRootView.resultCaption(summary)
        Self.announce([caption.title, caption.detail].filter { !$0.isEmpty }.joined(separator: ". "))
        NSHapticFeedbackManager.defaultPerformer.perform(summary.failed > 0 ? .generic : .levelChange, performanceTime: .now)
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(summary.failed > 0 ? 6 : 4))
            guard !Task.isCancelled, let self, self.model.phase == .finished(batch) else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.collapse() }
        }
    }

    private func orbMenu() -> OrbMenu {
        OrbMenu(
            corner: prefs.corner,
            move: { [weak self] corner in self?.prefs.corner = corner; self?.rebuildMenu() },
            hide: { [weak self] in self?.prefs.showOrb = false },
            openMenu: { [weak self] in self?.openMenu() },
            help: { [weak self] in self?.showHelp() }
        )
    }

    /// Refreshes the checkmark in the right-click menu after the corner changes.
    private func rebuildMenu() {
        guard let hosting = dropView?.subviews.first as? FirstMouseHostingView<OrbRootView> else { return }
        hosting.rootView.orbMenu = orbMenu()
    }

    /// Reads a short status aloud to VoiceOver users.
    static func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func orbClicked() {
        if model.picking {
            withAnimation(Theme.fold) { collapse() }
            return
        }
        if case .finished(let batch) = model.phase {
            let outputs = store.summary(of: batch).outputs
            if !outputs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(outputs)
                collapse()
                return
            }
        }
        openMenu()
    }

    // MARK: File promises (Photos, Mail, browsers)

    private func receive(_ promises: [NSFilePromiseReceiver], completion: @escaping @MainActor ([URL]) -> Void) {
        let base = prefs.conversionOptions.outputDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Drop")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let collector = PromiseCollector(expected: promises.count, completion: completion)
        let queue = OperationQueue()
        for (index, promise) in promises.enumerated() {
            promise.receivePromisedFiles(atDestination: base, options: [:], operationQueue: queue) { url, error in
                collector.add(error == nil ? url : nil, at: index)
            }
        }
    }

    // MARK: Global drag detection

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handleGlobal(type) }
        }) {
            monitors.append(monitor)
        }
        // Pointer movement decides whether clicks reach the orb or pass through.
        // Global events cover other apps; local ones cover our own window.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateClickThrough() }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateClickThrough() }
            return event
        }) {
            monitors.append(monitor)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handleGlobal(_ type: NSEvent.EventType) {
        let pasteboard = NSPasteboard(name: .drag)
        switch type {
        case .leftMouseDown:
            dragBaseline = pasteboard.changeCount
            // A click anywhere else closes choices that were waiting to be picked.
            if model.picking { withAnimation(Theme.fold) { collapse() } }
        case .leftMouseDragged:
            guard model.phase == .idle, pasteboard.changeCount != dragBaseline else { return }
            let types = pasteboard.types ?? []
            let promiseTypes = Set(NSFilePromiseReceiver.readableDraggedTypes)
            if types.contains(.fileURL) || types.contains(where: { promiseTypes.contains($0.rawValue) }) {
                // Grow into a big landing zone, so the target is easy to hit.
                shrinkTask?.cancel()
                model.layout = .landing(corner: prefs.corner)
                applyFrame()
                withAnimation(.spring(duration: 0.34, bounce: 0.3)) { model.phase = .armed }
            }
        case .leftMouseUp:
            if model.phase == .armed {
                withAnimation(Theme.fold) { model.phase = .idle }
                shrinkAfterFade(to: .idle(corner: prefs.corner))
            }
        default:
            break
        }
    }

    static func summary(_ urls: [URL]) -> String {
        let bytes = urls.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        let name = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        return bytes > 0 ? "\(name) · \(ByteFormat.string(bytes))" : name
    }
}

/// Collects file-promise results from a background queue and reports once,
/// in the order the files were dragged (promises finish in any order, and
/// Combine PDF or Join Audio depend on it).
private final class PromiseCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [URL?]
    private var answered: [Bool]
    private var remaining: Int
    private let completion: @MainActor ([URL]) -> Void

    init(expected: Int, completion: @escaping @MainActor ([URL]) -> Void) {
        slots = Array(repeating: nil, count: expected)
        answered = Array(repeating: false, count: expected)
        remaining = expected
        self.completion = completion
    }

    func add(_ url: URL?, at index: Int) {
        lock.lock()
        guard index < slots.count, !answered[index] else { lock.unlock(); return }
        answered[index] = true
        slots[index] = url
        remaining -= 1
        let done = remaining == 0
        let result = slots.compactMap { $0 }
        lock.unlock()
        if done {
            let completion = self.completion
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }
}

/// The panel's content view. It is the drag destination, so SwiftUI only draws.
final class DropView: NSView {
    private weak var controller: OrbController?

    init(controller: OrbController) {
        self.controller = controller
        super.init(frame: .zero)
        var types: [NSPasteboard.PasteboardType] = [.fileURL]
        types += NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(types)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = Self.urls(from: sender)
        guard let controller, !urls.isEmpty else { return [] }
        return controller.dragEntered(urls: urls) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller?.dragMoved(to: convert(sender.draggingLocation, from: nil))
        return controller?.model.hovered == nil ? .generic : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        controller?.dragExited()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.dragMoved(to: convert(sender.draggingLocation, from: nil))
        let hasFiles = !(sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []).isEmpty
        let promises = hasFiles ? [] : (sender.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [])
        return controller?.drop(promises: promises) ?? false
    }

    /// Real file URLs, or placeholder URLs with the right extension for file promises,
    /// so the catalog can pick actions before the files exist.
    static func urls(from sender: NSDraggingInfo) -> [URL] {
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls
        }
        let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        return promises.enumerated().map { index, promise in
            let ext = promise.fileTypes.first.flatMap { UTType($0)?.preferredFilenameExtension } ?? "dat"
            return FileManager.default.temporaryDirectory.appendingPathComponent("promised-\(index).\(ext)")
        }
    }
}

/// Lets clicks reach SwiftUI in a panel that never becomes key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
