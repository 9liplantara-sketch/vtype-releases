import AppKit
import SwiftUI

@main
struct WhisperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = Coordinator()

    init() {
        GroqFormatterComparison.runIfRequested()
        Task { @MainActor in
            await RelaySession.shared.restoreIfNeeded()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(coordinator: coordinator)
        } label: {
            MenuBarLabel(state: coordinator.state)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(coordinator: coordinator)
                .frame(width: 980, height: 740)
                .floatingWindow()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("設定") { MainWindow.show(pane: "general") }
                    .keyboardShortcut(",")
            }
        }
    }
}

/// Menu-bar apps stay out of the Dock, but opening VType from Applications
/// or the menu should bring the existing settings window forward.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var coordinator: Coordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            // Fn belongs to the dictation tap. If it also reaches a focused
            // window, AppKit plays the system alert beep.
            if event.keyCode == 63 { return nil }
            return event
        }
        guard !Self.launchedAtLogin else { return }
        guard UserDefaults.standard.bool(forKey: PrefKey.setupCompleted) else { return }
        DispatchQueue.main.async {
            MainWindow.show(pane: "history")
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !UserDefaults.standard.bool(forKey: PrefKey.setupCompleted) {
            return true
        }
        MainWindow.show(pane: "history")
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication,
              let descriptor = event.paramDescriptor(forKeyword: keyAEPropData) else { return false }
        return descriptor.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

enum MainWindow {
    static func show(pane: String, attempt: Int = 0) {
        Task { @MainActor in
            guard let coordinator = AppDelegate.coordinator else {
                guard attempt < 20 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    show(pane: pane, attempt: attempt + 1)
                }
                return
            }
            SettingsWindowController.shared.show(coordinator: coordinator, pane: pane)
        }
    }
}
