import Foundation
import SwiftUI
import AppKit

/// Keys for `@AppStorage` / `UserDefaults`-backed preferences.
enum PrefKey {
    static let selectedModel = "selectedModel"
    static let outputBehavior = "outputBehavior"          // "copyPaste" | "copyOnly"
    static let fnEnabled = "fnEnabled"
    static let fnMode = "fnMode"                           // "holdPTT" | "doubleTapToggle"
    // One model configuration, shared by everything that talks to an LLM:
    // selection rewrite, language repair, and quick-action classification.
    static let aiProvider = "aiProvider"                  // "anthropic" | "openaiCompatible" | "appleOnDevice"
    static let aiModel = "aiModel"
    static let aiBaseURL = "aiBaseURL"                    // for openaiCompatible (e.g. a local server)
    static let language = "language"                       // legacy single-language hint, "" = auto
    static let preferredLanguages = "preferredLanguages"   // comma-joined ISO codes; empty = auto-detect all
    static let languageRepairEnabled = "languageRepairEnabled"   // opt-in: AI-repair cross-language mixups (sends transcript to your AI provider); off by default to stay fully local
    static let smartRewriteHotkey = "smartRewriteHotkey"             // one key: rewrite a selection, else dictate
    static let smartRewriteFallback = "smartRewriteFallback"         // what to do when an app won't report its selection
    static let styleLearningEnabled = "styleLearningEnabled"           // harvest your writing to match your voice over time
    static let dismissedStyleProposals = "dismissedStyleProposals"     // mined rules the user has declined
    static let soundsEnabled = "soundsEnabled"            // master sound toggle
    static let inputDeviceUID = "inputDeviceUID"          // audio input device UID, "" = system default
    static let soundVolume = "soundVolume"                // 0.0...1.0
    static let quickActionsEnabled = "quickActionsEnabled"        // opt-in voice quick actions
    static let quickActionsLLMFallback = "quickActionsLLMFallback" // opt-in: AI intent detection when no trigger matches (sends transcript to your AI provider)
    static let quickActionsModifier = "quickActionsModifier"      // modifier held at recording start to arm quick actions; "none" = always armed
    static let transcriptionEngine = "transcriptionEngine"        // "groq" | "local"
    static let groqModel = "groqModel"
    static let formattingEnabled = "formattingEnabled"
    static let includeReadingsInPrompt = "includeReadingsInPrompt"
    static let maxRecordingSeconds = "maxRecordingSeconds"
    static let countdownSeconds = "countdownSeconds"
    static let setupCompleted = "vtypeSetupCompleted"
    /// localOnly | longTerm | statsOnly. Cloud history stays off until the user opts in.
    static let cloudHistoryMode = "cloudHistoryMode"
    static let sheetsSpreadsheetID = "sheetsSpreadsheetID"
    static let sheetsSpreadsheetURL = "sheetsSpreadsheetURL"
    static let sheetsLastSyncAt = "sheetsLastSyncAt"
    /// Set before the one automatic relaunch that applies a fresh Input
    /// Monitoring grant. Cleared once the Fn tap is running.
    static let inputMonitoringRelaunched = "vtypeInputMonitoringRelaunched"
    /// "direct" keeps the personal Groq key on this Mac. "relay" sends audio
    /// through the shared lab server. Direct remains the default so VType 0.1
    /// personal use keeps working.
    static let apiConnectionMode = "apiConnectionMode"
    static let relayBaseURL = "relayBaseURL"
    static let labAPIBaseURL = "labAPIBaseURL"
    static let labSiteOrigin = "labSiteOrigin"
}

enum APIConnectionMode: String, CaseIterable, Identifiable {
    case direct, relay
    var id: String { rawValue }
    var label: String {
        switch self {
        case .direct: return "このMacのAPIキーで直接接続"
        case .relay: return "共通API中継を使う"
        }
    }

    static var current: APIConnectionMode {
        APIConnectionMode(rawValue: UserDefaults.standard.string(forKey: PrefKey.apiConnectionMode) ?? "") ?? .direct
    }
}

enum SpeechEngine: String, CaseIterable, Identifiable {
    case groq, local
    var id: String { rawValue }
    var label: String {
        switch self {
        case .groq: return "Groq Whisper（クラウド）"
        case .local: return "このMacのWhisper（オフライン）"
        }
    }
}

