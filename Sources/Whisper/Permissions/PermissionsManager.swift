import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import Speech

/// Tracks and requests the three permissions the app needs:
/// - Microphone (recording)
/// - Accessibility (synthesizing Cmd+V paste, and an active fn event tap)
/// - Input Monitoring (observing the fn/Globe key via a CGEventTap)
@MainActor
final class PermissionsManager: ObservableObject {
    @Published var microphoneAuthorized = false
    @Published var accessibilityTrusted = false
    @Published var inputMonitoringGranted = false
    @Published var inputMonitoringStatus: InputMonitoringAccess.Status = .unknown
    /// Shown after a request that did not finish inside the system prompt.
    @Published var inputMonitoringHelpVisible = false
    @Published var inputMonitoringNeedsRelaunch = false
    @Published var speechRecognitionAuthorized = false
    @Published var onDeviceSpeechAvailable = false

    private var pollTimer: Timer?
    private var requestInFlight = false

    func refresh() {
        microphoneAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        accessibilityTrusted = AXIsProcessTrusted()
        inputMonitoringStatus = InputMonitoringAccess.currentStatus()
        inputMonitoringGranted = inputMonitoringStatus == .granted
        speechRecognitionAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        onDeviceSpeechAvailable = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))?.supportsOnDeviceRecognition == true
        if inputMonitoringGranted {
            inputMonitoringHelpVisible = false
        }
    }

    /// Grants happen in System Settings (out of process), so poll while the
    /// Permissions UI is visible and whenever the app is reactivated.
    func startMonitoring() {
        refresh()
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(appBecameActive),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appBecameActive),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(
            self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func appBecameActive() { refresh() }

    /// Clears this app's TCC grants (equivalent to `tccutil reset … <bundle id>`)
    /// then relaunches, so the user can re-grant from a clean slate. Useful when a
    /// toggle won't stick due to stale entries from earlier builds.
    func resetAndRelaunch() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.looped.whisper"
        for service in ["Accessibility", "ListenEvent", "Microphone"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, bundleID]
            try? process.run()
            process.waitUntilExit()
        }
        quitAndRelaunch()
    }

    /// Accessibility & Input Monitoring grants only take effect in a fresh
    /// process — quit and relaunch so the event tap / paste actually work.
    func quitAndRelaunch() {
        let path = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.8; open \"\(path)\""]
        try? process.run()
        NSApp.terminate(nil)
    }

    func requestMicrophone() {
        // LSUIElement apps do not come forward on their own. The system
        // microphone prompt is skipped or hidden unless this process is active.
        NSApp.activate(ignoringOtherApps: true)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            refresh()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .denied, .restricted:
            openMicrophoneSettings()
            refresh()
        @unknown default:
            openMicrophoneSettings()
            refresh()
        }
    }

    func requestSpeechRecognition() {
        NSApp.activate(ignoringOtherApps: true)
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            refresh()
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        default:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                NSWorkspace.shared.open(url)
            }
            refresh()
        }
    }

    /// Triggers the system Accessibility prompt (shown once per launch).
    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        refresh()
    }

    /// Ask macOS for Input Monitoring. The system prompt appears only once,
    /// and menu-bar apps often never see it, so setup always follows up with
    /// the Input Monitoring pane when the grant is still missing.
    func requestInputMonitoring() {
        beginInputMonitoringSetup(openSettingsIfNeeded: false)
    }

    func beginInputMonitoringSetup(openSettingsIfNeeded: Bool = true) {
        NSApp.activate(ignoringOtherApps: true)
        refresh()
        if inputMonitoringGranted { return }
        guard !requestInFlight else { return }
        requestInFlight = true

        _ = InputMonitoringAccess.request()
        refresh()
        if inputMonitoringGranted {
            requestInFlight = false
            return
        }

        if openSettingsIfNeeded {
            inputMonitoringHelpVisible = true
            openInputMonitoringSettings()
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self.refresh()
            if !self.inputMonitoringGranted && openSettingsIfNeeded {
                self.inputMonitoringHelpVisible = true
                self.openInputMonitoringSettings()
            }
            self.requestInFlight = false
        }
    }

    /// After System Settings shows the grant, the current process may still
    /// be unable to create the Fn tap. Relaunch once so the new grant applies.
    func relaunchIfNeededForInputMonitoring(tapIsActive: Bool) {
        refresh()
        guard inputMonitoringGranted, !tapIsActive else {
            if tapIsActive {
                inputMonitoringNeedsRelaunch = false
                UserDefaults.standard.set(false, forKey: PrefKey.inputMonitoringRelaunched)
            }
            return
        }
        inputMonitoringNeedsRelaunch = true
        guard !UserDefaults.standard.bool(forKey: PrefKey.inputMonitoringRelaunched) else { return }
        UserDefaults.standard.set(true, forKey: PrefKey.inputMonitoringRelaunched)
        quitAndRelaunch()
    }

    /// Clears only this app's Input Monitoring record. A previous grant can
    /// stay marked allowed while still naming an old build hash, so the
    /// current signed app is refused and macOS shows no new prompt.
    /// Microphone and Accessibility are left unchanged.
    func resetInputMonitoringOnly() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.looped.whisper"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "ListenEvent", bundleID]
        try? process.run()
        process.waitUntilExit()
        refresh()
    }

    /// Reset this app's stale Input Monitoring record, ask macOS again, then
    /// relaunch so the new grant can take effect. Other permissions stay.
    func repairInputMonitoring() {
        resetInputMonitoringOnly()
        beginInputMonitoringSetup()
        quitAndRelaunch()
    }

    // Deep links into the relevant System Settings panes.
    // These two open with a guide on the Settings window: the app as a tile
    // to drag into the list.
    func openAccessibilitySettings() {
        PermissionGuide.shared.show(.accessibility)
    }
    func openInputMonitoringSettings() {
        PermissionGuide.shared.show(.inputMonitoring)
    }
    func openMicrophoneSettings() {
        PermissionGuide.openPrivacyPane("Privacy_Microphone")
    }
    func openKeyboardSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    private func open(_ urlString: String) {
        if let url = URL(string: urlString) { NSWorkspace.shared.open(url) }
    }
}
