// Entry point. Starts the app as a menu bar app: no Dock icon, no main window.

import AppKit

@main
enum DropMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
