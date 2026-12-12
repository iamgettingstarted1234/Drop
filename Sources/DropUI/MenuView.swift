// The panel you get by clicking the menu bar icon: drop area, file picker,
// the list of options, and the jobs that are running or just finished.

import AppKit
import Observation
import DropCore
import SwiftUI

/// Files handed to the menu from Finder Services, "Open With" or the file picker.
@MainActor @Observable
public final class PickState {
    public init() {}
    public var urls: [URL] = []
}

public struct MenuView: View {
    let store: JobStore
    let prefs: Preferences
    let picker: PickState
    let catalog: () -> ActionCatalog
    let toolsMissing: Bool
    let openSettings: () -> Void
    let showHelp: () -> Void

    @State private var targeted = false

    public init(store: JobStore, prefs: Preferences, picker: PickState, catalog: @escaping () -> ActionCatalog,
                toolsMissing: Bool, openSettings: @escaping () -> Void, showHelp: @escaping () -> Void = {}) {
        self.store = store
        self.prefs = prefs
        self.picker = picker
        self.catalog = catalog
        self.toolsMissing = toolsMissing
        self.openSettings = openSettings
        self.showHelp = showHelp
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Drop").font(.headline)
                Spacer()
                Group {
                    Button { prefs.showOrb.toggle() } label: {
                        Label(prefs.showOrb ? "Hide the corner circle" : "Show the corner circle",
                              systemImage: prefs.showOrb ? "eye.slash" : "eye")
                    }
                    .help(prefs.showOrb ? "Hide the corner circle" : "Show the corner circle")
                    Button(action: showHelp) { Label("How to use Drop", systemImage: "questionmark.circle") }
                        .help("How to use Drop")
                    Button(action: openSettings) { Label("Settings", systemImage: "gearshape") }
                        .help("Settings")
                        .keyboardShortcut(",", modifiers: .command)
                    Button { NSApp.terminate(nil) } label: { Label("Quit Drop", systemImage: "power") }
                        .help("Quit Drop")
                        .keyboardShortcut("q", modifiers: .command)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minWidth: 26, minHeight: 26)
                .contentShape(Rectangle())
            }

            if picker.urls.isEmpty {
                dropZone
            } else {
                ActionGrid(urls: picker.urls, actions: catalog().actions(for: picker.urls)) { action in
                    store.submit(action, urls: picker.urls, options: prefs.conversionOptions)
                    picker.urls = []
                } cancel: {
                    picker.urls = []
                }
            }

            if toolsMissing {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Video and sound need a free helper called ffmpeg.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("brew install ffmpeg")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("brew install ffmpeg", forType: .string)
                        }
                        .controlSize(.small)
                        Link("What's this?", destination: URL(string: "https://brew.sh")!)
                            .font(.caption)
                    }
                    Text("Paste it into Terminal, then reopen Drop.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if !store.jobs.isEmpty {
                HStack {
                    Text("Activity").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Clear") { store.clearFinished() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.jobs) { job in
                            JobRow(job: job, cancel: { store.cancel(job.id) })
                                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.3, bounce: 0.15), value: store.jobs.map(\.id))
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private var dropZone: some View {
        Button(action: chooseFiles) { dropZoneLabel }
            .buttonStyle(.plain)
            .keyboardShortcut("o", modifiers: .command)
            .accessibilityLabel("Choose files to convert")
            .accessibilityHint("Or drop files here")
    }

    private var dropZoneLabel: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : .secondary)
            Text("Drop files here").font(.callout.weight(.medium))
            Text("or click to choose them").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.accent.opacity(targeted ? 0.08 : 0))
        )
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(targeted ? Theme.accent : Color.secondary.opacity(0.4))
        )
        .scaleEffect(targeted ? 1.015 : 1)
        .animation(.spring(duration: 0.25, bounce: 0.3), value: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            picker.urls = files
            return !files.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { picker.urls = panel.urls }
    }
}

private struct ActionGrid: View {
    let urls: [URL]
    let actions: [Action]
    let run: (Action) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(OrbController.summary(urls)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(.borderless).font(.caption)
            }
            if actions.isEmpty {
                Text("Drop can't change this kind of file yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("What do you want to make?").font(.subheadline.weight(.semibold))
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(actions) { action in ActionRow(action: action) { run(action) } }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
    }
}

private struct ActionRow: View {
    let action: Action
    let run: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: run) {
            HStack(spacing: 10) {
                Image(systemName: action.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.color(for: action.group))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.color(for: action.group).opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.title).font(.system(size: 12.5, weight: .semibold))
                    Text(action.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(hovering ? Theme.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.fade, value: hovering)
    }
}

private struct JobRow: View {
    let job: JobStore.Job
    let cancel: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                status
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(Theme.fade, value: hovering)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if case .done(let result) = job.state, let first = result.outputs.first { NSWorkspace.shared.open(first) }
        }
    }

    @ViewBuilder private var icon: some View {
        switch job.state {
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .skipped: Image(systemName: "equal.circle").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.failure)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .queued:
            Text("\(job.action.title) · waiting").font(.caption).foregroundStyle(.secondary)
        case .running(let progress):
            ProgressView(value: progress).progressViewStyle(.linear).controlSize(.mini)
        case .done(let result):
            Text(resultText(result)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        case .skipped(let message):
            Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(Theme.failure).lineLimit(3).textSelection(.enabled)
        case .cancelled:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch job.state {
        case .queued, .running:
            Button(action: cancel) { Label("Cancel", systemImage: "xmark") }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel")
        case .done(let result):
            Button { NSWorkspace.shared.activateFileViewerSelecting(result.outputs) } label: {
                Label("Show in Finder", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        default:
            EmptyView()
        }
    }

    private func resultText(_ r: ConversionResult) -> String {
        var text = "\(job.action.title) · \(ByteFormat.string(r.inputBytes)) → \(ByteFormat.string(r.outputBytes))"
        if r.savings > 0.005 { text += " (−\(Int((r.savings * 100).rounded()))%)" }
        text += String(format: " · %.1fs", r.elapsed)
        return text
    }
}