/// Modifier key that must be held when recording starts for quick actions to
/// be considered — so ordinary dictation can never accidentally trigger an
/// action. Works with any recording shortcut, including fn/Globe (e.g. 🌐+⌘).
enum QuickActionModifier: String, CaseIterable, Identifiable {
    case none, command, option, control, shift
    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "常に有効"
        case .command: return "⌘ Command"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shift: return "⇧ Shift"
        }
    }

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .none: return []
        case .command: return .command
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        }
    }
}

enum OutputBehavior: String, CaseIterable, Identifiable {
    case copyPaste, copyOnly
    var id: String { rawValue }
    var label: String { self == .copyPaste ? "カーソル位置へ貼り付け" : "クリップボードへコピーのみ" }
}

enum FnMode: String, CaseIterable, Identifiable {
    case pressToggle, holdPTT, doubleTapToggle
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pressToggle: return "Fnを押して開始 / 停止"
        case .holdPTT: return "Fnを押している間だけ録音"
        case .doubleTapToggle: return "Fnを2回押して切り替え"
        }
    }
}

enum RewriteProvider: String, CaseIterable, Identifiable {
    case groq, gemini, anthropic, openaiCompatible, appleOnDevice
    var id: String { rawValue }
    var label: String {
        switch self {
        case .groq: return "Groq LLM"
        case .gemini: return "Gemini Flash-Lite"
        case .anthropic: return "Anthropic (Claude)"
        case .openaiCompatible: return "OpenAI互換"
        case .appleOnDevice: return "Apple Intelligence（このMac）"
        }
    }
    /// Sensible default model per provider. Rewriting your prose is the
    /// demanding job this config serves, so the default is a capable tier
    /// rather than the cheapest one. The on-device model isn't chosen by name.
    var defaultModel: String {
        switch self {
        case .groq: return GroqTranscriptionClient.defaultChatModel
        case .gemini: return GeminiClient.defaultModel
        case .anthropic: return "claude-opus-4-8"
        case .openaiCompatible: return "gpt-5.4-mini"
        case .appleOnDevice: return ""
        }
    }
    /// True when the provider runs entirely on this Mac — nothing leaves it,
    /// and no API key is involved.
    var isLocal: Bool { self == .appleOnDevice }
}

/// A selectable transcription language. `code` is the ISO-639-1 hint passed to
/// WhisperKit (empty string = auto-detect). All multilingual Whisper models
/// support these; the list is a curated set of the most widely spoken languages
/// and is trivial to extend — Whisper recognizes ~99 languages in total.
struct WhisperLanguage: Identifiable, Hashable {
    let code: String   // "" = auto-detect
    let label: String
    var id: String { code }

    static let known: [WhisperLanguage] = [
        .init(code: "",   label: "Auto-detect"),
        .init(code: "en", label: "English"),
        .init(code: "de", label: "German"),
        .init(code: "es", label: "Spanish"),
        .init(code: "fr", label: "French"),
        .init(code: "it", label: "Italian"),
        .init(code: "pt", label: "Portuguese"),
        .init(code: "nl", label: "Dutch"),
        .init(code: "ru", label: "Russian"),
        .init(code: "pl", label: "Polish"),
        .init(code: "uk", label: "Ukrainian"),
        .init(code: "tr", label: "Turkish"),
        .init(code: "ar", label: "Arabic"),
        .init(code: "hi", label: "Hindi"),
        .init(code: "zh", label: "Chinese"),
        .init(code: "ja", label: "Japanese"),
        .init(code: "ko", label: "Korean"),
        .init(code: "sv", label: "Swedish"),
        .init(code: "id", label: "Indonesian")
    ]

    /// Falls back to auto-detect for any stored code not in the list.
    static func label(for code: String) -> String {
        known.first { $0.code == code }?.label ?? "Auto-detect"
    }

