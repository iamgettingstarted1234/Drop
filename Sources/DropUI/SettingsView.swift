// The Settings window.

import AppKit
import DropCore
import ServiceManagement
import SwiftUI

public struct SettingsView: View {
    @Bindable var prefs: Preferences
    let capabilities: Capabilities
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    public init(prefs: Preferences, capabilities: Capabilities) {
        self.prefs = prefs
        self.capabilities = capabilities
    }

    public var body: some View {
        Form {
            Section("Drop target") {
                Toggle("Show the drop target in a screen corner", isOn: $prefs.showOrb)
                Picker("Corner", selection: $prefs.corner) {
                    ForEach(ScreenCorner.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!prefs.showOrb)
            }

            Section("Results") {
                Picker("Save to", selection: Binding(
                    get: { prefs.outputFolderPath == nil ? 0 : 1 },
                    set: { if $0 == 0 { prefs.outputFolderPath = nil } else { chooseFolder() } }
                )) {
                    Text("Next to the original").tag(0)
                    Text(prefs.outputFolderPath.map { ($0 as NSString).lastPathComponent } ?? "Folder…").tag(1)
                }
                Toggle("Remove location and camera data from images", isOn: $prefs.stripMetadata)
                Stepper("Files at once: \(prefs.maxConcurrentJobs)", value: $prefs.maxConcurrentJobs, in: 1...16)
            }

            Section {
                SizeListField(title: "Image sizes", values: $prefs.imageSizeTargets, format: ByteFormat.target, parse: ByteFormat.parse)
                SizeListField(title: "Video sizes", values: $prefs.videoSizeTargets, format: ByteFormat.target, parse: ByteFormat.parse)
                SizeListField(title: "Image widths", values: $prefs.imageResizeTargets, format: { "\($0)" }, parse: { Int($0) })
            } header: {
                Text("Wheel presets")
            } footer: {
                Text("Comma separated, for example 100 KB, 2 MB.").font(.caption).foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.orange) }
                LabeledContent("ffmpeg", value: capabilities.ffmpeg?.ffmpeg.path ?? "Not installed (brew install ffmpeg)")
                if let ff = capabilities.ffmpeg {
                    LabeledContent("Hardware encoding", value: ff.has("hevc_videotoolbox") ? "VideoToolbox" : "Off")
                }
                LabeledContent("Command line", value: "drop (see README)")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { prefs.outputFolderPath = url.path }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Could not change: \(error.localizedDescription). Move Drop to Applications first."
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Edits a list of numbers as comma-separated text, keeping it while typing.
private struct SizeListField: View {
    let title: String
    @Binding var values: [Int]
    let format: (Int) -> String
    let parse: (String) -> Int?
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .onAppear { text = values.map(format).joined(separator: ", ") }
            .onSubmit(commit)
            .onDisappear(perform: commit)
    }

    private func commit() {
        let parsed = text.split(separator: ",").compactMap { parse(String($0).trimmingCharacters(in: .whitespaces)) }
        if !parsed.isEmpty { values = Array(parsed.prefix(5)) }
        text = values.map(format).joined(separator: ", ")
    }
}
