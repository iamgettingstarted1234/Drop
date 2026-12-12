// The app itself: menu bar icon and its panel, the corner circle, Finder
// Services, the welcome window on first launch.
//
// Notes:
// - Files can also be dropped straight onto the menu bar icon, see the bottom.
// - There is no visible menu bar, but Cmd-Q, Cmd-, and copy/paste still need a
//   main menu to work, so a hidden one is set up.

import AppKit
import DropCore
import DropUI
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let prefs = Preferences.shared
    private let capabilities = Capabilities.detect()
    private let picker = PickState()
    private lazy var store = JobStore(converter: Converter(capabilities: capabilities), maxConcurrent: prefs.maxConcurrentJobs)
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var orb: OrbController!
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var lastCorner: ScreenCorner?

    var catalog: ActionCatalog {
        ActionCatalog(preferences: prefs.catalogPreferences, capabilities: capabilities)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Drop")
            button.target = self
            button.action = #selector(togglePopover)
            button.toolTip = "Click to choose files, or drop files here"
            // Files dropped on the menu bar icon open the menu with their choices.
            button.window?.registerForDraggedTypes([.fileURL])
            button.window?.delegate = self
        }

        let menu = MenuView(store: store, prefs: prefs, picker: picker, catalog: { [unowned self] in self.catalog },
                            toolsMissing: capabilities.ffmpeg == nil, openSettings: { [unowned self] in self.openSettings() },
                            showHelp: { [unowned self] in self.showWelcome() })
        let hosting = NSHostingController(rootView: menu)
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = true

        orb = OrbController(store: store, prefs: prefs, catalog: { [unowned self] in self.catalog },
                            openMenu: { [unowned self] in self.showPopover() })
        orb.showHelp = { [unowned self] in self.showWelcome() }
        if prefs.showOrb { orb.show() }
        lastCorner = prefs.corner
        NSApp.mainMenu = Self.standardMenu()
        prefs.onChange = { [weak self] in self?.preferencesChanged() }

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        if !UserDefaults.standard.bool(forKey: "hasSeenWelcome") { showWelcome() }
    }

    /// Three steps that explain the app, shown on first launch and from the menu's "?".
    private func showWelcome() {
        popover.performClose(nil)
        if welcomeWindow == nil {
            let view = WelcomeView(
                corner: prefs.corner,
                showMe: { [unowned self] in self.orb.pointOut() },
                done: { [unowned self] in
                    UserDefaults.standard.set(true, forKey: "hasSeenWelcome")
                    self.welcomeWindow?.close()
                    self.orb.pointOut()
                })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Welcome to Drop"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            welcomeWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        handOff(urls.filter(\.isFileURL))
    }

    private func preferencesChanged() {
        store.setMaxConcurrent(prefs.maxConcurrentJobs)
        if prefs.showOrb { orb.show() } else { orb.hide() }
        if prefs.corner != lastCorner {
            lastCorner = prefs.corner
            orb.relayout()
        }
    }

    // MARK: Menu

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func handOff(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        picker.urls = urls
        showPopover()
    }

    private func openSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(prefs: prefs, capabilities: capabilities))
            let window = NSWindow(contentViewController: controller)
            window.title = "Drop Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Finder Services ("Convert with Drop" in the right-click menu)

    @objc func convertWithDrop(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        handOff(urls)
    }
}

// MARK: Dropping files on the menu bar icon

extension AppDelegate: NSWindowDelegate, NSDraggingDestination {
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        statusItem.button?.highlight(true)
        return Self.fileURLs(sender).isEmpty ? [] : .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        statusItem.button?.highlight(false)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        statusItem.button?.highlight(false)
        let urls = Self.fileURLs(sender)
        handOff(urls)
        return !urls.isEmpty
    }

    private static func fileURLs(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

// MARK: Keyboard shortcuts

extension AppDelegate {
    /// A menu bar app shows no main menu, but its windows still need Cmd-Q,
    /// Cmd-W, Cmd-comma and the Edit shortcuts. This menu is never visible.
    static func standardMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        submenu("Drop", [
            NSMenuItem(title: "Settings…", action: #selector(AppDelegate.openSettingsFromMenu), keyEquivalent: ","),
            NSMenuItem(title: "Quit Drop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        submenu("Edit", [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ])
        submenu("Window", [
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
        ])
        return main
    }

    @objc func openSettingsFromMenu() { openSettings() }
}