    /// Decodes the comma-joined `preferredLanguages` pref into a set of codes.
    static func codes(from stored: String) -> Set<String> {
        Set(stored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
    }

    /// Encodes a set of codes back into the stored comma-joined form. Order
    /// follows `known` so the value is stable.
    static func string(from codes: Set<String>) -> String {
        known.map(\.code).filter { codes.contains($0) }.joined(separator: ",")
    }

    /// Human-readable summary for the picker label.
    static func summary(for codes: Set<String>) -> String {
        if codes.isEmpty { return "Auto-detect (all)" }
        return labels(for: codes).joined(separator: ", ")
    }

    /// Catalog-ordered labels for a set of codes (e.g. for an LLM prompt hint).
    static func labels(for codes: Set<String>) -> [String] {
        known.filter { codes.contains($0.code) }.map(\.label)
    }

    /// The language policy for a given selection: exactly one selected → pin
    /// it; none → free auto-detect; several → detect, but only among those.
    static func selection(for codes: Set<String>) -> LanguageSelection {
        switch codes.count {
        case 0: return .auto
        case 1: return .pinned(codes.first!)
        default: return .restricted(codes)
        }
    }

    /// Given detection output, the language to pin: the detected language if
    /// the user selected it, otherwise the best-scoring selected candidate —
    /// so detection can never land on a language outside the selection.
    static func pick(detected: String, probs: [String: Float], among candidates: Set<String>) -> String {
        if candidates.contains(detected) { return detected }
        return candidates.max { (probs[$0] ?? 0) < (probs[$1] ?? 0) } ?? ""
    }
}

/// How the transcriber should choose the language of a recording.
enum LanguageSelection: Equatable {
    case auto                      // no preference — the model detects freely
    case pinned(String)            // exactly one language, always
    case restricted(Set<String>)   // detect, but only among these codes
}

/// Defaults applied on first launch.
enum DefaultPref {

    /// Folds the two old model configurations into `ai*`.
    ///
    /// Until now the app carried a `rewrite*` config (LLM cleanup of every
    /// dictated transcript, since removed) and a `selectionRewrite*` one, which
    /// happened to share a single Keychain entry. Users who upgrade have one or
    /// both set, and silently reverting them to defaults would look like the
    /// app forgot their API setup.
    ///
    /// `selectionRewrite*` wins: it configures the feature that survives, so
    /// it's the one the user chose deliberately and most recently. The Keychain
    /// account is deliberately *not* renamed — the key lives under
    /// `rewrite-api-key` and moving it would strand it.
    ///
    /// Must run before `registerDefaults()`, which populates the registration
    /// domain and would make the "never set" check below read as "already set".
    static func migrateLegacyAIConfig(_ d: UserDefaults = .standard) {
        guard d.object(forKey: PrefKey.aiProvider) == nil else { return }

        let legacy: [(provider: String, model: String, baseURL: String)] = [
            ("selectionRewriteProvider", "selectionRewriteModel", "selectionRewriteBaseURL"),
            ("rewriteProvider", "rewriteModel", "rewriteBaseURL")
        ]
        for keys in legacy {
            guard let provider = d.string(forKey: keys.provider) else { continue }
            d.set(provider, forKey: PrefKey.aiProvider)
            if let model = d.string(forKey: keys.model) { d.set(model, forKey: PrefKey.aiModel) }
            if let base = d.string(forKey: keys.baseURL) { d.set(base, forKey: PrefKey.aiBaseURL) }
            break
        }

        // Drop the old keys either way, so a later downgrade-then-upgrade can't
        // resurrect a stale config over the migrated one.
        for keys in legacy {
            [keys.provider, keys.model, keys.baseURL].forEach(d.removeObject(forKey:))
        }
        ["rewriteEnabled", "rewritePrompt"].forEach(d.removeObject(forKey:))
    }

    /// Bumped whenever a release retires or reshapes a stored setting.
    static let settingsVersion = 2
    static let settingsVersionKey = "settingsVersion"

    /// Settings that earlier versions stored and this one no longer has.
    /// Version 2 removed realtime mode, made clipboard restore permanent, and
    /// removed usage telemetry along with the random ID it kept.
    static let retiredKeys = [
        "transcriptionMode", "realtimeInsertion", "restoreClipboard",
        "telemetryEnabled", "telemetryPrompted", "telemetryDistinctID", "telemetryReportedCrashes",
    ]

    /// Brings an older install's stored settings up to this version, once, on
    /// the first launch after updating. Nothing the user chose that still
    /// exists is touched: retired settings are dropped, so they can't come
    /// back to life if a later version reuses a name, and everything else
    /// keeps its value. Someone who had realtime mode selected simply gets
    /// ordinary dictation.
    ///
    /// Safe to run on a fresh install and safe to run twice.
    static func migrateRetiredSettings(_ d: UserDefaults = .standard) {
        guard d.integer(forKey: settingsVersionKey) < settingsVersion else { return }
        retiredKeys.forEach(d.removeObject(forKey:))
        d.set(settingsVersion, forKey: settingsVersionKey)
    }

