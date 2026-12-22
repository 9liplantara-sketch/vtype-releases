import Foundation
import SwiftUI
import AVFoundation
import AppKit

/// Orchestrates the full capture pipeline:
/// record → transcribe → (language repair) → clipboard/paste.
@MainActor
final class Coordinator: ObservableObject {
    let state: AppState
    let permissions: PermissionsManager
    let loginItem: LoginItemManager
    let vocabulary: VocabularyStore
    let quickActions: QuickActionStore
    let style: StyleStore
    let learner: StyleLearner
    let models: ModelManager
    let audioDevices: AudioDeviceManager
    let updateChecker: UpdateChecker
    let history: DictationHistory
    let pendingHistory: PendingDictationStore
    let corrections: CorrectionStore

    private let recorder = AudioRecorder()
    private let transcription = TranscriptionService()
    private let archive = RecordingArchive()
    private let hud = RecordingHUDController()
    private var hotkeys: HotkeyManager?
    private let fnMonitor = FnKeyMonitor()
    private var recordingTicker: Timer?
    private var currentSession: RecordingArchive.Session?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var personalLaunchObserver: NSObjectProtocol?
    private var personalTerminateObserver: NSObjectProtocol?
    /// Verification builds pause Fn while personal VType is running.
    private(set) var fnPausedForPersonalVType = false
    /// First-run setup listens for one Fn press without starting dictation.
    var setupFnTestActive = false
    @Published var setupFnDetected = false

    var fnTapIsActive: Bool { fnMonitor.isTapActive }

    private var escMonitorGlobal: Any?
    private var escMonitorLocal: Any?
    // The app the user was dictating into, captured the moment recording
    // starts. Re-activated right before every paste/type — transcription
    // (and optional language detection / AI rewrite) can take long enough
    // for focus to drift elsewhere before delivery, which otherwise sends
    // the keystrokes to whatever happens to be frontmost at that later
    // moment instead of the app the user was actually looking at.
    private var targetApp: NSRunningApplication?
    // Whether quick actions are armed for this recording: the configured
    // modifier was held the moment recording started (or none is required).
    private var quickActionsArmed = false
    // Holding the modifier is an explicit mode switch into action mode: if no
    // action matches, nothing is pasted (the transcript goes to the clipboard
    // instead). Only ever true when a modifier is configured — "Always active"
    // must keep falling through to paste or dictation would break.
    private var quickActionsForced = false
    // The last app that wasn't us, updated continuously. Deliberately separate
    // from `targetApp`: this one moves as the user switches apps, so it must
    // never be read at delivery time — only when *starting* an action from our
    // own menu, where the frontmost app is already us.
    private var lastFrontmostApp: NSRunningApplication?
    // Selection rewrite: the copy runs concurrently with recording so the mic
    // is live before the user starts speaking. Held here so the pipeline tail
    // can await whatever the copy produced.
    private var selectionTask: Task<String, Error>?
    private var selectionRewriteActive = false
    private var frontmostObserver: NSObjectProtocol?
    // When the current recording began, to tell a deliberate hold from a key
    // that was only brushed.
    private var recordingStartedAt: Date?
    /// Used to notice a capture that stopped delivering buffers after a device change.
    private var lastCapturedSampleCount = 0
    private var lastCaptureGrowthAt = Date()
    // The key is up and the recorder is running out its tail. Nothing else may
    // end or restart the recording until that finishes.
    private var stopping = false
    // Held while recording so the Mac doesn't idle to sleep mid-dictation.
    private var sleepGuard: NSObjectProtocol?
    private var pipelineStopStarted: Date?
    private var pipelineFinalizeSeconds: Double = 0
    private var currentHistoryID: UUID?
    /// Recovery writes the recognized text to history and leaves pasting to the user.
    private var recoveryStoresHistoryOnly = false
    /// Set when an automatic rate-limit retry waited before succeeding.
    private var automaticRetryDelayedDelivery = false
    private var rateLimitRetryCount = 0
    /// The current dictation used on-device Apple recognition after Groq failed.
    private var usedOnDeviceRecognition = false
    /// Formatting was refused because of the monthly budget or a disabled account.
    private var formattingBlockedByPolicy = false

    /// A hold shorter than this was a slip, not a dictation.
    nonisolated static let minimumHold: TimeInterval = 0.3

    init() {
        // Install crash handlers as early as possible so we catch failures during
        // the rest of startup too. Purely local; nothing is sent anywhere.
        CrashReporter.install()
        let state = AppState()
        self.state = state
        permissions = PermissionsManager()
        loginItem = LoginItemManager()
        vocabulary = VocabularyStore()
        quickActions = QuickActionStore()
        style = StyleStore()
        learner = StyleLearner()
        models = ModelManager()
        audioDevices = AudioDeviceManager()
        updateChecker = UpdateChecker()
        pendingHistory = PendingDictationStore()
        history = DictationHistory(pending: pendingHistory)
        corrections = CorrectionStore()
        bootstrap()
    }

    func bootstrap() {
        // Before registerDefaults: the migration detects "never configured" by
        // an absent value, which registering defaults would paper over.
        DefaultPref.migrateLegacyAIConfig()
        DefaultPref.migrateRetiredSettings()
        DefaultPref.migratePrototypeDefaults()
        DefaultPref.migrateGroqFormattingDefault()
        DefaultPref.migrateFnToggleDefault()
        if AppPaths.isLab { DefaultPref.migrateQuietSounds() }
        DefaultPref.registerDefaults()
        if AppPaths.isLab { DefaultPref.pinLabSharedAPI() }
        AppDelegate.coordinator = self
        permissions.refresh()
        loginItem.refresh()
        HotkeyManager.installDefaultShortcutsIfNeeded()
        hotkeys = HotkeyManager(coordinator: self)
        hotkeys?.register()
        hud.onStop = { [weak self] in self?.endRecording() }
        hud.onRetry = { [weak self] in self?.recoverLatestRecording() }
        hud.onOpenHistory = { [weak self] in
            self?.hud.hide()
            MainWindow.show(pane: "history")
        }
        hud.onCopy = { [weak self] in self?.copyLatestRecognizedText() }
        configureFnMonitor()
        observePersonalVTypeForFnConflict()
        observeFrontmostApp()
        preloadModelInBackground()
        LabSparkleUpdater.shared.startIfNeeded()
        checkForUpdatesInBackground()
        state.hasPendingCrashLogs = CrashReporter.hasPendingLogs()
        CloudHistoryMode.pinLocalOnlyUntilCloudSyncExists()
        history.purgeExpired()
        pendingHistory.dropCompletedLocalOnlyLeftovers()
        SheetsHistorySync.shared.restorePending(pendingHistory.entries)
        SheetsHistorySync.shared.refreshStatus()
        archive.pruneExpired()
        observeSleep()
        offerPendingRecordings()
        SetupWindowController.shared.showIfNeeded(coordinator: self)
    }

