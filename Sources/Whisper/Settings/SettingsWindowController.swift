import AppKit
import SwiftUI

/// Owns the main VType window. Menu-bar apps cannot rely on the Settings
/// scene to appear when the app is opened from Applications.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(coordinator: Coordinator, pane: String) {
        SettingsNavigation.open(pane)
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "VType"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 860, height: 620)
            window.center()
            window.contentView = NSHostingView(
                rootView: SettingsView(coordinator: coordinator)
                    .frame(minWidth: 860, minHeight: 620)
                    .floatingWindow()
            )
            self.window = window
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible == true }
}