    /// First launch of this prototype: cloud dictation, Japanese, Fn, no style
    /// learning. Runs only when the new engine key has never been stored, so a
    /// later user choice is left alone.
    static func migratePrototypeDefaults(_ d: UserDefaults = .standard) {
        guard d.object(forKey: PrefKey.transcriptionEngine) == nil else { return }
        d.set(SpeechEngine.groq.rawValue, forKey: PrefKey.transcriptionEngine)
        d.set(GroqTranscriptionClient.defaultModel, forKey: PrefKey.groqModel)
        d.set(true, forKey: PrefKey.formattingEnabled)
        d.set(false, forKey: PrefKey.includeReadingsInPrompt)
        d.set(600, forKey: PrefKey.maxRecordingSeconds)
        d.set(60, forKey: PrefKey.countdownSeconds)
        d.set(true, forKey: PrefKey.fnEnabled)
        d.set(FnMode.pressToggle.rawValue, forKey: PrefKey.fnMode)
        d.set("ja", forKey: PrefKey.language)
        d.set("ja", forKey: PrefKey.preferredLanguages)
        d.set(false, forKey: PrefKey.styleLearningEnabled)
        d.set(RewriteProvider.groq.rawValue, forKey: PrefKey.aiProvider)
        d.set(RewriteProvider.groq.defaultModel, forKey: PrefKey.aiModel)
        d.set(GroqTranscriptionClient.chatBaseURL, forKey: PrefKey.aiBaseURL)
    }

    /// The first prototype defaulted formatting to Gemini. Switch that default
    /// to Groq once, so recognition and cleanup share one API key. A later
    /// choice of Gemini is left alone.
    static func migrateGroqFormattingDefault(_ d: UserDefaults = .standard) {
        let flag = "groqFormattingDefaultApplied"
        guard d.object(forKey: flag) == nil else { return }
        let provider = d.string(forKey: PrefKey.aiProvider)
        if provider == nil || provider == RewriteProvider.gemini.rawValue {
            d.set(RewriteProvider.groq.rawValue, forKey: PrefKey.aiProvider)
            d.set(RewriteProvider.groq.defaultModel, forKey: PrefKey.aiModel)
            d.set(GroqTranscriptionClient.chatBaseURL, forKey: PrefKey.aiBaseURL)
        }
        d.set(true, forKey: flag)
    }

    /// Long dictation is hard to do while holding fn. Switch the prototype
    /// default from hold-to-talk to press-to-toggle once.
    static func migrateFnToggleDefault(_ d: UserDefaults = .standard) {
        let flag = "fnPressToggleDefaultApplied"
        guard d.object(forKey: flag) == nil else { return }
        let mode = d.string(forKey: PrefKey.fnMode)
        if mode == nil || mode == FnMode.holdPTT.rawValue {
            d.set(FnMode.pressToggle.rawValue, forKey: PrefKey.fnMode)
        }
        d.set(true, forKey: PrefKey.fnEnabled)
        d.set(true, forKey: flag)
    }

    /// Lab installs start quiet. Existing saved choices are left alone after
    /// the first launch of this version.
    static func migrateQuietSounds(_ d: UserDefaults = .standard) {
        let flag = "vtypeQuietSoundsApplied"
        guard d.object(forKey: flag) == nil else { return }
        d.set(true, forKey: PrefKey.soundsEnabled)
        d.set(0.22, forKey: PrefKey.soundVolume)
        d.set(true, forKey: SoundEvent.start.enabledKey)
        d.set(true, forKey: SoundEvent.stop.enabledKey)
        d.set(false, forKey: SoundEvent.toggle.enabledKey)
        d.set(false, forKey: SoundEvent.done.enabledKey)
        d.set(true, forKey: flag)
    }