    /// Tracks the last app that wasn't us, for the menu path only — opening our
    /// menu makes *us* frontmost, so by the time the menu item fires there is
    /// nothing useful to read from `NSWorkspace.frontmostApplication`.
    ///
    /// This deliberately does **not** touch `targetApp`. `targetApp` is captured
    /// once when an action starts and must stay put: transcription plus a model
    /// call can take tens of seconds, and if delivery followed the user's focus
    /// the rewrite would paste into whatever app they switched to meanwhile.
    private func observeFrontmostApp() {
        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  !Self.isUnusablePasteTarget(app) else { return }
            Task { @MainActor in self?.lastFrontmostApp = app }
        }
    }

    deinit {
        if let frontmostObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostObserver)
        }
        if let personalLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(personalLaunchObserver)
        }
        if let personalTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(personalTerminateObserver)
        }
    }

    // MARK: - updates

    /// Silent best-effort check at launch; failures are swallowed.
    private func checkForUpdatesInBackground() {
        Task { await updateChecker.check() }
    }

    /// User-initiated check from the menu; surfaces the result either way.
    func checkForUpdates() {
        Task {
            await updateChecker.check()
            switch updateChecker.state {
            case .upToDate:
                if AppPaths.isLab || AppPaths.isDev {
                    break
                }
                presentUpToDateAlert()
            case .failed:
                presentUpdateCheckFailedAlert()
            case .updateAvailable, .downloading, .readyToInstall, .installing, .checking, .idle:
                break   // surfaced inline in the menu / About tab
            }
        }
    }

    private func presentUpToDateAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "You're up to date"
        alert.informativeText = "VType \(updateChecker.currentVersion) is the latest version."
        alert.runModal()
    }

    private func presentUpdateCheckFailedAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Couldn't check for updates"
        alert.informativeText = "Please check your connection and try again, or visit the releases page."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Releases")
        if alert.runModal() == .alertSecondButtonReturn {
            updateChecker.openDownloadPage()
        }
    }

    // MARK: - crash reports

    /// Presents an alert offering to inspect, report, or dismiss crash logs that
    /// were captured on a previous run. The user is in full control of sharing.
    func presentPendingCrashReports() {
        let count = CrashReporter.pendingLogs().count
        guard count > 0 else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = count == 1
            ? "VType crashed on a previous run"
            : "VType crashed \(count) times on previous runs"
        alert.informativeText = """
        A local crash log was saved on your machine. The log hasn't been sent \
        anywhere — you decide whether to share it. You can view the log, copy it, or open a \
        prefilled GitHub issue to help us fix it.

        macOS also keeps more detailed reports in ~/Library/Logs/DiagnosticReports.
        """
        alert.addButton(withTitle: "Report on GitHub…")
        alert.addButton(withTitle: "Copy Log")
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Dismiss")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = CrashReporter.githubIssueURL() { NSWorkspace.shared.open(url) }
            dismissCrashReports()
        case .alertSecondButtonReturn:
            if let log = CrashReporter.mostRecentLogContents() { ClipboardService.set(log) }
        case .alertThirdButtonReturn:
            CrashReporter.revealInFinder()
        default:
            dismissCrashReports()
        }
    }

    func dismissCrashReports() {
        CrashReporter.clearLogs()
        state.hasPendingCrashLogs = false
    }

    // MARK: - fn key

    func configureFnMonitor() {
        fnMonitor.stop()
        permissions.refresh()
        DevLog.write("fn: configure pausePersonal=\(shouldPauseFnForPersonalVType()) fnEnabled=\(UserDefaults.standard.bool(forKey: PrefKey.fnEnabled)) mic=\(permissions.microphoneAuthorized) ax=\(permissions.accessibilityTrusted) listen=\(permissions.inputMonitoringGranted)")
        if shouldPauseFnForPersonalVType() {
            fnPausedForPersonalVType = true
            DevLog.write("fn: paused because personal VType is running")
            state.setError(AppError(
                "個人利用版が起動中のため、この検証版のFnキーは止めています",
                hint: "日常利用は個人利用版のまま使えます。検証版では ⌃⌥D かメニューから録音できます。"))
            return
        }
        fnPausedForPersonalVType = false
        guard UserDefaults.standard.bool(forKey: PrefKey.fnEnabled) else {
            DevLog.write("fn: disabled in settings")
            return
        }
        // The fn/Globe key tap needs Input Monitoring; without it the shortcut
        // silently does nothing, so surface an actionable error.
        permissions.refresh()
        if !permissions.inputMonitoringGranted {
            // First-run setup owns the one-shot system prompt. Asking here
            // would consume it before the user presses 許可する, and the
            // setup button would then appear to do nothing.
            let setupPending = !UserDefaults.standard.bool(forKey: PrefKey.setupCompleted)
            if !setupPending {
                permissions.requestInputMonitoring()
            }
            state.setError(AppError(
                "入力監視が許可されていません",
                hint: "設定の権限画面から、このアプリの入力監視だけをやり直せます。予備の操作は ⌃⌥D です。"))
        }
        if setupFnTestActive {
            fnMonitor.onDown = nil
            fnMonitor.onUp = { [weak self] in self?.setupFnDetected = true }
            fnMonitor.onInterrupted = nil
            fnMonitor.onDoubleTap = nil
        } else {
            let mode = FnMode(rawValue: UserDefaults.standard.string(forKey: PrefKey.fnMode) ?? "") ?? .pressToggle
            switch mode {
            case .pressToggle:
                // Key-up toggles so a press starts recording and the next press stops it.
                // Holding fn is unnecessary for long dictation.
                fnMonitor.onDown = nil
                fnMonitor.onUp = { [weak self] in
                    DevLog.write("fn: pressToggle onUp -> toggleRecording")
                    self?.toggleRecording()
                }
                fnMonitor.onInterrupted = nil
                fnMonitor.onDoubleTap = nil
            case .holdPTT:
                fnMonitor.onDown = { [weak self] in self?.beginRecording() }
                fnMonitor.onUp = { [weak self] in self?.endHeldRecording() }
                // fn+arrow, fn+delete: the hold was the start of a key
                // combination, so drop the recording it began.
                fnMonitor.onInterrupted = { [weak self] in self?.cancelRecording() }
                fnMonitor.onDoubleTap = nil
            case .doubleTapToggle:
                fnMonitor.onDown = nil
                fnMonitor.onUp = nil
                fnMonitor.onInterrupted = nil
                fnMonitor.onDoubleTap = { [weak self] in self?.toggleRecording() }
            }
        }
        fnMonitor.start()
        DevLog.write("fn: monitor active=\(fnMonitor.isTapActive) consume=\(fnMonitor.consumesLoneFn)")
        if permissions.inputMonitoringGranted {
            permissions.relaunchIfNeededForInputMonitoring(tapIsActive: fnMonitor.isTapActive)
        }
    }

    func beginSetupFnTest() {
        setupFnTestActive = true
        setupFnDetected = false
        configureFnMonitor()
    }

    func endSetupFnTest() {
        setupFnTestActive = false
        configureFnMonitor()
    }

    /// Lab/dev builds must not install a second Fn tap beside daily-use VType.
    /// Personal VType itself is left unchanged.
    private func shouldPauseFnForPersonalVType() -> Bool {
        guard AppPaths.usesLabRelay else { return false }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == AppPaths.personalBundleID && !$0.isTerminated
        }
    }

    private func observePersonalVTypeForFnConflict() {
        guard AppPaths.usesLabRelay else { return }
        personalLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == AppPaths.personalBundleID else { return }
            Task { @MainActor in self?.configureFnMonitor() }
        }
        personalTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == AppPaths.personalBundleID else { return }
            Task { @MainActor in
                guard let self else { return }
                if self.fnPausedForPersonalVType {
                    self.state.clearError()
                }
                self.configureFnMonitor()
            }
        }
    }

    // MARK: - model

    private func preloadModelInBackground() {
        // Cloud recognition does not need a local model. Loading one is only
        // for the optional offline path, so a first launch stays light.
        guard transcriptionEngine() == .local else { return }
        let model = UserDefaults.standard.string(forKey: PrefKey.selectedModel) ?? "base"
        Task {
            await loadModel(model)
        }
    }

    func loadModel(_ model: String) async {
        let label = WhisperModel.label(for: model)
        state.setStatus(.loadingModel(label))
        state.clearError()
        // Download with visible progress (in the Model tab) if not already present.
        if !models.isDownloaded(model) {
            let ok = await models.download(model)
            if !ok && !models.isDownloaded(model) {
                state.setError(AppError(
                    "Couldn't download the \(label) model",
                    hint: "check your internet connection and try again"))
                return
            }
        }
        do {
            try await transcription.loadModel(model) { _ in }
            if !state.isRecording { state.setStatus(.idle) }
        } catch {
            state.setError(AppError(
                "Couldn't load the \(label) transcription model",
                hint: "try re-downloading it in Settings → Model"))
        }
    }

    // MARK: - recording control

    /// Which pipeline a running recording belongs to.
    ///
    /// Exists because one key can now start either of them. Deciding this in a
    /// pure function keeps it testable — the hotkey wiring itself can't be
    /// unit-tested, and that is precisely where the stuck-recording bug lived.
    enum RunningPipeline: Equatable {
        case dictation
        case selectionRewrite
        case nothing
    }

    /// What a hold-key release should end.
    ///
    /// The rule that matters: whatever key-down started, key-up must finish.
    /// Before this existed, `endRecording` refused to act while a selection
    /// rewrite was live — correct when the two pipelines had separate keys,
    /// catastrophic once one key could enter either, because the release then
    /// matched neither and the recorder ran forever.
    static func pipelineToEnd(isRecording: Bool, selectionRewriteActive: Bool) -> RunningPipeline {
        guard isRecording else { return .nothing }
        return selectionRewriteActive ? .selectionRewrite : .dictation
    }

    /// Ends whichever recording is actually running. Every hold-key release and
    /// the toggle both go through here, so none of them can pick the wrong one.
    func endHeldRecording(silent: Bool = false, toggled: Bool = false) {
        // A key released almost as soon as it went down was pressed by
        // accident. Drop the recording without a sound or a paste. A toggle is
        // two deliberate presses, so it is never judged this way.
        if !toggled, Coordinator.heldTooBriefly(since: recordingStartedAt) {
            DevLog.write("end: held too briefly, dropped")
            dropBriefHold()
            return
        }
        switch Coordinator.pipelineToEnd(isRecording: state.isRecording,
                                        selectionRewriteActive: selectionRewriteActive) {
        case .selectionRewrite: endSelectionRewrite()
        case .dictation: endRecording(silent: silent)
        case .nothing: break
        }
    }

    func toggleRecording() {
        DevLog.write("fn: toggleRecording recording=\(state.isRecording) busy=\(state.isBusy)")
        SoundService.play(.toggle)
        if state.isRecording { endHeldRecording(silent: true, toggled: true) } else { beginRecording(silent: true) }
    }

    /// A key let go almost at once. Nothing is transcribed, but say why: a
    /// start tone followed by silence looks like the app ignored the press.
    private func dropBriefHold() {
        cancelRecording()
        state.lastWarning = "Hold the key while you speak, then let go."
    }

    nonisolated static func heldTooBriefly(since start: Date?, now: Date = Date()) -> Bool {
        guard let start else { return false }
        return now.timeIntervalSince(start) < minimumHold
    }

    /// Bookkeeping for the moment the microphone opens.
    private func recordingDidStart() {
        recordingStartedAt = Date()
        lastCapturedSampleCount = 0
        lastCaptureGrowthAt = Date()
        stopping = false
        if sleepGuard == nil {
            sleepGuard = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "Recording a dictation")
        }
    }

    /// And for the moment it closes, however that came about.
    private func recordingDidStop() {
        recordingStartedAt = nil
        stopping = false
        if let sleepGuard { ProcessInfo.processInfo.endActivity(sleepGuard) }
        sleepGuard = nil
    }

    /// Records the app the user is working in, so keystrokes land there later
    /// even if focus drifts while we transcribe. Skips our own windows.
    private func captureTargetApp() {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           !Self.isUnusablePasteTarget(frontmost) {
            targetApp = frontmost
        } else if let last = lastFrontmostApp, !last.isTerminated, !Self.isUnusablePasteTarget(last) {
            // We're frontmost (our menu is open, or a stray activation) — fall
            // back to the last app the user was actually in.
            targetApp = last
        } else if targetApp?.isTerminated != false {
            // Don't hold on to a target from a previous session that has since
            // quit — refocusing it would silently fail and the paste would go
            // to whatever happens to be frontmost.
            targetApp = nil
        }
    }

    /// Character Palette and our own windows must never become the paste target.
    nonisolated static func isUnusablePasteTarget(_ app: NSRunningApplication) -> Bool {
        if app.bundleIdentifier == Bundle.main.bundleIdentifier { return true }
        let bundle = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bundle.contains("characterpalette") || bundle.contains("emoji") { return true }
        if name.contains("character palette") || name.contains("emoji") || name.contains("文字ビューア") {
            return true
        }
        return false
    }

    /// TranscriptionService is an actor: starting a recording while it's still
    /// finishing a previous transcribe/rewrite pass — or still
    /// downloading/loading a newly-switched model — doesn't fail, it just
    /// silently queues behind that work. The status line then gets overwritten
    /// to "Recording…"/"Transcribing…", hiding what's actually still happening,
    /// so it can look stuck for as long as that takes (worst case: minutes, for
    /// a multi-GB model download). Refuse up front with a specific reason.
    private func ensureNotBusy() -> Bool {
        guard state.isBusy else { return true }
        let reason: String
        switch state.status {
        case .loadingModel(let label): reason = "\(label) is still loading"
        case .transcribing: reason = "Still transcribing the previous recording"
        case .rewriting: reason = "Still cleaning up the previous recording"
        default: reason = "Still busy"
        }
        state.setError(AppError(reason, hint: "wait a moment and try again"))
        return false
    }

    /// True when the mic is usable right now. Otherwise surfaces the reason
    /// (or triggers the system prompt) and returns false.
    private func ensureMicrophoneAccess() -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted:
            // Permission was explicitly refused — the system prompt won't reappear,
            // so point the user at System Settings.
            state.setError(AppError(
                "Microphone access denied",
                hint: "enable it in System Settings → Privacy & Security → Microphone"))
            permissions.openMicrophoneSettings()
            return false
        case .notDetermined:
            permissions.requestMicrophone()
            return false
        default:
            return true
        }
    }

    func beginRecording(silent: Bool = false) {
        guard !state.isRecording, !selectionRewriteActive else { return }
        guard ensureNotBusy() else { DevLog.write("begin: refused, busy (\(state.status.menuLabel))"); return }
        // With the smart hotkey on, this same key rewrites whatever is selected
        // and only dictates when nothing is. Decided here, before any recording
        // starts, so the two pipelines can never both be live.
        if UserDefaults.standard.bool(forKey: PrefKey.smartRewriteHotkey),
           routeToSelectionRewrite() {
            return
        }
        // Capture the dictation target before anything else — a permission
        // prompt below, or our own menu, could otherwise become
        // momentarily frontmost and get captured instead.
        captureTargetApp()
        guard ensureMicrophoneAccess() else { return }
        if transcriptionEngine() == .groq {
            if APIConnectionMode.current == .relay {
                if RelayClient.sessionToken == nil {
                    state.setError(AppError(
                        "研究室サイトの認証が必要です",
                        hint: "設定 → 音声・AI → 詳細設定 から認証を引き継いでください。"))
                    return
                }
            } else if (Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? "").isEmpty {
                state.setError(AppError(
                    "Groq APIキーが未設定です",
                    hint: "設定 → Model でキーを保存してください。オフライン用のローカルWhisperにも切り替えられます。"))
                return
            }
        }
        do {
            try recorder.start()
            recordingDidStart()
            currentSession = archive.begin(
                targetAppName: targetApp?.localizedName,
                targetBundleID: targetApp?.bundleIdentifier)
            startRecordingTicker()
            hud.show()
            DevLog.write("begin: recording")
            state.lastWarning = nil
            state.clearError()
            state.setStatus(.recording)
            if !silent { SoundService.play(.start) }
            startEscMonitor()
            permissions.refresh()
            let modifier = QuickActionModifier(
                rawValue: UserDefaults.standard.string(forKey: PrefKey.quickActionsModifier) ?? "") ?? .command
            quickActionsForced = modifier != .none
                && NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(modifier.flags)
            quickActionsArmed = modifier == .none || quickActionsForced
        } catch {
            state.setError(AppError("Couldn't start recording", hint: error.localizedDescription))
        }
    }

    func endRecording(silent: Bool = false) {
        guard state.isRecording, !selectionRewriteActive, !stopping else { return }
        stopping = true
        stopEscMonitor()
        // The tone marks the key-up; the recorder carries on a moment longer
        // so the word being finished as the key lifted isn't cut off.
        if !silent { SoundService.play(.stop) }
        hud.showPhase(.recognizing)
        state.setStatus(.transcribing)
        Task {
            let stopStarted = Date()
            let samples = await recorder.stopAfterTail()
            stopRecordingTicker()
            hud.showPhase(.recognizing)
            recordingDidStop()
            DevLog.write("end: \(samples.map { "\($0.count) samples, loudest \(Int(AudioLevel.loudestWindowDB($0))) dBFS" } ?? "stopped elsewhere")")
            guard let samples else {
                // Stopped by something else while the tail ran out.
                if state.isRecording { state.setStatus(.idle) }
                return
            }
            currentSession = archive.finish(samples: samples) ?? currentSession
            pipelineStopStarted = stopStarted
            pipelineFinalizeSeconds = Date().timeIntervalSince(stopStarted)
            rememberRestoreWaiting()
            state.setStatus(.transcribing)
            await finishPipeline(samples: samples)
        }
    }

    /// Esc: abort recording without transcribing.
    func cancelRecording() {
        guard state.isRecording else { return }
        DevLog.write("cancel")
        stopEscMonitor()
        stopRecordingTicker()
        hud.hide()
        _ = recorder.stop()          // discard samples
        archive.discardCurrent()
        currentSession = nil
        recordingDidStop()
        // Abandon an in-flight selection rewrite too: the clipboard already
        // holds the copied selection, but nothing is pasted back.
        selectionRewriteActive = false
        selectionTask?.cancel()
        selectionTask = nil
        state.setStatus(.idle)
    }

    // MARK: - selection rewrite

    /// Hotkey down: copy the selection and start listening for the instruction.
    ///
    /// Both happen at once. The copy needs up to a second of round-tripping
    /// through the other app's pasteboard, and making the user wait for it
    /// would clip the first word of whatever they say.
    /// `preread` is a selection already obtained from Accessibility. When it's
    /// present the ⌘C round-trip is skipped entirely, which means the user's
    /// clipboard survives the rewrite untouched.
    func beginSelectionRewrite(preread: String? = nil) {
        guard !state.isRecording, !selectionRewriteActive else { return }
        captureTargetApp()

        // Preflight everything that can fail before we take over the user's
        // clipboard, so a misconfiguration never costs them their clipboard.
        // Re-read the config first: it's hand-edited, and checking the copy
        // parsed at launch would run stale rules — or miss a typo entirely.
        style.reload()
        guard style.config != nil else {
            state.setError(AppError(
                style.loadError ?? "style.json couldn't be read",
                hint: "fix it in Settings → Rewrite style, then try again"))
            return
        }
        guard aiConfig() != nil else {
            state.setError(unconfiguredError())
            return
        }
        permissions.refresh()
        guard permissions.accessibilityTrusted else {
            // Reading a selection means synthesizing ⌘C into another app.
            state.setError(AppError(
                "Rewriting a selection needs Accessibility",
                hint: "grant it in System Settings → Privacy & Security"))
            permissions.openAccessibilitySettings()
            return
        }
        guard ensureMicrophoneAccess() else { return }

        do {
            try recorder.start()
            recordingDidStart()
            state.lastWarning = nil
            state.clearError()
            state.setStatus(.recording)
            SoundService.play(.start)
            startEscMonitor()
            selectionRewriteActive = true
            DevLog.write("rewrite: listening for the instruction (\(preread == nil ? "copying the selection" : "selection read directly"))")
            let app = targetApp
            if let preread {
                selectionTask = Task { preread }
            } else {
                selectionTask = Task { try await SelectionService.capture(targetApp: app) }
            }
            // Loading the on-device model takes a moment; do it now, under
            // cover of the recording, rather than after the user stops talking.
            OnDeviceModelClient.prewarm()
        } catch {
            state.setError(AppError("Couldn't start recording", hint: error.localizedDescription))
        }
    }

    /// True when this keypress should start a selection rewrite instead of a
    /// dictation, because the user has text selected.
    ///
    /// Reads the selection through Accessibility, which is both instant and
    /// non-destructive — when it succeeds, the rewrite never touches the
    /// clipboard at all. Only an app that refuses to report its selection falls
    /// back to the ⌘C probe, and only if the user chose that.
    private func routeToSelectionRewrite() -> Bool {
        let fallback = SmartHotkeyFallback(
            rawValue: UserDefaults.standard.string(forKey: PrefKey.smartRewriteFallback) ?? "")
            ?? .dictate
        switch SelectionProbe.decide(SelectionProbe.probe(), whenUnknown: fallback) {
        case .dictate:
            return false
        case .rewrite(let text):
            beginSelectionRewrite(preread: text)
            return true
        case .rewriteIfCopyFindsText:
            beginSelectionRewrite()
            return true
        }
    }

    /// Hotkey up: transcribe the instruction, rewrite, paste over the selection.
    func endSelectionRewrite() {
        guard selectionRewriteActive, state.isRecording, !stopping else { return }
        if Coordinator.heldTooBriefly(since: recordingStartedAt) {
            DevLog.write("rewrite: held too briefly, dropped")
            dropBriefHold()
            return
        }
        stopping = true
        stopEscMonitor()
        SoundService.play(.stop)
        Task {
            let samples = await recorder.stopAfterTail()
            recordingDidStop()
            DevLog.write("rewrite: instruction recorded, \(samples?.count ?? 0) samples")
            guard let samples else {
                if state.isRecording { state.setStatus(.idle) }
                selectionRewriteActive = false
                selectionTask?.cancel()
                selectionTask = nil
                return
            }
            state.setStatus(.transcribing)
            await finishSelectionRewrite(samples: samples)
        }
    }

    private func finishSelectionRewrite(samples: [Float]) async {
        defer {
            selectionRewriteActive = false
            selectionTask = nil
        }

        // The selection is the thing we can't proceed without, so resolve it
        // first — a missing selection shouldn't cost a transcription.
        let selection: String
        do {
            selection = try await selectionTask?.value ?? ""
        } catch let error as SelectionService.SelectionError {
            state.setError(AppError(error.errorDescription ?? "Couldn't read the selection",
                                    hint: error.hint))
            return
        } catch {
            state.setError(AppError("Couldn't read the selection", hint: error.localizedDescription))
            return
        }

        let transcript: String
        do {
            guard !AudioLevel.isSilent(samples) else { throw TranscriptionService.TranscriptionError.empty }
            transcript = try await transcribeDictation(samples: samples, wav: nil, prompt: recognitionPrompt()).text
        } catch let error as TranscriptionService.TranscriptionError {
            switch error {
            case .empty:
                // Nothing said: the natural reading is a plain "rewrite it",
                // but silently guessing an instruction would be worse than
                // asking again, so stop and say so.
                state.setStatus(.idle)
                state.lastWarning = "Didn't catch an instruction — nothing was changed."
            case .modelNotLoaded:
                state.setError(AppError(
                    "Transcription model isn't ready",
                    hint: "wait for it to finish loading, or pick one in Settings → Model"))
            }
            return
        } catch {
            state.setError(AppError("Transcription failed", hint: error.localizedDescription))
            return
        }

        DevLog.write("rewrite: \(selection.count) characters selected, instruction of \(transcript.count) characters")
        await applyRewrite(selection: selection, instruction: transcript)
    }

    /// Rewrite the selection with a **typed** instruction instead of a spoken
    /// one. Same pipeline from here on — the transcript is just a string, and
    /// nothing downstream cares where it came from. This is also what makes the
    /// feature usable (and demonstrable) without a working microphone.
    func promptForTypedRewrite() {
        guard !state.isRecording, !selectionRewriteActive else { return }
        style.reload()
        guard style.config != nil else {
            state.setError(AppError(style.loadError ?? "style.json couldn't be read",
                                    hint: "fix it in Settings → Rewrite style, then try again"))
            return
        }
        guard aiConfig() != nil else {
            state.setError(unconfiguredError())
            return
        }
        permissions.refresh()
        guard permissions.accessibilityTrusted else {
            state.setError(AppError(
                "Rewriting a selection needs Accessibility",
                hint: "grant it in System Settings → Privacy & Security"))
            permissions.openAccessibilitySettings()
            return
        }

        // `targetApp` is whatever was frontmost before our menu opened; both the
        // copy and the paste re-activate it, so the focus round-trip is fine.
        captureTargetApp()
        let app = targetApp
        // Claimed before the modal opens and held until the paste completes.
        // `alert.runModal()` spins a nested run loop in which the global
        // hotkeys still fire, so without this the user could start a dictation
        // mid-alert and end up with two pipelines writing the clipboard and
        // synthesizing paste keystrokes at once.
        selectionRewriteActive = true
        // Let the menu bar finish dismissing before opening the modal —
        // running it inline from the menu's own action leaves the alert
        // without key focus.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let instruction = self.askForInstruction() else {
                self.selectionRewriteActive = false
                return
            }
            Task {
                defer { self.selectionRewriteActive = false }
                do {
                    let selection = try await SelectionService.capture(targetApp: app)
                    await self.applyRewrite(selection: selection, instruction: instruction)
                } catch let error as SelectionService.SelectionError {
                    self.state.setError(AppError(
                        error.errorDescription ?? "Couldn't read the selection", hint: error.hint))
                } catch {
                    self.state.setError(AppError("Couldn't read the selection",
                                                 hint: error.localizedDescription))
                }
            }
        }
    }

    /// Modal prompt for the instruction. `nil` when the user cancels.
    private func askForInstruction() -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Rewrite selection"
        alert.informativeText = "What should I do with it? For example: “make it shorter”, "
            + "“fix the typos”, or just “rewrite it”."
        alert.addButton(withTitle: "Rewrite")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "rewrite it"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty box is the same request as saying "rewrite it".
        return typed.isEmpty ? "rewrite it" : typed
    }

    /// Shared tail for the spoken and typed paths: normalize the instruction,
    /// rewrite, then paste. `instruction` is a raw transcript or typed text —
    /// nothing downstream cares which.
    func applyRewrite(selection: String, instruction: String) async {
        guard let styleConfig = style.config else {
            state.setError(AppError(style.loadError ?? "style.json couldn't be read",
                                    hint: "fix it in Settings → Rewrite style, then try again"))
            return
        }
        guard let config = aiConfig() else {
            state.setError(unconfiguredError())
            return
        }

        // Either the user's own writing, or one of our rewrites they've since
        // edited. Recorded before the rewrite so the edit informs this call.
        learner.noteSelection(selection)

        state.setStatus(.rewriting)
        // Template names are recognized in the spoken command ("style it as an
        // email"); anything unnamed falls back to the configured default.
        let command = CommandNormalizer.normalize(instruction, templates: styleConfig.templateNames)
        let profile = styleConfig.profile(named: command.template ?? styleConfig.defaultTemplate)
        let resolved = learner.resolve(profile, for: selection)
        // Size the ceiling to the passage. A fixed budget truncates long
        // selections, and a truncated reply pasted over the original amputates
        // the tail of the user's text. ~4 chars per token, doubled for headroom
        // (an "expand this" rewrite is longer than its input), floored so short
        // passages still get room and capped to stay within model limits.
        let budget = min(max(4096, (selection.count / 4) * 2), 16_384)
        let outcome = await SelectionRewriter.rewrite(
            selection: selection,
            command: command,
            style: resolved) { system, user in
                try await RewriteService.complete(
                    system: system, user: user,
                    provider: config.provider, model: config.model, apiKey: config.apiKey,
                    maxTokens: budget)
            }

        switch outcome {
        case .failed(let reason):
            DevLog.write("rewrite: failed, \(reason)")
            // Nothing usable came back, so nothing is pasted — the user's text
            // is left exactly as it was.
            state.setError(AppError(reason, hint: "your selection wasn't changed"))
        case .rewritten(let text, let unmetRules):
            state.lastTranscript = text
            // Remember what we pasted, so that if this text comes back as a
            // selection later with edits in it, the difference can be read as
            // a correction.
            learner.noteProduced(text)
            SelectionService.replaceSelection(with: text, targetApp: targetApp) { [weak self] result in
                Task { @MainActor in
                    guard result == .copiedOnly else { return }
                    // Focus was lost between the copy and the paste, so the
                    // selection is still there and the rewrite is on the
                    // clipboard. Say so — silently doing nothing would look
                    // like the rewrite had failed.
                    self?.state.setError(AppError(
                        "Nothing was focused to paste into (the rewrite is on your clipboard)",
                        hint: "re-select the text and press ⌘V"))
                }
            }
            SoundService.play(.done)
            if unmetRules.isEmpty {
                if case .error = state.status {} else { state.setStatus(.idle) }
            } else {
                // A rule the user asked for did not hold. Say so loudly — the
                // rewrite is still pasted, but never silently short of a rule.
                state.setError(AppError(
                    "Rewrite pasted, but \(unmetRules.count == 1 ? "a rule" : "\(unmetRules.count) rules") didn't hold",
                    hint: unmetRules.joined(separator: "; ")))
            }
        }
    }

    // MARK: - Esc-to-cancel

    private func startEscMonitor() {
        guard escMonitorGlobal == nil else { return }
        // Global: Esc pressed while another app is focused (the usual dictation case).
        escMonitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { Task { @MainActor in self?.cancelRecording() } }
        }
        // Local: Esc pressed while one of our own windows is focused.
        escMonitorLocal = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancelRecording(); return nil }
            return event
        }
    }

    private func stopEscMonitor() {
        if let m = escMonitorGlobal { NSEvent.removeMonitor(m); escMonitorGlobal = nil }
        if let m = escMonitorLocal { NSEvent.removeMonitor(m); escMonitorLocal = nil }
    }

    // MARK: - pipeline tail

    private func finishPipeline(samples: [Float]) async {
        do {
            // Nothing louder than room noise means nothing was said. Stop here:
            // given silence, the model invents a closing phrase ("Thank you.")
            // and that would be pasted into the document.
            guard !AudioLevel.isSilent(samples) else { throw TranscriptionService.TranscriptionError.empty }
            let prompt = recognitionPrompt()
            let wavStarted = Date()
            let wav = WAVEncoder.encode(samples: samples)
            let encodeSeconds = Date().timeIntervalSince(wavStarted)
            let asrStarted = Date()
            usedOnDeviceRecognition = false
            formattingBlockedByPolicy = false
            let asr = try await transcribeDictationWithRateLimitRetry(samples: samples, wav: wav, prompt: prompt)
            let raw = asr.text
            var relayFormatted = asr.formatted
            if asr.usedOnDevice {
                usedOnDeviceRecognition = true
                DevLog.write("asr: on-device Apple Speech")
            }
            let asrSeconds = Date().timeIntervalSince(asrStarted)
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranscriptionService.TranscriptionError.empty
            }

            // Voice quick actions (opt-in): if the utterance matches a
            // user-defined command, run it instead of pasting anything.
            if quickActionsArmed, UserDefaults.standard.bool(forKey: PrefKey.quickActionsEnabled) {
                if let match = await resolveQuickAction(raw) {
                    state.lastTranscript = raw
                    switch QuickActionExecutor.execute(match.action, query: match.query) {
                    case .success:
                        if let session = currentSession { archive.delete(session) }
                        currentSession = nil
                        SoundService.play(.done)
                        state.setStatus(.idle)
                        hud.showPhase(.done)
                        hud.hide(after: 1.1)
                    case .failure(let err):
                        state.setError(AppError(err.message, hint: err.hint))
                        showFailureHUD("操作を実行できませんでした", canRetry: false, canCopy: true)
                    }
                    return
                }
                // Modifier held = explicit action mode. A miss must not paste —
                // the user signalled a command, not dictation.
                if quickActionsForced {
                    state.lastTranscript = raw
                    ClipboardService.set(raw)
                    state.setError(AppError(
                        "No quick action matched",
                        hint: "copied “\(raw.prefix(40))” to the clipboard instead"))
                    showFailureHUD("一致する操作がありません", canRetry: false, canCopy: true)
                    return
                }
            }

            // Save the recognition result before formatting or paste, so a later
            // failure cannot erase what was already transcribed.
            let historyID = currentHistoryID ?? UUID()
            currentHistoryID = historyID
            let recordedSeconds = Double(samples.count) / AudioRecorder.targetSampleRate
            let cloudMode = CloudHistoryMode.current
            history.upsert(DictationHistory.Entry(
                id: historyID,
                date: history.entries.first(where: { $0.id == historyID })?.date ?? Date(),
                text: raw,
                rawText: raw,
                duration: recordedSeconds,
                targetAppName: targetApp?.localizedName,
                targetBundleID: targetApp?.bundleIdentifier,
                processingState: .recognized,
                cloudSyncState: cloudMode.syncState
            ))
            pendingHistory.remove(historyID)

            var finalText = raw
            var formatted: String?
            var formattingRejected = false
            let formatStarted = Date()
            if let relayText = relayFormatted, !relayText.isEmpty {
                if DictationFormatter.keepsEnoughContent(raw: raw, formatted: relayText) {
                    formatted = relayText
                    finalText = relayText
                } else {
                    formattingRejected = true
                    formatted = relayText
                    state.lastWarning = "文章整形が内容を短くしすぎたため 認識結果をそのまま使います。"
                }
            } else if AppPaths.usesLabRelay, let formatError = asr.formatError, !formatError.isEmpty {
                // The relay already tried Cloudflare formatting. Keep the
                // recognized text and leave re-formatting available in history.
                formattingRejected = true
                state.lastWarning = "文章整形に失敗しました。認識結果を履歴に保存しました。履歴から再整形できます。"
            } else if UserDefaults.standard.bool(forKey: PrefKey.formattingEnabled) || (AppPaths.usesLabRelay && usedOnDeviceRecognition) {
                if let cfg = formattingConfig() {
                    state.setStatus(.rewriting)
                    hud.showPhase(.formatting)
                    let related = VocabularySelector.relatedEntries(in: raw, entries: vocabulary.entries)
                    let outcome = await DictationFormatter.format(raw, related: related, config: cfg)
                    formatted = outcome.formattedAttempt
                    if let failure = outcome.failure {
                        formattingRejected = true
                        if AppPaths.usesLabRelay && (failure.contains("月額予算") || failure.contains("利用上限") || failure.contains("使えません") || failure.contains("ログイン")) {
                            formattingBlockedByPolicy = true
                        }
                        state.lastWarning = AppPaths.usesLabRelay
                            ? failure + " 認識結果を履歴に保存しました。履歴から再整形できます。"
                            : failure + " 認識結果をそのまま使います。"
                    } else {
                        formatted = outcome.text
                        finalText = outcome.text
                    }
                } else {
                    state.lastWarning = "文章整形用のAPIキーが未設定のため、認識結果をそのまま使います。Groq を使う場合は Model タブのキーを保存してください。"
                }
            }
            let formatSeconds = asr.formatSeconds > 0 ? asr.formatSeconds : Date().timeIntervalSince(formatStarted)

            let used = VocabularySelector.relatedEntries(in: finalText, entries: vocabulary.entries).map(\.spelling)
            vocabulary.noteUsed(used)
            state.lastTranscript = finalText
            let historyStarted = Date()
            history.upsert(DictationHistory.Entry(
                id: historyID,
                date: history.entries.first(where: { $0.id == historyID })?.date ?? Date(),
                text: finalText,
                rawText: raw,
                formattedText: formatted,
                formattingRejected: formattingRejected ? true : nil,
                duration: recordedSeconds,
                processingSeconds: Date().timeIntervalSince(pipelineStopStarted ?? historyStarted),
                targetAppName: targetApp?.localizedName,
                targetBundleID: targetApp?.bundleIdentifier,
                processingState: .formatted,
                cloudSyncState: cloudMode.syncState
            ))
            let historySeconds = Date().timeIntervalSince(historyStarted)
            let storeOnly = AppPaths.isLab && (recoveryStoresHistoryOnly || automaticRetryDelayedDelivery || pasteTargetChanged() || formattingBlockedByPolicy)
            DevLog.write(storeOnly
                ? "pipeline: saved \(finalText.count) characters to history without pasting"
                : "pipeline: delivering \(finalText.count) characters")
            let pasteStarted = Date()
            if storeOnly {
                finishHistoryOnlyDelivery(historyID: historyID, text: finalText, timingBase: PipelineTiming(
                    recordedSeconds: Double(samples.count) / AudioRecorder.targetSampleRate,
                    sampleCount: samples.count,
                    wavBytes: wav.count,
                    finalizeSeconds: pipelineFinalizeSeconds + encodeSeconds,
                    uploadSeconds: asr.uploadSeconds,
                    recognizeSeconds: asr.recognizeSeconds > 0 ? asr.recognizeSeconds : asrSeconds,
                    uploadAndRecognizeSeconds: asrSeconds,
                    formatSeconds: formatSeconds,
                    historySeconds: historySeconds,
                    pasteSeconds: 0,
                    totalSeconds: Date().timeIntervalSince(pipelineStopStarted ?? historyStarted)
                ))
                return
            }
            let timingBase = PipelineTiming(
                recordedSeconds: Double(samples.count) / AudioRecorder.targetSampleRate,
                sampleCount: samples.count,
                wavBytes: wav.count,
                finalizeSeconds: pipelineFinalizeSeconds + encodeSeconds,
                uploadSeconds: asr.uploadSeconds,
                recognizeSeconds: asr.recognizeSeconds > 0 ? asr.recognizeSeconds : asrSeconds,
                uploadAndRecognizeSeconds: asrSeconds,
                formatSeconds: formatSeconds,
                historySeconds: historySeconds,
                pasteSeconds: 0,
                totalSeconds: 0
            )
            deliver(finalText) {
                var timing = timingBase
                timing.pasteSeconds = Date().timeIntervalSince(pasteStarted)
                timing.totalSeconds = Date().timeIntervalSince(self.pipelineStopStarted ?? pasteStarted)
                timing.save()
                if var saved = self.history.entries.first(where: { $0.id == historyID }) {
                    saved.processingState = .pasteUnconfirmed
                    saved.processingSeconds = timing.totalSeconds
                    if CloudHistoryMode.current == .longTerm {
                        saved.cloudSyncState = .pending
                    }
                    self.history.upsert(saved)
                    SheetsHistorySync.shared.enqueue(saved)
                }
            }
            if history.entries.contains(where: { $0.id == historyID }),
               let session = currentSession {
                archive.delete(session)
            }
            pendingHistory.remove(historyID)
            currentSession = nil
            currentHistoryID = nil
            refreshPendingRecordings()
            SoundService.play(.done)
            if case .error = state.status {
                showFailureHUD(state.lastError?.message ?? "貼り付けを確認してください", canRetry: false, canCopy: true)
            } else if usedOnDeviceRecognition {
                state.setStatus(.idle)
                hud.showSaved("Macの音声認識で入力しました")
                hud.hide(after: 2.5)
            } else {
                state.setStatus(.idle)
                hud.showPhase(.done)
                hud.hide(after: 1.1)
            }
        } catch let error as TranscriptionService.TranscriptionError {
            DevLog.write("pipeline: \(error)")
            switch error {
            case .empty:
                // Keep the recording. A quiet but valid take must not disappear
                // just because the silence or prompt-echo gate fired.
                markCurrentHistoryFailed()
                keepAudioForRecovery()
                refreshPendingRecordings()
                state.setError(AppError(
                    "認識できませんでした",
                    hint: "録音は残してあります。履歴から再処理できます。"))
                showFailureHUD("認識できませんでした", canRetry: true, canCopy: false)
            case .modelNotLoaded:
                markCurrentHistoryFailed()
                keepAudioForRecovery()
                refreshPendingRecordings()
                state.setError(AppError(
                    "認識モデルの準備ができていません",
                    hint: "読み込みが終わるまで待つか、設定の音声・AIでモデルを選んでください。"))
                showFailureHUD("認識の準備ができていません", canRetry: true, canCopy: false)
            }
        } catch {
            DevLog.write("pipeline: failed, \(type(of: error))")
            markCurrentHistoryFailed()
            keepAudioForRecovery()
            refreshPendingRecordings()
            recoveryStoresHistoryOnly = false
            automaticRetryDelayedDelivery = false
            let recognized = history.latestEntry?.hasRecognizedText == true
            state.setError(AppError("音声認識に失敗しました", hint: error.localizedDescription + " 録音は保存してあります。履歴から復元できます。"))
            showFailureHUD(shortError(error), canRetry: !recognized, canCopy: recognized)
        }
    }

    private func transcribeDictationWithRateLimitRetry(samples: [Float], wav: Data, prompt: String) async throws -> DictationASR {
        rateLimitRetryCount = 0
        automaticRetryDelayedDelivery = false
        guard AppPaths.usesLabRelay, APIConnectionMode.current == .relay, transcriptionEngine() == .groq else {
            return try await transcribeDictation(samples: samples, wav: wav, prompt: prompt)
        }
        // Development verification only. The lab distribution and personal
        // builds ignore this switch, and it has no settings control.
        let forcedOnDevice = AppPaths.isDev && (
            ProcessInfo.processInfo.environment["VTYPE_FORCE_ON_DEVICE_ASR"] == "1"
            || UserDefaults.standard.bool(forKey: "devForceOnDeviceASR")
        )
        if forcedOnDevice {
            DevLog.write("asr: development switch forces on-device recognition")
            return try await transcribeOnDevice(samples: samples)
        }
        if GroqAvailability.isBlocked() {
            DevLog.write("asr: Groq limit still active, using on-device recognition")
            return try await transcribeOnDevice(samples: samples)
        }
        do {
            var result = try await transcribeDictation(samples: samples, wav: wav, prompt: prompt)
            if result.asrRequestsRemaining == "0" {
                let until = GroqAvailability.unavailableUntil(
                    retryAfter: nil,
                    resetRequests: result.asrResetRequests,
                    limitKind: "requests_per_day",
                    remainingRequests: "0"
                )
                GroqAvailability.block(until: until)
                DevLog.write("asr: Groq daily requests exhausted, next dictations use on-device recognition until reset")
            }
            result.usedOnDevice = false
            return result
        } catch {
            if let relay = error as? RelayClient.ClientError, let failure = relay.rateLimitFailure {
                DevLog.write("rate-limit: status=\(failure.status) code=\(failure.code) kind=\(failure.limitKind ?? "unknown") retryAfter=\(failure.retryAfter.map { String($0) } ?? "none") dailyLimit=\(failure.dailyRequestLimit ?? "none") dailyRemaining=\(failure.dailyRequestsRemaining ?? "none")")
                if RelayRateLimit.kind(of: failure) == .temporaryRateLimit {
                    let until = GroqAvailability.unavailableUntil(
                        retryAfter: failure.retryAfter,
                        resetRequests: failure.resetRequests,
                        limitKind: failure.limitKind,
                        remainingRequests: failure.dailyRequestsRemaining
                    )
                    GroqAvailability.block(until: until)
                }
            }
            guard GroqAvailability.allowsOnDeviceFallback(error) else { throw error }
            DevLog.write("asr: Groq unavailable (\(type(of: error))), switching to on-device recognition")
            hud.showPhase(.recognizing)
            do {
                return try await transcribeOnDevice(samples: samples)
            } catch {
                DevLog.write("asr: on-device recognition failed, \(type(of: error))")
                throw error
            }
        }
    }

    private func transcribeOnDevice(samples: [Float]) async throws -> DictationASR {
        if !AppleSpeechTranscriber.isAuthorized,
           AppleSpeechTranscriber.authorizationStatus == .notDetermined {
            _ = await AppleSpeechTranscriber.requestAuthorization()
        }
        let language: String?
        switch languageSelection() {
        case .pinned(let code): language = code
        default: language = nil
        }
        let started = Date()
        let text = try await AppleSpeechTranscriber.transcribe(
            samples: samples,
            language: language,
            vocabulary: vocabulary.terms
        )
        let cleaned = TranscriptCleaner.stripTrailingCredits(text)
        if TranscriptCleaner.isPromptEcho(cleaned, vocabulary: vocabulary.terms) {
            throw TranscriptionService.TranscriptionError.empty
        }
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionService.TranscriptionError.empty
        }
        return DictationASR(
            text: cleaned,
            uploadSeconds: 0,
            recognizeSeconds: Date().timeIntervalSince(started),
            usedOnDevice: true
        )
    }

    private func pasteTargetChanged() -> Bool {
        guard let target = targetApp, !target.isTerminated else { return false }
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        if Self.isUnusablePasteTarget(frontmost) { return false }
        return frontmost.processIdentifier != target.processIdentifier
    }

    private func finishHistoryOnlyDelivery(historyID: UUID, text: String, timingBase: PipelineTiming) {
        var timing = timingBase
        timing.save()
        if var saved = history.entries.first(where: { $0.id == historyID }) {
            saved.text = text
            saved.processingState = .recognized
            saved.processingSeconds = timing.totalSeconds
            history.upsert(saved)
            SheetsHistorySync.shared.enqueue(saved)
        }
        if history.entries.contains(where: { $0.id == historyID }),
           let session = currentSession {
            archive.delete(session)
        }
        pendingHistory.remove(historyID)
        currentSession = nil
        currentHistoryID = nil
        recoveryStoresHistoryOnly = false
        automaticRetryDelayedDelivery = false
        refreshPendingRecordings()
        state.lastTranscript = text
        state.setStatus(.idle)
        state.lastWarning = "認識結果を履歴に保存しました。履歴からコピーできます。"
        hud.showSaved("履歴に保存しました")
        hud.hide(after: 6.0)
        SoundService.play(.done)
    }

    private func rememberRestoreWaiting() {
        let historyID = currentHistoryID ?? UUID()
        currentHistoryID = historyID
        let recordedSeconds = currentSession.map { Date().timeIntervalSince($0.startedAt) }
        history.upsert(DictationHistory.Entry(
            id: historyID,
            date: Date(),
            text: DictationHistory.restoreWaitingText,
            duration: recordedSeconds,
            targetAppName: targetApp?.localizedName ?? currentSession?.targetAppName,
            targetBundleID: targetApp?.bundleIdentifier ?? currentSession?.targetBundleID,
            audioFile: currentSession?.id.uuidString,
            processingState: .failed,
            cloudSyncState: .localOnly
        ))
        if let entry = history.entries.first(where: { $0.id == historyID }) {
            pendingHistory.keep(entry)
        }
        refreshPendingRecordings()
    }

    private func markCurrentHistoryFailed() {
        guard let id = currentHistoryID else {
            rememberRestoreWaiting()
            return
        }
        var partial = history.entries.first(where: { $0.id == id })
            ?? pendingHistory.entries.first(where: { $0.id == id })
            ?? DictationHistory.Entry(id: id, date: Date(), text: DictationHistory.restoreWaitingText)
        if !partial.hasRecognizedText {
            partial.text = DictationHistory.restoreWaitingText
        }
        partial.processingState = .failed
        partial.audioFile = partial.audioFile ?? currentSession?.id.uuidString
        history.upsert(partial)
        pendingHistory.keep(partial)
        currentHistoryID = nil
    }

    private func showFailureHUD(_ message: String, canRetry: Bool, canCopy: Bool) {
        hud.showError(message, canRetry: canRetry, canCopy: canCopy)
        hud.hide(after: 6.0)
    }

    private func shortError(_ error: Error) -> String {
        if let relay = error as? RelayClient.ClientError {
            return relay.errorDescription ?? "音声認識に失敗しました"
        }
        return "音声認識に失敗しました"
    }

    private func copyLatestRecognizedText() {
        if let text = history.latestEntry?.hasRecognizedText == true ? history.latestEntry?.text : history.latest {
            ClipboardService.set(text)
            if history.latestFailed != nil {
                state.lastWarning = "最新の入力は復元待ちです。認識済みの文章をコピーしました。"
            } else {
                state.lastWarning = "認識した文章をコピーしました。"
            }
        }
    }

    private func keepAudioForRecovery() {
        // The WAV stays on disk so a failed or interrupted run can be retried.
        currentSession = nil
    }

    private func deliver(_ text: String, completion: (() -> Void)? = nil) {
        guard !text.isEmpty else {
            completion?()
            return
        }
        let behavior = OutputBehavior(rawValue: UserDefaults.standard.string(forKey: PrefKey.outputBehavior) ?? "") ?? .copyPaste
        switch behavior {
        case .copyOnly:
            ClipboardService.set(text)
            completion?()
        case .copyPaste:
            permissions.refresh()
            guard permissions.accessibilityTrusted else {
                // Paste needs Accessibility; the text is already on the clipboard,
                // so degrade gracefully and tell the user how to enable auto-paste.
                ClipboardService.set(text)
                state.setError(AppError(
                    "Couldn't auto-paste (copied to clipboard instead)",
                    hint: "grant Accessibility in System Settings → Privacy & Security"))
                permissions.openAccessibilitySettings()
                completion?()
                return
            }
            // Whatever was on the clipboard before comes back after the paste.
            TextInserter.insert(text, restoreClipboard: true, targetApp: targetApp) { [weak self] result in
                Task { @MainActor in
                    if result == .copiedOnly {
                        self?.state.setError(AppError(
                            "Nothing was focused to paste into (copied to clipboard instead)",
                            hint: "click where you want the text and press ⌘V"))
                    }
                    completion?()
                }
            }
        }
    }

    /// The user rewrote a past dictation to what they meant. Three things
    /// learn from it: the swaps are applied to every later transcript, names
    /// and jargon join the vocabulary that biases recognition, and the pair
    /// goes to the rewrite model with the user's other edits. Returns how many
    /// swaps were learned.
    @discardableResult
    func correctDictation(_ id: UUID, to text: String) -> Int {
        guard let original = history.correct(id, to: text),
              let entry = history.entries.first(where: { $0.id == id }) else { return 0 }
        // History edits stay on that entry. Automatic learning, dictionary
        // growth, and style-corpus updates are off for this prototype.
        if state.lastTranscript == original { state.lastTranscript = entry.text }
        return 0
    }

    /// Pastes the most recent dictation again at the cursor: the way back when
    /// a transcript went to the wrong window, or nowhere.
    func pasteLastDictation() {
        guard !state.isRecording, !state.isBusy, !selectionRewriteActive else { return }
        guard let text = history.latest else {
            state.lastWarning = "No dictation to paste yet."
            return
        }
        captureTargetApp()
        deliver(text)
    }

    /// Copies the most recent dictation without pasting it.
    func copyLastDictation() {
        if history.latestFailed != nil {
            if let text = history.latest {
                ClipboardService.set(text)
                state.lastWarning = "最新の入力は復元待ちです。その前の成功した入力をコピーしました。"
            } else {
                state.lastWarning = "最新の入力は復元待ちです。履歴から録音を再処理できます。"
            }
            return
        }
        guard let text = history.latest else {
            state.lastWarning = "コピーできる入力がまだありません。"
            return
        }
        ClipboardService.set(text)
        state.lastWarning = "直前の入力をコピーしました。"
    }

    func copyHistoryEntry(_ id: UUID) {
        guard let entry = history.entries.first(where: { $0.id == id }) else { return }
        ClipboardService.set(entry.text)
        state.lastWarning = "選んだ入力をコピーしました。"
    }

    // MARK: - helpers

    private func selectedLanguageCodes() -> Set<String> {
        let stored = UserDefaults.standard.string(forKey: PrefKey.preferredLanguages)
            ?? UserDefaults.standard.string(forKey: PrefKey.language)   // migrate legacy pref
            ?? ""
        return WhisperLanguage.codes(from: stored)
    }

    private func languageSelection() -> LanguageSelection {
        WhisperLanguage.selection(for: selectedLanguageCodes())
    }

    /// The language this recording was transcribed as, as an ISO 639-1 code, or
    /// `nil` when the model auto-detected freely and didn't tell us. Used to tag
    /// harvested samples so style stays per-language.
    private func transcribedLanguage() -> String? {
        // A single selected language pins every recording to it.
        let codes = selectedLanguageCodes()
        guard codes.count == 1, let only = codes.first, !only.isEmpty else { return nil }
        return LanguageDetector.normalize(only)
    }

    /// Language labels to hand `RewriteService` for cross-language repair.
    /// Opt-in (sends the transcript to the user's configured Rewrite provider)
    /// and only meaningful with 2+ languages selected — `[]` otherwise, so the
    /// app stays fully local unless the user turns this on.
    private func languageRepairHint() -> [String] {
        guard UserDefaults.standard.bool(forKey: PrefKey.languageRepairEnabled) else { return [] }
        let codes = selectedLanguageCodes()
        guard codes.count > 1 else { return [] }
        return WhisperLanguage.labels(for: codes)
    }

    /// Hybrid quick-action detection: instant local trigger match first, then
    /// (opt-in, short utterances only) LLM intent classification via the
    /// configured Rewrite provider. Nil means "ordinary dictation — paste it".
    private func resolveQuickAction(_ transcript: String) async -> QuickActionMatcher.Match? {
        let actions = quickActions.actions
        guard actions.contains(where: \.enabled) else { return nil }
        if let local = QuickActionMatcher.match(transcript, actions: actions) {
            return local
        }
        guard UserDefaults.standard.bool(forKey: PrefKey.quickActionsLLMFallback),
              transcript.count < 200,   // long dictation is never a command
              let cfg = aiConfig() else { return nil }
        state.setStatus(.rewriting)
        guard let match = await QuickActionClassifier.classify(transcript, actions: actions, config: cfg),
              let action = actions.first(where: { $0.id == match.actionID }) else { return nil }
        return QuickActionMatcher.Match(action: action, query: match.query)
    }

    /// Why the rewrite can't run. The on-device provider fails for a different
    /// reason than a missing API key, and "add an API key" would be useless
    /// advice when the real answer is a System Settings toggle.
    private func unconfiguredError() -> AppError {
        let pref = RewriteProvider(
            rawValue: UserDefaults.standard.string(forKey: PrefKey.aiProvider) ?? "")
            ?? .groq
        guard pref == .appleOnDevice else {
            return AppError("No rewrite model configured",
                            hint: "add an API key or a local model URL in Settings → AI")
        }
        let state = OnDeviceModelClient.availability()
        return AppError(state.summary, hint: state.recovery)
    }

    /// The one model configuration, shared by every caller that needs an LLM:
    /// selection rewrite, language repair, and quick-action classification.
    ///
    /// `nil` when nothing usable is configured, which callers turn into an
    /// actionable error rather than a silent no-op.
    private func aiConfig() -> RewriteService.Config? {
        let defaults = UserDefaults.standard
        let model = defaults.string(forKey: PrefKey.aiModel) ?? ""
        let key = Keychain.get(account: RewriteService.keychainAccount) ?? ""
        let providerPref = RewriteProvider(
            rawValue: defaults.string(forKey: PrefKey.aiProvider) ?? "") ?? .groq
        // Every provider but the on-device one is identified by a model name.
        guard providerPref == .appleOnDevice || !model.isEmpty else { return nil }
        switch providerPref {
        case .appleOnDevice:
            // Nothing to configure — but only offer it when the OS says the
            // model is actually usable, so an unavailable state surfaces as a
            // specific error rather than a generic "not configured".
            guard OnDeviceModelClient.availability().isAvailable else { return nil }
            return RewriteService.Config(provider: .appleOnDevice, model: "", apiKey: "")
        case .anthropic:
            guard !key.isEmpty else { return nil }
            return RewriteService.Config(provider: .anthropic, model: model, apiKey: key)
        case .openaiCompatible:
            // Locally-hosted servers need a URL but usually no key, so an empty
            // key is fine here — it just isn't sent.
            let base = defaults.string(forKey: PrefKey.aiBaseURL) ?? ""
            guard !base.isEmpty else { return nil }
            return RewriteService.Config(
                provider: .openaiCompatible(baseURL: base), model: model, apiKey: key)
        case .groq:
            let groqKey = Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? ""
            guard !groqKey.isEmpty else { return nil }
            return RewriteService.Config(
                provider: .openaiCompatible(baseURL: GroqTranscriptionClient.chatBaseURL),
                model: model.isEmpty ? GroqTranscriptionClient.defaultChatModel : model,
                apiKey: groqKey,
                timeout: 45)
        case .gemini:
            let geminiKey = Keychain.get(account: GeminiClient.keychainAccount) ?? ""
            guard !geminiKey.isEmpty else { return nil }
            return RewriteService.Config(
                provider: .gemini,
                model: model.isEmpty ? GeminiClient.defaultModel : model,
                apiKey: geminiKey,
                timeout: 20)
        }
    }

    private func formattingConfig() -> RewriteService.Config? {
        if APIConnectionMode.current == .relay {
            // Relay formatting does not need a local Groq key. A dummy config
            // keeps the existing formatter path; DictationFormatter switches
            // to the relay when this mode is on.
            return RewriteService.Config(
                provider: .openaiCompatible(baseURL: "https://relay.invalid/v1"),
                model: GroqTranscriptionClient.defaultChatModel,
                apiKey: "relay",
                timeout: 45
            )
        }
        return aiConfig()
    }

    private func transcriptionEngine() -> SpeechEngine {
        SpeechEngine(rawValue: UserDefaults.standard.string(forKey: PrefKey.transcriptionEngine) ?? "") ?? .groq
    }

    private func recognitionPrompt() -> String {
        VocabularySelector.recognitionPrompt(
            from: vocabulary.entries,
            includeReadings: UserDefaults.standard.bool(forKey: PrefKey.includeReadingsInPrompt)
        )
    }

    private struct DictationASR {
        var text: String
        var formatted: String? = nil
        var uploadSeconds: Double
        var recognizeSeconds: Double
        var formatSeconds: Double = 0
        var formatError: String? = nil
        var usedOnDevice = false
        var asrRequestsRemaining: String? = nil
        var asrResetRequests: String? = nil
    }

    private func transcribeDictation(samples: [Float], wav: Data? = nil, prompt: String) async throws -> DictationASR {
        switch transcriptionEngine() {
        case .local:
            let started = Date()
            let text = try await transcription.transcribe(
                samples: samples,
                selection: languageSelection(),
                vocabulary: vocabulary.terms,
                prompt: prompt)
            return DictationASR(text: text, uploadSeconds: 0, recognizeSeconds: Date().timeIntervalSince(started))
        case .groq:
            let language: String?
            switch languageSelection() {
            case .pinned(let code): language = code
            default: language = nil
            }
            let duration = Double(samples.count) / AudioRecorder.targetSampleRate
            let audio = wav ?? WAVEncoder.encode(samples: samples)
            if APIConnectionMode.current == .relay {
                let upload = AudioUpload.make(samples: samples)
                let started = Date()
                do {
                    let dictated = try await RelayClient.dictate(
                        audio: upload.data,
                        contentType: upload.contentType,
                        duration: upload.seconds,
                        language: language,
                        prompt: prompt,
                        dictionary: vocabulary.entries,
                        timeout: max(45, duration + 30)
                    )
                    let cleaned = TranscriptCleaner.stripTrailingCredits(dictated.text)
                    if TranscriptCleaner.isPromptEcho(cleaned, vocabulary: vocabulary.terms) {
                        return DictationASR(text: "", uploadSeconds: dictated.requestSeconds, recognizeSeconds: dictated.recognizeSeconds)
                    }
                    guard !cleaned.isEmpty else { throw TranscriptionService.TranscriptionError.empty }
                    return DictationASR(
                        text: cleaned,
                        formatted: dictated.formatted,
                        uploadSeconds: dictated.requestSeconds,
                        recognizeSeconds: dictated.recognizeSeconds,
                        formatSeconds: dictated.formatSeconds,
                        formatError: dictated.formatError,
                        asrRequestsRemaining: dictated.asrRequestsRemaining,
                        asrResetRequests: dictated.asrResetRequests
                    )
                } catch let error as RelayClient.ClientError {
                    guard case .http(404, _) = error else { throw error }
                    let text = try await RelayClient.transcribe(
                        wav: audio,
                        language: language,
                        prompt: prompt,
                        timeout: max(30, duration + 20)
                    )
                    let elapsed = Date().timeIntervalSince(started)
                    let cleaned = TranscriptCleaner.stripTrailingCredits(text)
                    guard !cleaned.isEmpty else { throw TranscriptionService.TranscriptionError.empty }
                    return DictationASR(text: cleaned, uploadSeconds: elapsed, recognizeSeconds: 0)
                }
            }
            let key = Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? ""
            guard !key.isEmpty else {
                throw GroqTranscriptionClient.ClientError.missingKey
            }
            let verbose = try await GroqTranscriptionClient.transcribeVerbose(
                wav: audio,
                apiKey: key,
                model: UserDefaults.standard.string(forKey: PrefKey.groqModel) ?? GroqTranscriptionClient.defaultModel,
                language: language,
                prompt: prompt,
                timeout: max(30, duration + 20),
                verbose: false
            )
            let cleaned = TranscriptCleaner.stripTrailingCredits(verbose.text)
            if TranscriptCleaner.isPromptEcho(cleaned, vocabulary: vocabulary.terms) {
                return DictationASR(text: "", uploadSeconds: verbose.uploadSeconds, recognizeSeconds: verbose.recognizeSeconds)
            }
            guard !cleaned.isEmpty else { throw TranscriptionService.TranscriptionError.empty }
            return DictationASR(
                text: cleaned,
                uploadSeconds: verbose.uploadSeconds,
                recognizeSeconds: verbose.recognizeSeconds
            )
        }
    }

    private func startRecordingTicker() {
        stopRecordingTicker()
        recordingTicker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickRecording() }
        }
        if let recordingTicker { RunLoop.main.add(recordingTicker, forMode: .common) }
    }

    private func stopRecordingTicker() {
        recordingTicker?.invalidate()
        recordingTicker = nil
    }

    private func tickRecording() {
        guard state.isRecording, let started = recordingStartedAt else { return }
        let samples = recorder.snapshot()
        // A device change can leave the engine running with no tap. Silence still
        // produces buffers, so a sample count that stops growing means capture died.
        if samples.count > lastCapturedSampleCount {
            lastCapturedSampleCount = samples.count
            lastCaptureGrowthAt = Date()
        } else if Date().timeIntervalSince(lastCaptureGrowthAt) > 1.5 {
            recorder.resumeAfterInputChange()
            lastCaptureGrowthAt = Date()
        }
        archive.flush(samples: samples)
        let elapsed = Date().timeIntervalSince(started)
        let maxDuration = TimeInterval(UserDefaults.standard.integer(forKey: PrefKey.maxRecordingSeconds).nonZero ?? 600)
        let countdown = TimeInterval(UserDefaults.standard.integer(forKey: PrefKey.countdownSeconds).nonZero ?? 60)
        let remaining = maxDuration - elapsed
        hud.update(
            elapsed: elapsed,
            remaining: remaining <= countdown ? remaining : nil,
            maxDuration: maxDuration,
            level: min(1, max(0, (AudioLevel.loudestWindowDB(samples.suffix(1600).map { $0 }) + 50) / 40))
        )
        if elapsed >= maxDuration {
            DevLog.write("end: reached max duration")
            endHeldRecording(silent: false, toggled: true)
        }
    }

    private func observeSleep() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.isRecording else { return }
                self.archive.flush(samples: self.recorder.snapshot())
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.history.purgeExpired()
                self?.refreshPendingRecordings()
            }
        }
    }

    private func refreshPendingRecordings() {
        state.pendingRecordingCount = archive.pendingSessions().count
        state.pendingRecordingBytes = archive.pendingByteCount()
    }

    func pendingRecordingSessions() -> [RecordingArchive.Session] {
        archive.pendingSessions()
    }

    func discardPendingRecording(_ id: UUID) {
        guard !state.isRecording, !state.isBusy else { return }
        guard let session = archive.session(id: id) else {
            refreshPendingRecordings()
            return
        }
        archive.delete(session)
        if let entry = history.entries.first(where: { $0.audioFile == id.uuidString })
            ?? pendingHistory.entries.first(where: { $0.audioFile == id.uuidString }) {
            history.delete(entry.id)
            pendingHistory.remove(entry.id)
        }
        refreshPendingRecordings()
        if state.pendingRecordingCount > 0 {
            state.lastWarning = "未処理の録音が \(state.pendingRecordingCount) 件あります。履歴から復元または削除できます。"
        } else {
            state.lastWarning = nil
        }
    }

    func discardAllPendingRecordings() {
        guard !state.isRecording, !state.isBusy else { return }
        for session in archive.pendingSessions() {
            archive.delete(session)
            if let entry = history.entries.first(where: { $0.audioFile == session.id.uuidString })
                ?? pendingHistory.entries.first(where: { $0.audioFile == session.id.uuidString }) {
                history.delete(entry.id)
                pendingHistory.remove(entry.id)
            }
        }
        refreshPendingRecordings()
        state.lastWarning = nil
    }

    private func offerPendingRecordings() {
        refreshPendingRecordings()
        let pending = state.pendingRecordingCount
        guard pending > 0 else { return }
        if archive.pendingNeedsAttention() || pendingHistory.needsAttention {
            state.lastWarning = "未処理または未同期のデータが残っています。確認するまで削除しません。"
        } else {
            state.lastWarning = "未処理の録音が \(pending) 件あります。メニューから復元または削除できます。"
        }
    }

    func recoverLatestRecording() {
        guard !state.isRecording, !state.isBusy else { return }
        let session = currentSession ?? archive.pendingSessions().first
        guard let session,
              let samples = archive.loadWAV(session: session), !samples.isEmpty else {
            state.lastWarning = "復元できる録音がありません。"
            return
        }
        currentSession = session
        if let bundle = session.targetBundleID {
            targetApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        } else {
            targetApp = nil
        }
        currentHistoryID = currentHistoryID
            ?? history.entries.first(where: { $0.audioFile == session.id.uuidString })?.id
            ?? pendingHistory.entries.first(where: { $0.audioFile == session.id.uuidString })?.id
        recoveryStoresHistoryOnly = AppPaths.isLab
        pipelineStopStarted = Date()
        pipelineFinalizeSeconds = 0
        state.setStatus(.transcribing)
        hud.showPhase(.recognizing)
        Task { await finishPipeline(samples: samples) }
    }

    /// Deletes the newest unfinished recording only after the user chooses to.
    func discardLatestPendingRecording() {
        guard !state.isRecording, !state.isBusy else { return }
        guard let session = archive.pendingSessions().first else {
            refreshPendingRecordings()
            state.lastWarning = "削除できる録音がありません。"
            return
        }
        archive.delete(session)
        refreshPendingRecordings()
        if state.pendingRecordingCount > 0 {
            state.lastWarning = "未処理の録音が \(state.pendingRecordingCount) 件あります。メニューから復元または削除できます。"
        } else {
            state.lastWarning = nil
        }
    }

    func recoverHistoryEntry(_ id: UUID) {
        guard let entry = history.entries.first(where: { $0.id == id })
                ?? pendingHistory.entries.first(where: { $0.id == id }),
              let audio = entry.audioFile,
              let sessionID = UUID(uuidString: audio),
              let session = archive.session(id: sessionID) else {
            recoverLatestRecording()
            return
        }
        currentSession = session
        currentHistoryID = entry.id
        if let bundle = entry.targetBundleID {
            targetApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        }
        recoverLatestRecording()
    }

    /// Formats a past dictation again from the kept raw transcript. Normal
    /// dictation never waits for this; it is only used from History.
    func reformatDictation(_ id: UUID) {
        guard !state.isRecording, !state.isBusy else { return }
        guard var entry = history.entries.first(where: { $0.id == id }),
              let raw = entry.rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return }
        guard let cfg = formattingConfig() else {
            state.lastWarning = "文章整形用のAPIキーが未設定のため、再整形できません。"
            return
        }
        state.setStatus(.rewriting)
        Task {
            let related = VocabularySelector.relatedEntries(in: raw, entries: vocabulary.entries)
            let outcome = await DictationFormatter.format(raw, related: related, config: cfg)
            entry.formattedText = outcome.formattedAttempt ?? outcome.text
            if outcome.failure == nil {
                entry.text = outcome.text
                entry.formattingRejected = nil
            } else {
                entry.formattingRejected = true
                state.lastWarning = (outcome.failure ?? "文章整形に失敗しました") + " 認識原文はそのまま残しています。"
            }
            history.update(entry)
            if case .error = state.status {} else { state.setStatus(.idle) }
        }
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