    /// Lab builds keep the shared relay, model, and formatting path fixed.
    static func pinLabSharedAPI(_ d: UserDefaults = .standard) {
        d.set(APIConnectionMode.relay.rawValue, forKey: PrefKey.apiConnectionMode)
        d.set(SpeechEngine.groq.rawValue, forKey: PrefKey.transcriptionEngine)
        d.set(GroqTranscriptionClient.defaultModel, forKey: PrefKey.groqModel)
        d.set(RewriteProvider.groq.rawValue, forKey: PrefKey.aiProvider)
        d.set(GroqTranscriptionClient.defaultChatModel, forKey: PrefKey.aiModel)
        d.set(GroqTranscriptionClient.chatBaseURL, forKey: PrefKey.aiBaseURL)
        if !AppPaths.labRelayBaseURL.isEmpty {
            d.set(AppPaths.labRelayBaseURL, forKey: PrefKey.relayBaseURL)
        }
    }

    static func registerDefaults() {
        var defaults: [String: Any] = [:]
        for event in SoundEvent.allCases {
            defaults[event.enabledKey] = event.defaultEnabled
        }
        UserDefaults.standard.register(defaults: defaults)
        UserDefaults.standard.register(defaults: [
            PrefKey.soundsEnabled: true,
            PrefKey.soundVolume: 0.22,
            PrefKey.selectedModel: "base",
            PrefKey.outputBehavior: OutputBehavior.copyPaste.rawValue,
            PrefKey.fnEnabled: true,
            PrefKey.fnMode: FnMode.pressToggle.rawValue,
            PrefKey.aiProvider: RewriteProvider.groq.rawValue,
            PrefKey.aiModel: RewriteProvider.groq.defaultModel,
            PrefKey.aiBaseURL: GroqTranscriptionClient.chatBaseURL,
            PrefKey.smartRewriteHotkey: false,   // opt-in: it changes what the dictation key does
            PrefKey.smartRewriteFallback: SmartHotkeyFallback.dictate.rawValue,
            PrefKey.styleLearningEnabled: false,

            PrefKey.language: "ja",
            PrefKey.preferredLanguages: "ja",
            PrefKey.inputDeviceUID: "",   // follow system default
            PrefKey.quickActionsEnabled: false,
            PrefKey.quickActionsLLMFallback: false,
            PrefKey.quickActionsModifier: QuickActionModifier.command.rawValue,
            PrefKey.transcriptionEngine: SpeechEngine.groq.rawValue,
            PrefKey.groqModel: GroqTranscriptionClient.defaultModel,
            PrefKey.formattingEnabled: true,
            PrefKey.includeReadingsInPrompt: false,
            PrefKey.maxRecordingSeconds: 600,
            PrefKey.countdownSeconds: 60,
            PrefKey.apiConnectionMode: (AppPaths.usesLabRelay ? APIConnectionMode.relay : APIConnectionMode.direct).rawValue,
            PrefKey.relayBaseURL: AppPaths.isDev ? "http://127.0.0.1:8787" : (AppPaths.isLab ? AppPaths.labRelayBaseURL : ""),
            PrefKey.labAPIBaseURL: AppPaths.isDev ? "http://127.0.0.1:8790" : "https://ta-rabo-works.vercel.app",
            PrefKey.labSiteOrigin: AppPaths.isDev ? "http://127.0.0.1:8888" : "https://works.ta-rabo.com",
            PrefKey.cloudHistoryMode: CloudHistoryMode.localOnly.rawValue
        ])
    }
}

enum CloudHistoryMode: String, CaseIterable, Identifiable {
    case localOnly
    case longTerm
    case statsOnly

    /// Lab and Dev builds can offer optional Sheets history. Personal VType stays local.
    static var syncAvailable: Bool { AppPaths.usesLabRelay }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .localOnly: return "このMacだけに保存"
        case .longTerm: return "クラウドへ長期保存"
        case .statsOnly: return "利用統計だけ保存"
        }
    }

    var syncState: DictationHistory.CloudSyncState {
        guard Self.syncAvailable else { return .localOnly }
        switch self {
        case .localOnly: return .localOnly
        case .longTerm: return .pending
        case .statsOnly: return .statsOnly
        }
    }

    static var current: CloudHistoryMode {
        guard syncAvailable else { return .localOnly }
        return CloudHistoryMode(rawValue: UserDefaults.standard.string(forKey: PrefKey.cloudHistoryMode) ?? "") ?? .localOnly
    }

    static func pinLocalOnlyUntilCloudSyncExists() {
        guard !syncAvailable else { return }
        UserDefaults.standard.set(CloudHistoryMode.localOnly.rawValue, forKey: PrefKey.cloudHistoryMode)
    }
}
