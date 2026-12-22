import SwiftUI
import KeyboardShortcuts

private let d = UserDefaults.standard

// MARK: - Shell

private enum SettingsPane: String, CaseIterable, Identifiable {
    case history, vocabulary, general, controls, speechAI, permissions, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .history:     return "履歴"
        case .vocabulary:  return "辞書"
        case .general:     return "一般"
        case .controls:    return "操作"
        case .speechAI:    return "音声・AI"
        case .permissions: return "権限"
        case .about:       return "VTypeについて"
        }
    }

    var symbol: String {
        switch self {
        case .history:     return "clock.arrow.circlepath"
        case .vocabulary:  return "character.book.closed"
        case .general:     return "gearshape"
        case .controls:    return "keyboard"
        case .speechAI:    return "waveform"
        case .permissions: return "lock.shield"
        case .about:       return "info.circle"
        }
    }

    /// One line under the page title, where the page needs introducing.
    var subtitle: String? {
        switch self {
        case .vocabulary:
            return "正しい表記を登録します。読みと別表記は任意です。"
        case .history:
            return "最新10件をこのMacに残します。貼り付けに失敗しても内容は残ります。"
        case .speechAI:
            return "認識と整形の設定です。開発者向けの項目は詳細設定にまとめています。"
        default:
            return nil
        }
    }
}

struct SettingsView: View {
    @ObservedObject var coordinator: Coordinator
    @State private var pane: SettingsPane = .history
    @AppStorage("settingsSidebarCollapsed") private var sidebarCollapsed = false

    var body: some View {
        VStack(spacing: 0) {
            rail
            Rectangle().fill(Looped.rule).frame(height: 1)
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(Looped.rule).frame(width: 1)
                VStack(alignment: .leading, spacing: 0) {
                    header
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .font(.sans(13))
        .foregroundStyle(Looped.ink)
        .tint(Looped.accentFill)
        .background(Looped.paper)
        .containerBackground(Looped.paper, for: .window)
        .navigationTitle("VType")
        .toolbar(removing: .title)   // the rail carries the name
        .railTitlebar()
        .onAppear { applyPendingPane() }
        .onReceive(NotificationCenter.default.publisher(for: SettingsNavigation.note)) { note in
            if let raw = note.object as? String, let next = SettingsPane(rawValue: raw) {
                pane = next
            }
        }
    }

    private func applyPendingPane() {
        let raw = UserDefaults.standard.string(forKey: SettingsNavigation.paneKey) ?? ""
        if let next = SettingsPane(rawValue: raw) { pane = next }
    }

    /// Slim header under the title bar. Window controls rest in its left edge
    /// and the whole bar drags the window.
    private var rail: some View {
        HStack(spacing: 8) {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundStyle(Looped.ink)
            Text("VType")
                .font(.sans(14, weight: 500))
                .foregroundStyle(Looped.ink)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Looped.railHeight)
        .background(Looped.paper)
        .accessibilityHidden(true)
    }

    /// The app sidebar rail: items run edge to edge, and it collapses to an
    /// icon rail from the toggle in its foot (or ⌘B).
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsPane.allCases) { item in
                        SidebarItem(pane: item, selected: pane == item,
                                    collapsed: sidebarCollapsed) { pane = item }
                    }
                }
                .padding(.top, 20)
            }
            .scrollIndicators(.hidden)

            Rectangle().fill(Looped.rule).frame(height: 1)
            HStack(spacing: 9) {
                if !sidebarCollapsed {
                    Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                        .font(.sans(11))
                        .foregroundStyle(Looped.ink3)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                SidebarToggle(collapsed: sidebarCollapsed) {
                    withAnimation(.easeInOut(duration: 0.16)) { sidebarCollapsed.toggle() }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, sidebarCollapsed ? 0 : 20)
            .frame(height: Looped.footHeight)
        }
        .frame(width: sidebarCollapsed ? 56 : 218)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Looped.mist)
        .clipped()
    }

    @ViewBuilder private var header: some View {
        if pane != .history {
            VStack(alignment: .leading, spacing: 6) {
                Text(pane.title)
                    .font(.sans(24, weight: 500))
                    .foregroundStyle(Looped.ink)
                if let subtitle = pane.subtitle {
                    Text(subtitle).lpCaption().frame(maxWidth: 520, alignment: .leading)
                }
            }
            .padding(.horizontal, Looped.gutter)
            .padding(.top, 22)
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder private var content: some View {
        switch pane {
        case .history:     HistoryPane(coordinator: coordinator)
        case .vocabulary:  VocabularyPane(vocabulary: coordinator.vocabulary)
        case .general:     GeneralPane(coordinator: coordinator)
        case .controls:    ControlsPane(coordinator: coordinator)
        case .speechAI:    SpeechAIPane(coordinator: coordinator)
        case .permissions: PermissionsTab(permissions: coordinator.permissions)
        case .about:       AboutTab(coordinator: coordinator)
        }
    }
}

/// Selected: accent text and a small edge marker. Hover is flat shade on
/// selected and unselected items alike.
private struct SidebarItem: View {
    let pane: SettingsPane
    let selected: Bool
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 13, weight: .light))
                    .frame(width: 16)
                if !collapsed {
                    Text(pane.title)
                        .font(.sans(12, weight: selected ? 500 : 400))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(selected ? Looped.ink : (hovering ? Looped.ink : Looped.ink2))
            .padding(.horizontal, collapsed ? 0 : 16).padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Looped.accentWash : hovering ? Looped.paper : .clear)
                    .padding(.horizontal, collapsed ? 6 : 10)
            )
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(Looped.accentFill)
                        .frame(width: 3, height: 16)
                        .padding(.leading, collapsed ? 8 : 14)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(collapsed ? pane.title : "")
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The quiet square control in the sidebar's foot that collapses the rail.
private struct SidebarToggle: View {
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: collapsed ? "chevron.right.2" : "chevron.left.2")
                .font(.system(size: 11, weight: .light))
                .foregroundStyle(hovering ? Looped.ink : Looped.ink3)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(hovering ? Looped.paper : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("b", modifiers: .command)
        .help(collapsed ? "サイドバーを開く · ⌘B" : "サイドバーを閉じる · ⌘B")
        .accessibilityLabel(collapsed ? "サイドバーを開く" : "サイドバーを閉じる")
    }
}

// MARK: - Saving

/// Settings save as they change; there is no Save button. A page puts one of
/// these at its foot with everything it edits as `key`.
private struct AutoSave<Key: Equatable>: View {
    let key: Key
    let save: () -> Void

    var body: some View {
        Color.clear.frame(height: 0)
            .onChange(of: key) { save() }
    }
}

/// A page's foot, for actions on the page as a whole. The same height as the
/// sidebar's foot, so the two rules meet in one line across the window.
struct FooterBar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Rule()
            HStack(spacing: 8) { content() }
                .padding(.horizontal, Looped.gutter)
                .frame(height: Looped.footHeight)
        }
    }
}

private func options<T: CaseIterable & RawRepresentable>(
    _ type: T.Type, label: (T) -> String
) -> [(value: String, label: String)] where T.RawValue == String {
    T.allCases.map { ($0.rawValue, label($0)) }
}

// MARK: - Combined panes

private struct GeneralPane: View {
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        PaneScroll {
            GeneralTab(coordinator: coordinator, embedded: true)
            if AppPaths.isLab {
                SettingSection("研究室アカウント") {
                    LabRelayStatusSettings()
                }
            }
            StatusTab(state: coordinator.state, embedded: true)
        }
    }
}

private struct ControlsPane: View {
    @ObservedObject var coordinator: Coordinator

    var body: some View {
        PaneScroll {
            HotkeysTab(coordinator: coordinator, embedded: true)
            SoundsTab(embedded: true)
        }
    }
}

private struct SpeechAIPane: View {
    @ObservedObject var coordinator: Coordinator
    @State private var showAdvanced = false

    var body: some View {
        PaneScroll {
            ModelTab(coordinator: coordinator, embedded: true, advanced: false)
            AITab(embedded: true, advanced: true)
            DisclosureGroup(isExpanded: $showAdvanced) {
                ModelAdvancedSections(coordinator: coordinator)
                ActionsTab(store: coordinator.quickActions, embedded: true)
                StyleTab(style: coordinator.style, learner: coordinator.learner, embedded: true)
                SettingSection("保存場所") {
                    PathRow(icon: "doc.text", path: coordinator.history.fileURL.path) {
                        Button("履歴をFinderで表示") { coordinator.history.revealInFinder() }
                            .buttonStyle(.secondaryCompact)
                    }
                    Rule()
                    PathRow(icon: "doc.text", path: coordinator.vocabulary.fileURL.path) {
                        Button("辞書を再読み込み") { coordinator.vocabulary.reload() }
                            .buttonStyle(.secondaryCompact)
                        Button("辞書をFinderで表示") { coordinator.vocabulary.revealInFinder() }
                            .buttonStyle(.secondaryCompact)
                    }
                    Rule()
                    PathRow(icon: "folder", path: coordinator.models.baseURL.path) {
                        Button("モデルをFinderで表示") { coordinator.models.revealBaseInFinder() }
                            .buttonStyle(.secondaryCompact)
                    }
                    Rule()
                    if AppPaths.isDev {
                        RelayDeveloperSettings()
                    } else if AppPaths.isLab {
                        LabRelayStatusSettings()
                    }
                }
            } label: {
                Text("詳細設定")
                    .font(.sans(15, weight: 500))
                    .foregroundStyle(Looped.ink)
            }
            .padding(.top, 22)
        }
    }
}

/// Advanced recognition controls without a second API-key editor, so the
/// saved Groq key cannot be overwritten by an empty duplicate field.
private struct ModelAdvancedSections: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var models: ModelManager
    @State private var selectedModel = d.string(forKey: PrefKey.selectedModel) ?? "base"
    @State private var languages = WhisperLanguage.codes(from: d.string(forKey: PrefKey.preferredLanguages) ?? "ja")
    @State private var languageRepairEnabled = d.bool(forKey: PrefKey.languageRepairEnabled)
    @State private var engine = d.string(forKey: PrefKey.transcriptionEngine) ?? SpeechEngine.groq.rawValue
    @State private var groqModel = d.string(forKey: PrefKey.groqModel) ?? GroqTranscriptionClient.defaultModel
    @State private var includeReadings = d.bool(forKey: PrefKey.includeReadingsInPrompt)

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        self.models = coordinator.models
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingSection("認識の詳細") {
                SettingRow("認識プロンプトに読みと別表記を含める",
                           caption: "精度が下がる場合があるため、初期値はオフです。正しい表記だけを送ります。") {
                    LoopedSwitch("認識プロンプトに読みと別表記を含める", isOn: $includeReadings)
                }
                if engine == SpeechEngine.groq.rawValue, !AppPaths.isLab {
                    Rule()
                    SettingField("Groq 認識モデル") {
                        LoopedField(placeholder: GroqTranscriptionClient.defaultModel, text: $groqModel, mono: true)
                    }
                }
                if !AppPaths.isLab {
                Rule()
                SettingField("このMacのモデル") {
                    LoopedSelect(selection: $selectedModel,
                                 options: WhisperModel.known.map { ($0.id, $0.label) })
                        .frame(maxWidth: 320)
                }
                }
                if languages.count > 1 {
                    Rule()
                    SettingRow("言語の混在をAIで直す",
                               caption: languageRepairEnabled
                                ? "認識結果を整形用のAIへ送り、途中で言語が切り替わった箇所を直します。"
                                : "オフのときは、文の途中で言語が切り替わると崩れることがあります。") {
                        LoopedSwitch("言語の混在をAIで直す", isOn: $languageRepairEnabled)
                    }
                }
            }
            if !AppPaths.isLab {
            SettingSection("モデルのダウンロード") {
                ForEach(WhisperModel.known) { model in
                    ModelRow(model: model, manager: models, activeModelID: selectedModel)
                    Rule()
                }
            }
            }
            AutoSave(key: [selectedModel, String(languageRepairEnabled), groqModel, String(includeReadings)]) {
                d.set(languageRepairEnabled, forKey: PrefKey.languageRepairEnabled)
                d.set(groqModel, forKey: PrefKey.groqModel)
                d.set(includeReadings, forKey: PrefKey.includeReadingsInPrompt)
                if selectedModel != d.string(forKey: PrefKey.selectedModel) {
                    d.set(selectedModel, forKey: PrefKey.selectedModel)
                    if engine == SpeechEngine.local.rawValue {
                        Task { await coordinator.loadModel(selectedModel) }
                    }
                }
            }
        }
        .onAppear { models.refreshAll() }
    }
}

/// Renders a settings page, or just its sections when embedded in a combined pane.
private struct SettingsPage<Content: View>: View {
    var embedded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        if embedded {
            VStack(alignment: .leading, spacing: 0) { content() }
        } else {
            PaneScroll(content: content)
        }
    }
}

// MARK: - Status

/// A key to the menu bar icon: each state drawn exactly as the menu bar draws
/// it, with what it means. The state the app is in right now is marked.
private struct StatusTab: View {
    @ObservedObject var state: AppState
    var embedded = false
    @Environment(\.colorScheme) private var colorScheme

    private struct Row: Identifiable {
        let id: String
        let status: AppStatus
        let colour: String
        let title: String
        let meaning: String
    }

    private let rows = [
        Row(id: "idle", status: .idle, colour: "モノクロ", title: "待機中",
            meaning: "何もしていません。Fn または予備のショートカットで入力を始めます。"),
        Row(id: "recording", status: .recording, colour: "シアン", title: "録音中",
            meaning: "マイクがオンで、VType が聞いています。キーを離すか、もう一度押すと終了します。"),
        Row(id: "working", status: .transcribing, colour: "シアン", title: "文字起こし中",
            meaning: "話した内容を文字にしています。終わるまで次の録音は始まりません。"),
        Row(id: "rewriting", status: .rewriting, colour: "シアン", title: "整形中",
            meaning: "認識した文章を整えています。クラウド整形を使う場合、このときに文章が送信されます。"),
        Row(id: "error", status: .error(""), colour: "赤", title: "確認が必要",
            meaning: "問題が起きています。メニューを開いて内容を確認してください。数秒後にアイコンは元に戻ります。"),
    ]

    private func isCurrent(_ row: Row) -> Bool {
        switch (row.status, state.status) {
        case (.idle, .idle), (.recording, .recording), (.error, .error), (.rewriting, .rewriting): return true
        case (.transcribing, .transcribing), (.transcribing, .loadingModel): return true
        default: return false
        }
    }

    var body: some View {
        SettingsPage(embedded: embedded) {
            SettingSection("メニューバーの表示") {
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 18) {
                        Image(nsImage: MenuBarLabel.icon(for: row.status, dark: colorScheme == .dark))
                            .renderingMode(row.status == .idle ? .template : .original)
                            .foregroundStyle(Looped.ink)
                            .frame(width: 40, alignment: .leading)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(row.title).font(.sans(13, weight: 500)).foregroundStyle(Looped.ink)
                                Eyebrow(row.colour)
                                if isCurrent(row) { LoopedBadge("現在") }
                            }
                            Text(row.meaning).lpCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 14)
                    .accessibilityElement(children: .combine)
                    Rule()
                }
            }
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var loginItem: LoginItemManager
    var embedded = false

    @State private var outputBehavior = d.string(forKey: PrefKey.outputBehavior) ?? OutputBehavior.copyPaste.rawValue

    init(coordinator: Coordinator, embedded: Bool = false) {
        self.coordinator = coordinator
        self.embedded = embedded
        self.loginItem = coordinator.loginItem
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                SettingSection("起動と基本動作") {
                    SettingRow("ログイン時に自動起動",
                               caption: loginItem.requiresApproval
                                ? "システム設定 → 一般 → ログイン項目 で VType を許可してください。"
                                : "Mac起動時にメニューバーへ自動で起動します。") {
                        LoopedSwitch("ログイン時に自動起動", isOn: Binding(
                            get: { loginItem.isEnabled }, set: { loginItem.set($0) }))
                    }
                }

                SettingSection("出力") {
                    SettingField("文字起こしのあと") {
                        LoopedSelect(selection: $outputBehavior,
                                     options: options(OutputBehavior.self) { $0.label })
                            .frame(width: 260)
                    }
                }
            }
            AutoSave(key: outputBehavior) {
                d.set(outputBehavior, forKey: PrefKey.outputBehavior)
            }
        }
        .onAppear { loginItem.refresh() }
    }
}

// MARK: - Model

private struct ModelTab: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var models: ModelManager
    var embedded = false
    var advanced = false
    @State private var selectedModel = d.string(forKey: PrefKey.selectedModel) ?? "base"
    @State private var languages = WhisperLanguage.codes(from: d.string(forKey: PrefKey.preferredLanguages) ?? "ja")
    @State private var showingLanguages = false
    @State private var languageRepairEnabled = d.bool(forKey: PrefKey.languageRepairEnabled)
    @State private var engine = d.string(forKey: PrefKey.transcriptionEngine) ?? SpeechEngine.groq.rawValue
    @State private var groqModel = d.string(forKey: PrefKey.groqModel) ?? GroqTranscriptionClient.defaultModel
    @State private var groqKey = ""
    @State private var groqTest = ""
    @State private var includeReadings = d.bool(forKey: PrefKey.includeReadingsInPrompt)
    @State private var formattingEnabled = d.object(forKey: PrefKey.formattingEnabled) as? Bool ?? true

    init(coordinator: Coordinator, embedded: Bool = false, advanced: Bool = false) {
        self.coordinator = coordinator
        self.embedded = embedded
        self.advanced = advanced
        self.models = coordinator.models
    }

    private var storedLanguages: Set<String> {
        WhisperLanguage.codes(from: d.string(forKey: PrefKey.preferredLanguages) ?? "en")
    }

    private func toggle(_ code: String) {
        if languages.contains(code) { languages.remove(code) } else { languages.insert(code) }
    }

    private var languageCaption: String {
        switch languages.count {
        case 0: return "録音ごとに言語を自動判定します。"
        case 1: return "この言語として認識します。"
        default: return "選んだ言語の中から判定します。"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                if !advanced {
                SettingSection("認識") {
                    if AppPaths.isLab {
                        Text("音声認識は研究室の共通中継を使います。モデルと接続先は変更できません。")
                            .lpCaption()
                    } else {
                    SettingField("音声認識",
                                 caption: engine == SpeechEngine.groq.rawValue
                                    ? "標準は Groq Whisper large-v3-turbo です。音声は Groq に送信されます。ローカルモデルのダウンロードは不要です。"
                                    : "このMacで認識します。初回はモデルのダウンロードが必要です。") {
                        LoopedSelect(selection: $engine,
                                     options: SpeechEngine.allCases.map { ($0.rawValue, $0.label) })
                            .frame(maxWidth: 320)
                    }
                    }
                    if engine == SpeechEngine.groq.rawValue {
                        Rule()
                        if APIConnectionMode.current == .relay {
                            Text("共通中継を使っています。Groq APIキーはこのMacには置きません。")
                                .lpCaption()
                        } else {
                            SettingField("Groq APIキー", caption: "キーチェーンに保存します。接続確認では音声を送りません。") {
                                HStack(spacing: 8) {
                                    LoopedField(placeholder: "gsk_…", text: $groqKey, secure: true, mono: true)
                                    Button("接続確認") { Task { await testGroq() } }
                                        .buttonStyle(.secondaryCompact)
                                        .disabled(groqKey.trimmingCharacters(in: .whitespaces).isEmpty)
                                }
                            }
                            if !groqTest.isEmpty {
                                Text(groqTest).lpCaption()
                            }
                        }
                    }
                    Rule()
                    SettingRow("文章整形",
                               caption: APIConnectionMode.current == .relay
                                    ? "標準は共通中継の Groq で整えます。"
                                    : "標準は Groq の同じAPIキーで整えます。") {
                        LoopedSwitch("文章整形", isOn: $formattingEnabled)
                    }
                    Rule()
                    SettingField("表示言語", caption: languageCaption) {
                        LoopedFieldButton(text: WhisperLanguage.summary(for: languages),
                                          isOpen: $showingLanguages)
                            .frame(maxWidth: 320)
                            .popover(isPresented: $showingLanguages, arrowEdge: .bottom) {
                                LazyVGrid(
                                    columns: [GridItem(.fixed(130), alignment: .leading),
                                              GridItem(.fixed(130), alignment: .leading)],
                                    alignment: .leading, spacing: 8
                                ) {
                                    ForEach(WhisperLanguage.known.filter { !$0.code.isEmpty }) { lang in
                                        Toggle(lang.label, isOn: Binding(
                                            get: { languages.contains(lang.code) },
                                            set: { _ in toggle(lang.code) }
                                        ))
                                        .toggleStyle(.loopedCheckbox)
                                    }
                                }
                                .padding(14)
                                .background(Looped.raised)
                            }
                    }
                }
                } else {
                SettingSection("認識の詳細") {
                    SettingRow("認識プロンプトに読みと別表記を含める",
                               caption: "精度が下がる場合があるため、初期値はオフです。正しい表記だけを送ります。") {
                        LoopedSwitch("認識プロンプトに読みと別表記を含める", isOn: $includeReadings)
                    }
                    if engine == SpeechEngine.groq.rawValue {
                        Rule()
                        SettingField("Groq 認識モデル") {
                            LoopedField(placeholder: GroqTranscriptionClient.defaultModel, text: $groqModel, mono: true)
                        }
                    }
                    Rule()
                    SettingField("このMacのモデル",
                                 caption: WhisperModel.engine(for: selectedModel) == .parakeet
                                    ? "Parakeet は話している言語を自動判定します。言語選択と辞書はこのモデルには使われません。"
                                    : nil) {
                        LoopedSelect(selection: $selectedModel,
                                     options: WhisperModel.known.map { ($0.id, $0.label) })
                            .frame(maxWidth: 320)
                    }
                    if languages.count > 1 {
                        Rule()
                        SettingRow("言語の混在をAIで直す",
                                   caption: languageRepairEnabled
                                    ? "認識結果を整形用のAIへ送り、途中で言語が切り替わった箇所を直します。"
                                    : "オフのときは、文の途中で言語が切り替わると崩れることがあります。") {
                            LoopedSwitch("言語の混在をAIで直す", isOn: $languageRepairEnabled)
                        }
                    }
                }

                SettingSection("モデルのダウンロード") {
                    ForEach(WhisperModel.known) { model in
                        ModelRow(model: model, manager: models, activeModelID: selectedModel)
                        Rule()
                    }
                }
                }
            }
            AutoSave(key: [selectedModel, WhisperLanguage.string(from: languages), String(languageRepairEnabled),
                           engine, groqModel, groqKey, String(includeReadings), String(formattingEnabled)]) {
                d.set(WhisperLanguage.string(from: languages), forKey: PrefKey.preferredLanguages)
                d.set(languageRepairEnabled, forKey: PrefKey.languageRepairEnabled)
                d.set(engine, forKey: PrefKey.transcriptionEngine)
                d.set(groqModel, forKey: PrefKey.groqModel)
                d.set(includeReadings, forKey: PrefKey.includeReadingsInPrompt)
                d.set(formattingEnabled, forKey: PrefKey.formattingEnabled)
                if !AppPaths.isLab {
                    let stored = Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? ""
                    if groqKey != stored { Keychain.set(groqKey, account: GroqTranscriptionClient.keychainAccount) }
                }
                if selectedModel != d.string(forKey: PrefKey.selectedModel) {
                    d.set(selectedModel, forKey: PrefKey.selectedModel)
                    if engine == SpeechEngine.local.rawValue {
                        Task { await coordinator.loadModel(selectedModel) }
                    }
                }
                if engine == SpeechEngine.local.rawValue {
                    Task { await coordinator.loadModel(selectedModel) }
                }
            }
        }
        .onAppear {
            models.refreshAll()
            groqKey = Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? ""
        }
    }

    private func testGroq() async {
        groqTest = "確認中…"
        do {
            try await GroqTranscriptionClient.testConnection(apiKey: groqKey)
            groqTest = "Groq に接続できました。"
        } catch {
            groqTest = error.localizedDescription
        }
    }
}

private struct ModelRow: View {
    let model: WhisperModel
    @ObservedObject var manager: ModelManager
    /// The currently selected/active model; deleting it would break transcription,
    /// so the Delete affordance is disabled for it.
    var activeModelID: String
    @State private var confirmingDelete = false

    private var isActive: Bool { model.id == activeModelID }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.label).font(.sans(13, weight: 500))
                Text(model.note).lpCaption()
            }
            Spacer()
            trailing.frame(width: 200, alignment: .trailing)
        }
        .padding(.vertical, 10)
        .confirmationDialog(
            "\(model.label) を削除しますか？",
            isPresented: $confirmingDelete, titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) { manager.delete(model.id) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("ダウンロード済みのファイルを削除します。あとから再度ダウンロードできます。")
        }
    }

    @ViewBuilder private var trailing: some View {
        switch manager.state(for: model.id) {
        case .downloaded:
            HStack(spacing: 4) {
                LoopedBadge("済み", tint: Looped.moss).padding(.trailing, 4)
                Button { manager.revealInFinder(model.id) } label: { Image(systemName: "folder") }
                    .buttonStyle(.icon).help("Finderで表示")
                Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }
                    .buttonStyle(.icon)
                    .disabled(isActive)
                    .help(isActive ? "使用中のモデルは削除できません" : "ディスクから削除")
            }
        case .notDownloaded:
            Button("ダウンロード") { manager.startDownload(model.id) }
                .buttonStyle(.secondaryCompact)
        case .downloading(let fraction):
            HStack(spacing: 8) {
                LoopedProgress(value: fraction, height: 6).frame(width: 70)
                Text("\(Int(fraction * 100))%")
                    .font(.mono(11)).foregroundStyle(Looped.ink2)
                    .frame(width: 34, alignment: .trailing)
                Button { manager.cancelDownload(model.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.icon).help("ダウンロードを中止")
            }
        case .failed(let message):
            HStack(spacing: 8) {
                LoopedBadge("失敗", tint: Looped.oxblood).help(message)
                Button("再試行") { manager.startDownload(model.id) }
                    .buttonStyle(.secondaryCompact).help(message)
            }
        }
    }
}

// MARK: - Hotkeys

private struct HotkeysTab: View {
    @ObservedObject var coordinator: Coordinator
    var embedded = false
    @State private var fnEnabled = d.bool(forKey: PrefKey.fnEnabled)
    @State private var fnMode = d.string(forKey: PrefKey.fnMode) ?? FnMode.pressToggle.rawValue
    @State private var smartHotkey = d.bool(forKey: PrefKey.smartRewriteHotkey)
    @State private var smartFallback = d.string(forKey: PrefKey.smartRewriteFallback)
        ?? SmartHotkeyFallback.dictate.rawValue

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                SettingSection("ショートカット") {
                    SettingRow("押している間だけ録音", caption: "押している間に録音し、離すと文字起こしします。") {
                        KeyboardShortcuts.Recorder(for: .pushToTalk)
                    }
                    Rule()
                    SettingRow("入力の開始と停止", caption: "一度押して開始し、もう一度押して停止します。予備の操作は ⌃⌥D です。") {
                        KeyboardShortcuts.Recorder(for: .toggleRecording)
                    }
                    Rule()
                    SettingRow("選択範囲を書き換える", caption: "押している間に、どう書き換えるかを話します。") {
                        KeyboardShortcuts.Recorder(for: .rewriteSelection)
                    }
                    Rule()
                    SettingRow("直前の入力を貼り付け", caption: "直前の音声入力を、もう一度カーソル位置へ貼り付けます。") {
                        KeyboardShortcuts.Recorder(for: .pasteLastDictation)
                    }
                    Rule()
                    SettingRow("直前の入力をコピー", caption: "直前の音声入力をクリップボードへコピーします。初期値は ⌃⌥C です。") {
                        KeyboardShortcuts.Recorder(for: .copyLastDictation)
                    }
                    Rule()
                    HStack {
                        Text("ショートカットは記録した時点で保存されます。").lpCaption()
                        Spacer()
                        Button("初期値に戻す") { HotkeyManager.resetShortcutsToDefaults() }
                            .buttonStyle(.secondaryCompact)
                    }
                    .padding(.vertical, 10)
                }

                SettingSection("選択中の書き換え") {
                    SettingRow("押している間のキーで選択範囲を書き換える",
                               caption: smartHotkey
                                ? "文字を選択しているときは書き換え、何も選んでいないときは音声入力します。"
                                : "このキーは常に音声入力します。オンにすると、選択中は書き換えになります。") {
                        LoopedSwitch("押している間のキーで選択範囲を書き換える", isOn: $smartHotkey)
                    }
                    .onChange(of: smartHotkey) { _, new in
                        d.set(new, forKey: PrefKey.smartRewriteHotkey)
                    }
                    Rule()
                    SettingField("選択範囲を取得できないアプリでは") {
                        LoopedSegmented(selection: $smartFallback,
                                        options: options(SmartHotkeyFallback.self) { $0.label })
                    }
                    .disabled(!smartHotkey)
                    .onChange(of: smartFallback) { _, new in
                        d.set(new, forKey: PrefKey.smartRewriteFallback)
                    }
                }

                SettingSection("Fn / Globe キー") {
                    SettingRow("Fn / Globe キーを使う") {
                        LoopedSwitch("Fn / Globe キーを使う", isOn: $fnEnabled)
                    }
                    Rule()
                    SettingField("Fn の操作",
                                 caption: fnMode == FnMode.pressToggle.rawValue
                                    ? "一度押して開始し、もう一度押して停止します。長い入力に向いています。"
                                    : nil) {
                        LoopedSelect(selection: $fnMode, options: FnMode.allCases.map { ($0.rawValue, $0.label) })
                            .frame(maxWidth: 280)
                    }
                    .disabled(!fnEnabled)
                    Rule()
                    VStack(alignment: .leading, spacing: 10) {
                        Text(AppPaths.usesLabRelay
                             ? "個人利用版が起動しているあいだ、検証版のFnキーは自動で止まります。検証版の録音は ⌃⌥D かメニューから行えます。macOSの音声入力と重なる場合は、システム設定 → キーボード → 「🌐キーを押して」を「オフ」にしてください。"
                             : "長時間入力では、Fnを一度押して開始し、もう一度押して終了する操作を使います。macOSの音声入力と重なる場合は、システム設定 → キーボード → 「🌐キーを押して」を「オフ」にしてください。")
                            .lpCaption()
                        Button("キーボード設定を開く") { coordinator.permissions.openKeyboardSettings() }
                            .buttonStyle(.secondaryCompact)
                            .disabled(!fnEnabled)
                    }
                    .padding(.vertical, 12)
                }
            }
            AutoSave(key: [String(fnEnabled), fnMode]) {
                d.set(fnEnabled, forKey: PrefKey.fnEnabled)
                d.set(fnMode, forKey: PrefKey.fnMode)
                coordinator.configureFnMonitor()
            }
        }
    }
}

// MARK: - Sounds

private struct SoundsTab: View {
    var embedded = false
    @State private var enabled = d.bool(forKey: PrefKey.soundsEnabled)
    @State private var volume = d.object(forKey: PrefKey.soundVolume) as? Double ?? 0.22
    @State private var perEvent: [String: Bool] = [:]

    private func load() {
        enabled = d.bool(forKey: PrefKey.soundsEnabled)
        volume = d.object(forKey: PrefKey.soundVolume) as? Double ?? 0.22
        var map: [String: Bool] = [:]
        for event in SoundEvent.allCases {
            map[event.rawValue] = d.object(forKey: event.enabledKey) as? Bool ?? event.defaultEnabled
        }
        perEvent = map
    }

    private var soundsSignature: String {
        "\(enabled)|\(volume)|" + SoundEvent.allCases.map { event in
            "\(perEvent[event.rawValue] ?? event.defaultEnabled)"
        }.joined(separator: ",")
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                SettingSection("サウンド") {
                    SettingRow("効果音を鳴らす", caption: "開始と終了だけ、短い音を鳴らします。完了とキャンセルは鳴らしません。") {
                        LoopedSwitch("効果音を鳴らす", isOn: $enabled)
                    }
                    Rule()
                    SettingRow("音量") {
                        HStack(spacing: 8) {
                            Image(systemName: "speaker.fill")
                            Slider(value: $volume, in: 0...1) { editing in
                                if !editing { SoundService.preview(.start, volume: Float(volume)) }
                            }
                            .frame(width: 200)
                            Image(systemName: "speaker.wave.2.fill")
                        }
                        .font(.system(size: 11, weight: .light))
                        .foregroundStyle(Looped.ink3)
                    }
                    .disabled(!enabled)
                }

                SettingSection("タイミング") {
                    ForEach(SoundEvent.allCases) { event in
                        HStack(spacing: 10) {
                            Toggle(event.label, isOn: bindingOn(event))
                                .toggleStyle(.loopedCheckbox)
                            Spacer()
                            Button {
                                SoundService.preview(event, volume: Float(volume))
                            } label: {
                                Image(systemName: "play")
                            }
                            .buttonStyle(.icon).help("試聴")
                        }
                        .padding(.vertical, 8)
                        .disabled(!enabled)
                        Rule()
                    }
                }
            }
            AutoSave(key: soundsSignature) {
                d.set(enabled, forKey: PrefKey.soundsEnabled)
                d.set(volume, forKey: PrefKey.soundVolume)
                for event in SoundEvent.allCases {
                    d.set(perEvent[event.rawValue] ?? event.defaultEnabled, forKey: event.enabledKey)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func bindingOn(_ event: SoundEvent) -> Binding<Bool> {
        Binding(get: { perEvent[event.rawValue] ?? event.defaultEnabled },
                set: { perEvent[event.rawValue] = $0 })
    }
}

// MARK: - Vocabulary

private struct VocabularyTab: View {
    @ObservedObject var vocabulary: VocabularyStore
    @State private var newTerm = ""
    @State private var newReading = ""
    @State private var query = ""
    @State private var editing: VocabularyEntry?

    private var recognitionCount: Int {
        let prompt = VocabularySelector.recognitionPrompt(
            from: vocabulary.entries,
            includeReadings: d.bool(forKey: PrefKey.includeReadingsInPrompt))
        guard !prompt.isEmpty else { return 0 }
        return prompt.split(separator: "、").count
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneScroll {
                SettingField("用語を追加", caption: "正しい表記だけで登録できます。読みは任意です。") {
                    VStack(alignment: .leading, spacing: 8) {
                        LoopedField(placeholder: "正しい表記", text: $newTerm, onSubmit: add)
                        LoopedField(placeholder: "読み（任意）", text: $newReading, onSubmit: add)
                        Button("追加", action: add)
                            .buttonStyle(.primaryCompact)
                            .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.top, 10)

                SettingSection("\(vocabulary.entries.count) 語（認識に使う上限内: \(recognitionCount) 語）") {
                    LoopedField(placeholder: "検索", text: $query)
                        .padding(.vertical, 8)
                    if vocabulary.entries.isEmpty {
                        EmptyState(title: "まだ用語がありません",
                                   message: "誤認識されやすい名前や専門用語を登録します。辞書は履歴とは別に保存されます。")
                    }
                    ForEach(vocabulary.filtered(query: query)) { entry in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.spelling).font(.sans(13, weight: 500))
                                if !entry.reading.isEmpty || !entry.aliases.isEmpty {
                                    Text(([entry.reading] + entry.aliases).filter { !$0.isEmpty }.joined(separator: " / "))
                                        .lpCaption()
                                }
                            }
                            Spacer()
                            Button(entry.priority ? "優先中" : "優先") {
                                vocabulary.setPriority(entry, !entry.priority)
                            }
                            .buttonStyle(.secondaryCompact)
                            Button("編集") { editing = entry }.buttonStyle(.quietLink)
                            Button(role: .destructive) { vocabulary.remove(entry) } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.icon).help("削除")
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Looped.mist))
                        .padding(.vertical, 5)
                    }
                }
            }
            FooterBar {
                PathRow(icon: "doc.text", path: vocabulary.fileURL.path) {
                    Button("再読み込み") { vocabulary.reload() }.buttonStyle(.secondaryCompact)
                    Button("Finderで表示") { vocabulary.revealInFinder() }.buttonStyle(.secondaryCompact)
                }
            }
        }
        .onAppear { vocabulary.reload() }
        .sheet(item: $editing) { entry in
            VocabularyEditor(entry: entry) { vocabulary.update($0) }
        }
    }

    private func add() {
        vocabulary.add(newTerm, reading: newReading)
        newTerm = ""
        newReading = ""
    }
}

private struct VocabularyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: VocabularyEntry
    @State private var aliasesText: String
    var onSave: (VocabularyEntry) -> Void

    init(entry: VocabularyEntry, onSave: @escaping (VocabularyEntry) -> Void) {
        _entry = State(initialValue: entry)
        _aliasesText = State(initialValue: entry.aliases.joined(separator: "、"))
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("用語を編集").font(.sans(15, weight: 600))
            LoopedField(placeholder: "正しい表記", text: $entry.spelling)
            LoopedField(placeholder: "読み（任意）", text: $entry.reading)
            LoopedField(placeholder: "別表記（読点区切り）", text: $aliasesText)
            Toggle("優先用語", isOn: $entry.priority)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                Button("保存") {
                    entry.aliases = aliasesText.split(separator: "、").map(String.init)
                    onSave(entry)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry.spelling.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - History

/// The dictation log. Each entry can be copied, deleted, or corrected to what
/// was meant; corrections are what the app learns from.
private struct HistoryTab: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var history: DictationHistory
    @ObservedObject private var corrections: CorrectionStore
    @State private var search = ""
    @State private var editing: DictationHistory.Entry?
    @State private var confirmingClear = false
    @State private var shown = 50
    @State private var lastLearned: String?

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        self.history = coordinator.history
        self.corrections = coordinator.corrections
    }

    private var matches: [DictationHistory.Entry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter {
            $0.text.localizedCaseInsensitiveContains(query)
                || ($0.rawText?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.formattedText?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            PaneScroll {
                if !corrections.replacements.isEmpty { learnedSection }

                SettingSection(history.entries.isEmpty ? "入力" : "\(history.entries.count) 件") {
                    if history.entries.isEmpty {
                        EmptyState(title: "まだ入力がありません",
                                   message: "文字起こしが終わると、ここに残ります。")
                    } else {
                        LoopedField(placeholder: "検索", text: $search)
                            .padding(.vertical, 10)
                        if matches.isEmpty {
                            EmptyState(title: "見つかりません", message: "「\(search)」を含む入力はありません。")
                        }
                        ForEach(matches.prefix(shown)) { entry in
                            row(entry)
                        }
                        if matches.count > shown {
                            Button("さらに \(min(50, matches.count - shown)) 件") { shown += 50 }
                                .buttonStyle(.quietLink)
                                .padding(.vertical, 12)
                        }
                    }
                }
            }
            FooterBar {
                PathRow(icon: "doc.text", path: history.fileURL.path) {
                    Button("Finderで表示") { history.revealInFinder() }.buttonStyle(.secondaryCompact)
                    Button("履歴を消去…") { confirmingClear = true }
                        .buttonStyle(.destructiveCompact)
                        .disabled(history.entries.isEmpty)
                }
            }
        }
        .sheet(item: $editing) { entry in
            CorrectionEditor(entry: entry) { text in
                let learned = coordinator.correctDictation(entry.id, to: text)
                lastLearned = learned == 0 ? nil
                    : "Learned \(learned) \(learned == 1 ? "correction" : "corrections") from that."
            }
        }
        .confirmationDialog("履歴をすべて消去しますか？", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("履歴を消去", role: .destructive) { history.clear() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("入力の記録だけを消します。訂正から覚えた内容は残ります。")
        }
    }

    private func row(_ entry: DictationHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Eyebrow(Self.stamp.string(from: entry.date))
                if entry.isCorrected { LoopedBadge("Corrected", tint: Looped.moss) }
                if entry.formattingRejected == true { LoopedBadge("Raw used", tint: Looped.moss) }
                Spacer()
                if entry.canReformat {
                    Button("再整形") { coordinator.reformatDictation(entry.id) }
                        .buttonStyle(.secondaryCompact)
                        .disabled(coordinator.state.isBusy)
                        .help("認識原文をもう一度整形します")
                }
                Button("訂正") { editing = entry }.buttonStyle(.secondaryCompact)
                    .help("意図した文に直します")
                Button { ClipboardService.set(entry.text) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.icon).help("Copy")
                Button { history.delete(entry.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.icon).help("Delete")
            }
            Text(entry.text).font(.sans(13)).foregroundStyle(Looped.ink)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let raw = entry.rawText, raw != entry.text {
                Text("認識原文: \(raw)").lpCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let formatted = entry.formattedText, formatted != entry.text {
                Text("整形結果: \(formatted)").lpCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let original = entry.original {
                Text("訂正前: \(original)").lpCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Looped.mist))
        .padding(.vertical, 6)
    }

    /// What correcting has taught the app, each one removable.
    private var learnedSection: some View {
        SettingSection("Learned corrections") {
            Text(lastLearned ?? "Applied to every new dictation. Remove one if it starts changing words it shouldn't.")
                .lpCaption().padding(.vertical, 10)
            Rule()
            ForEach(corrections.replacements) { item in
                HStack(spacing: 8) {
                    Text(item.heard).font(.mono(12)).foregroundStyle(Looped.ink2)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(Looped.ink3)
                    Text(item.meant).font(.mono(12)).foregroundStyle(Looped.ink)
                    Spacer()
                    Button { corrections.remove(item) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.icon).help("Stop making this correction")
                }
                .padding(.vertical, 7)
                Rule()
            }
        }
    }
}

/// Rewriting one dictation to what was meant.
private struct CorrectionEditor: View {
    @Environment(\.dismiss) private var dismiss
    let entry: DictationHistory.Entry
    let onSave: (String) -> Void
    @State private var text: String

    init(entry: DictationHistory.Entry, onSave: @escaping (String) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _text = State(initialValue: entry.text)
    }

    private var changed: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != entry.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Correct dictation")
                .font(.sans(20, weight: 500)).tracking(-0.5)
                .padding(.bottom, 6)
            Text("この履歴だけを直します。訂正内容から辞書や置換ルールを自動では増やしません。")
                .lpCaption().fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)

            TextEditor(text: $text)
                .font(.sans(13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 180)
                .background(RoundedRectangle(cornerRadius: Looped.radius).fill(Looped.paper))
                .overlay(RoundedRectangle(cornerRadius: Looped.radius).strokeBorder(Looped.ruleStrong))

            if let original = entry.original {
                Text("Transcribed as: \(original)").lpCaption()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Button("Save Correction") {
                    onSave(text)
                    dismiss()
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!changed)
            }
            .padding(.top, 14)
        }
        .padding(24)
        .frame(width: 520)
        .font(.sans(13))
        .foregroundStyle(Looped.ink)
        .background(Looped.paper)
    }
}

// MARK: - AI

/// The one model configuration in the app. Everything that needs an LLM —
/// rewriting a selection, repairing a cross-language mixup, classifying a quick
/// action — reads what's set here.
private struct AITab: View {
    var embedded = false
    var advanced = false
    @State private var provider = d.string(forKey: PrefKey.aiProvider) ?? RewriteProvider.groq.rawValue
    @State private var model = d.string(forKey: PrefKey.aiModel) ?? RewriteProvider.groq.defaultModel
    @State private var baseURL = d.string(forKey: PrefKey.aiBaseURL) ?? GroqTranscriptionClient.chatBaseURL
    @State private var apiKey = ""
    @State private var geminiTest = ""

    private var storedKey: String {
        if provider == RewriteProvider.gemini.rawValue {
            return Keychain.get(account: GeminiClient.keychainAccount) ?? ""
        }
        if provider == RewriteProvider.groq.rawValue {
            return Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? ""
        }
        return Keychain.get(account: RewriteService.keychainAccount) ?? ""
    }
    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                SettingSection(advanced ? "整形の詳細" : "文章整形") {
                    if advanced, !AppPaths.isLab {
                    LoopedRadioGroup(selection: $provider,
                                     options: options(RewriteProvider.self) { $0.label })
                        .padding(.vertical, 12)
                        .onChange(of: provider) { old, new in
                            // Switching providers swaps in that provider's default model,
                            // unless the user has typed a custom one.
                            guard let oldProvider = RewriteProvider(rawValue: old),
                                  let newProvider = RewriteProvider(rawValue: new),
                                  model == oldProvider.defaultModel || model.isEmpty else { return }
                            model = newProvider.defaultModel
                        }
                    } else {
                        Text(APIConnectionMode.current == .relay
                             ? "標準は Groq LLM です。共通中継を使うため、APIキーの入力は不要です。"
                             : "標準は Groq LLM です。音声認識と同じAPIキーを使います。")
                            .lpCaption()
                            .padding(.vertical, 12)
                    }

                    if advanced {
                    switch RewriteProvider(rawValue: provider) ?? .groq {
                    case .groq:
                        LoopedAlert(tone: .info, title: "Groq に送信します",
                                    message: APIConnectionMode.current == .relay
                                        ? "文章整形の標準です。共通中継を使うため、APIキーの入力は不要です。"
                                        : "文章整形の標準です。音声認識と同じ Groq APIキーを使います。")
                    case .gemini:
                        LoopedAlert(tone: .info, title: "Gemini に送信します",
                                    message: "代替の文章整形です。認識結果と、関連する辞書語だけを送ります。APIキーは Google AI Studio で発行し、キーチェーンに保存します。")
                    case .appleOnDevice:
                        onDeviceStatus
                    case .openaiCompatible:
                        LoopedAlert(tone: .info, title: "接続先がこのMacなら、文章もこのMacに残ります",
                                    message: "Ollama や LM Studio などのローカルサーバーを指定できます。APIキーは空でも構いません。")
                    case .anthropic:
                        LoopedAlert(tone: .warning, title: "Anthropic に送信します",
                                    message: "選択範囲と認識結果が Anthropic に送られます。")
                    }
                    }
                }

                if provider != RewriteProvider.appleOnDevice.rawValue, !advanced || provider != RewriteProvider.groq.rawValue {
                    SettingSection("接続") {
                        if advanced, provider == RewriteProvider.openaiCompatible.rawValue {
                            SettingField("ベースURL") {
                                LoopedField(placeholder: "http://localhost:11434/v1", text: $baseURL, mono: true)
                            }
                        }
                        if provider == RewriteProvider.groq.rawValue {
                            if AppPaths.isLab {
                                Text("文章整形は研究室の共通中継で行います。モデルは変更できません。")
                                    .lpCaption()
                            } else {
                            SettingField("整形モデル", caption: "標準は GPT OSS 120B です。より安価な 20B にも切り替えられます。") {
                                LoopedSelect(selection: $model, options: [
                                    (GroqTranscriptionClient.defaultChatModel, "GPT OSS 120B"),
                                    (GroqTranscriptionClient.fastChatModel, "GPT OSS 20B")
                                ])
                                .frame(maxWidth: 320)
                            }
                            }
                            Text(APIConnectionMode.current == .relay
                                 ? "共通中継を使っています。Groq APIキーの入力は不要です。"
                                 : (storedKey.isEmpty
                                    ? "Groq APIキーはまだありません。上の認識設定で保存してください。"
                                    : "Groq APIキーは保存済みです。"))
                                .lpCaption()
                        } else if advanced {
                            SettingField("モデル") {
                                LoopedField(placeholder: "モデル名", text: $model, mono: true)
                            }
                            SettingField("APIキー", caption: "キーチェーンに保存します。") {
                                HStack(spacing: 8) {
                                    LoopedField(placeholder: "APIキー", text: $apiKey, secure: true, mono: true)
                                    if provider == RewriteProvider.gemini.rawValue {
                                        Button("接続確認") { Task { await testGemini() } }
                                            .buttonStyle(.secondaryCompact)
                                            .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                                    }
                                }
                            }
                            if !geminiTest.isEmpty {
                                Text(geminiTest).lpCaption()
                            }
                        }
                    }
                }
            }
            AutoSave(key: [provider, model, baseURL, apiKey]) {
                d.set(provider, forKey: PrefKey.aiProvider)
                d.set(model, forKey: PrefKey.aiModel)
                d.set(baseURL, forKey: PrefKey.aiBaseURL)
                if provider == RewriteProvider.groq.rawValue {
                    d.set(GroqTranscriptionClient.chatBaseURL, forKey: PrefKey.aiBaseURL)
                } else {
                    let account = provider == RewriteProvider.gemini.rawValue
                        ? GeminiClient.keychainAccount
                        : RewriteService.keychainAccount
                    let stored = Keychain.get(account: account) ?? ""
                    if apiKey != stored { Keychain.set(apiKey, account: account) }
                }
            }
        }
        .onAppear { apiKey = storedKey }
        .onChange(of: provider) { _, _ in apiKey = storedKey }
    }

    private func testGemini() async {
        geminiTest = "確認中…"
        do {
            try await GeminiClient.testConnection(apiKey: apiKey, model: model)
            geminiTest = "Gemini に接続できました。"
        } catch {
            geminiTest = error.localizedDescription
        }
    }

    /// Availability of Apple's on-device model, plus honest expectations. It is
    /// the private/free option, not the best one — saying so here is cheaper
    /// than a user concluding the feature got worse.
    @ViewBuilder
    private var onDeviceStatus: some View {
        let state = OnDeviceModelClient.availability()
        VStack(alignment: .leading, spacing: 12) {
            LoopedAlert(tone: state.isAvailable ? .success : .warning,
                        title: state.summary, message: state.recovery) {
                if state == .needsAppleIntelligence {
                    Button("システム設定を開く") {
                        if let url = URL(string: "x-apple.systempreferences:") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.secondaryCompact)
                    .padding(.top, 6)
                }
            }

            Text("このMacの中だけで動きます。APIキーは不要で、オフラインでも使えます。短い書き換え向きで、長い指示や文体の再現はクラウドより弱くなります。")
                .lpCaption()
        }
    }
}

// MARK: - Actions (voice quick actions)

private struct ActionsTab: View {
    @ObservedObject var store: QuickActionStore
    var embedded = false
    @State private var enabled = d.bool(forKey: PrefKey.quickActionsEnabled)
    @State private var llmFallback = d.bool(forKey: PrefKey.quickActionsLLMFallback)
    @State private var modifier = d.string(forKey: PrefKey.quickActionsModifier) ?? QuickActionModifier.command.rawValue
    @State private var editing: QuickAction?
    @State private var creating = false
    @State private var testResult: (id: UUID, ok: Bool, message: String)?

    /// Runs the action as if its trigger had been spoken; `{{query}}` targets
    /// get a sample query. Shows a transient pass/fail badge on the row.
    private func test(_ action: QuickAction) {
        let query = action.target.contains("{{query}}") ? "test" : nil
        switch QuickActionExecutor.execute(action, query: query) {
        case .success:
            testResult = (action.id, true, "Action ran")
        case .failure(let err):
            testResult = (action.id, false, [err.message, err.hint].compactMap { $0 }.joined(separator: " — "))
        }
        let shown = action.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if testResult?.id == shown { testResult = nil }
        }
    }

    private var hasAPIKey: Bool {
        if APIConnectionMode.current == .relay { return RelaySession.shared.isLoggedIn }
        return !(Keychain.get(account: RewriteService.keychainAccount) ?? "").isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(embedded: embedded) {
                SettingSection("音声アクション") {
                    SettingRow("音声アクションを使う",
                               caption: "登録した呼びかけで録音を始めると、文字の貼り付けではなくその操作を実行します。") {
                        LoopedSwitch("音声アクションを使う", isOn: Binding(
                            get: { enabled },
                            set: { enabled = $0; d.set($0, forKey: PrefKey.quickActionsEnabled) }))
                    }
                    Rule()
                    SettingField("起動に使うキー",
                                 caption: modifier == QuickActionModifier.none.rawValue
                                    ? "Every recording is checked for quick actions."
                                    : "Quick actions run only when this key is already held as recording starts (e.g. \(QuickActionModifier(rawValue: modifier)?.label.prefix(1) ?? "") then 🌐). Recordings without it always paste as dictation. Note: this works with the fn/Globe key — a standard shortcut won't fire with an extra modifier held, so pick “Always active” if you only use standard shortcuts.") {
                        LoopedSelect(selection: Binding(
                            get: { modifier },
                            set: { modifier = $0; d.set($0, forKey: PrefKey.quickActionsModifier) }),
                                     options: options(QuickActionModifier.self) { $0.label })
                            .frame(width: 200)
                    }
                    .disabled(!enabled)
                    Rule()
                    SettingRow("呼びかけが一致しないときAIで意図を判定",
                               caption: hasAPIKey
                                ? "短い認識結果をAIへ送り、「GitHubを開いて」のような言い換えを判定します。"
                                : (APIConnectionMode.current == .relay
                                   ? "研究室サイトの認証が必要です。"
                                   : "APIキーが必要です。音声・AIで保存してください。")) {
                        LoopedSwitch("呼びかけが一致しないときAIで意図を判定", isOn: Binding(
                            get: { llmFallback },
                            set: { llmFallback = $0; d.set($0, forKey: PrefKey.quickActionsLLMFallback) }))
                    }
                    .disabled(!enabled || !hasAPIKey)
                }

                SettingSection("登録済みの操作") {
                    if store.actions.isEmpty {
                        EmptyState(title: "まだ操作がありません",
                                   message: "サイトを開く、アプリを起動する、検索する操作を声で実行できます。")
                    }
                    Button("操作を追加") { creating = true }
                        .buttonStyle(.secondaryCompact)
                        .padding(.vertical, 8)
                    ForEach(store.actions) { action in
                        actionRow(action)
                        Rule()
                    }
                }
                .disabled(!enabled)
            }
            if !embedded {
            FooterBar {
                Button("操作を追加") { creating = true }.buttonStyle(.primaryCompact)
            }
            }
        }
        .onAppear { store.reload() }
        .sheet(item: $editing) { action in
            QuickActionEditor(action: action) { store.update($0) }
        }
        .sheet(isPresented: $creating) {
            QuickActionEditor(action: QuickAction(name: "", triggers: [], kind: .openURL, target: "")) {
                store.add($0)
            }
        }
    }

    private func actionRow(_ action: QuickAction) -> some View {
        HStack(spacing: 10) {
            Toggle(action.name, isOn: Binding(
                get: { action.enabled },
                set: { store.setEnabled(action, $0) }))
                .toggleStyle(.loopedCheckbox).labelsHidden()
            Image(systemName: action.kind.symbolName)
                .font(.system(size: 13, weight: .light))
                .foregroundStyle(Looped.ink3).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.name).font(.sans(13, weight: 500))
                Text("“\(action.triggers.joined(separator: "”, “"))” → \(action.target)")
                    .font(.mono(11)).foregroundStyle(Looped.ink2)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let result = testResult, result.id == action.id {
                LoopedBadge(result.ok ? "Ran" : "Failed",
                            tint: result.ok ? Looped.moss : Looped.oxblood)
                    .help(result.message)
            }
            Button { test(action) } label: { Image(systemName: "play") }
                .buttonStyle(.icon).help("Test this action now")
            Button { editing = action } label: { Image(systemName: "pencil") }
                .buttonStyle(.icon).help("Edit")
            Button(role: .destructive) { store.remove(action) } label: { Image(systemName: "trash") }
                .buttonStyle(.icon).help("Delete")
        }
        .padding(.vertical, 8)
    }
}

private struct QuickActionEditor: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (QuickAction) -> Void

    @State private var action: QuickAction
    @State private var triggersText: String

    init(action: QuickAction, onSave: @escaping (QuickAction) -> Void) {
        self.onSave = onSave
        _action = State(initialValue: action)
        _triggersText = State(initialValue: action.triggers.joined(separator: ", "))
    }

    private var parsedTriggers: [String] {
        triggersText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var valid: Bool {
        !action.name.trimmingCharacters(in: .whitespaces).isEmpty
        && !parsedTriggers.isEmpty
        && !action.target.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(action.name.isEmpty ? "New Action" : "Edit Action")
                .font(.sans(20, weight: 500)).tracking(-0.5)
                .padding(.bottom, 6)

            SettingField("Name") {
                LoopedField(placeholder: "Open GitHub", text: $action.name)
            }
            SettingField("Triggers",
                         caption: "Comma-separated spoken phrases. A trigger can also be a prefix — “search for cats” fills {{query}} with “cats”.") {
                LoopedField(placeholder: "take me to github, open github", text: $triggersText)
            }
            SettingField("Action") {
                LoopedSelect(selection: $action.kind,
                             options: QuickActionKind.allCases.map { ($0, $0.label) })
            }
            SettingField("Target") {
                LoopedField(placeholder: action.kind.targetHint, text: $action.target, mono: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    action.triggers = parsedTriggers
                    onSave(action)
                    dismiss()
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
            .padding(.top, 14)
        }
        .padding(24)
        .frame(width: 460)
        .font(.sans(13))
        .foregroundStyle(Looped.ink)
        .background(Looped.paper)
    }
}

// MARK: - Style (selection rewrite)

/// Status and configuration for "rewrite my selection". The rules themselves
/// live in a hand-edited `style.json`; this tab reports whether that file
/// parsed, shows what's currently in force, and points at the model settings.
private struct StyleTab: View {
    @ObservedObject var style: StyleStore
    @ObservedObject var learner: StyleLearner
    var embedded = false
    @State private var learningEnabled = d.bool(forKey: PrefKey.styleLearningEnabled)
    @State private var replacements: [String: String] = [:]

    var body: some View {
        SettingsPage(embedded: embedded) {
            learningSection
            rulesSection

            VStack(alignment: .leading, spacing: 6) {
                Text("書き換えは選択範囲をコピーして結果を貼り付けるため、クリップボードの内容が書き換わります。")
                    .lpCaption()
                Text("使うモデルは、音声・AIの整形設定です。")
                    .lpCaption()
            }
            .padding(.top, 16)
        }
        .onAppear {
            style.reload()
            learner.refreshProposals(profile: style.profile)
        }
    }

    private var rulesSection: some View {
        SettingSection("文体ルール") {
            VStack(alignment: .leading, spacing: 12) {
                if let error = style.loadError {
                    // A broken config disables the feature outright rather than
                    // falling back to defaults — a rule you think is on but isn't
                    // is the failure you'd never notice.
                    LoopedAlert(tone: .error, title: error,
                                message: "style.json を読めるまで、書き換えは無効です。")
                } else if let config = style.config {
                    HStack(spacing: 8) {
                        LoopedBadge("読み込み済み", tint: Looped.moss)
                        Text("style.json を読み込み、適用しています。").lpCaption()
                    }

                    templatesSection(config)

                    let rules = SelectionRewriter.mechanicalRules(config.defaultProfile.enforced)
                    if rules.isEmpty {
                        Text("No enforced rules set.").lpCaption()
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Eyebrow("Enforced in code after every reply")
                            ForEach(rules, id: \.self) { rule in
                                Text("• \(rule)").font(.mono(11)).foregroundStyle(Looped.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 12)

            Rule()
            PathRow(icon: "doc.text", path: style.fileURL.path) {
                Button("Reload") { style.reload() }.buttonStyle(.secondaryCompact)
                Button("Reveal") { style.revealInFinder() }.buttonStyle(.secondaryCompact)
            }
        }
    }

    /// Templates, shown whether or not any exist.
    ///
    /// Hiding this when the list is empty is how the feature became invisible:
    /// anyone whose `style.json` predates templates never got the starter
    /// examples, so there was nothing on screen to reveal that templates were
    /// a thing at all.
    @ViewBuilder
    private func templatesSection(_ config: StyleConfig) -> some View {
        if config.templateNames.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("Templates")
                Text("Separate profiles for different kinds of writing — an email voice, a Slack voice — each adding to your base rules. Name one while you speak (\"rewrite it as an email\"), or set a default here.")
                    .lpCaption()
                Button("Add example templates") { style.addExampleTemplates() }
                    .buttonStyle(.secondaryCompact)
                    .help("Adds Email and Slack templates to style.json, which you can then edit")
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                Eyebrow("Default template")
                LoopedSelect(selection: defaultTemplateBinding,
                             options: [("", StyleConfig.baseName)] + config.templateNames.map { ($0, $0) })
                    .frame(maxWidth: 320)
                Text("Used when you don't name one. Say \"rewrite it as \(config.templateNames[0].lowercased())\" to pick a different one for a single rewrite.")
                    .lpCaption()
                if StyleStore.exampleTemplates.contains(where: {
                    config.templates[$0.name.lowercased()] == nil
                }) {
                    Button("Add example templates") { style.addExampleTemplates() }
                        .buttonStyle(.quietLink)
                }
            }
        }
    }

    /// Writes the chosen default straight back into style.json — the file is
    /// the source of truth, so a picker that only changed a preference would
    /// disagree with what the user reads there.
    private var defaultTemplateBinding: Binding<String> {
        Binding(
            get: { style.config?.defaultTemplate ?? "" },
            set: { style.setDefaultTemplate($0.isEmpty ? nil : $0) })
    }

    // MARK: - learned style

    /// Rewriting is never blocked on the corpus — this just reports honestly
    /// which of the three states it's in, so "generic prose" is never mistaken
    /// for "your voice".
    private var learningSection: some View {
        SettingSection("Learned style") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: learner.readiness.symbolName)
                        .font(.system(size: 14, weight: .light))
                        .foregroundStyle(learner.readiness == .matched ? Looped.moss : Looped.ink3)
                    Text(learner.readiness.label).font(.sans(16, weight: 500))
                }

                switch learner.readiness {
                case .generic:
                    Text("Rewrites run on style.json alone for now. Keep dictating and rewriting — your own writing is collected as you go.")
                        .lpCaption()
                case .learning(let have, let need, let needsMoreVariety):
                    // Clamped: `have` can exceed `need` when there's plenty of
                    // writing but it's all the same shape.
                    LoopedProgress(value: Double(min(have, need)), total: Double(need))
                    Text(needsMoreVariety
                         ? "Plenty of samples, but they're all a similar length. Dictating short notes and rewriting longer passages both help."
                         : "\(have) samples so far. Rewrites already use them where they fit the passage.")
                        .lpCaption()
                case .matched:
                    Text("Samples matching each passage are sent with every rewrite, along with your recent edits.")
                        .lpCaption()
                }
            }
            .padding(.vertical, 12)

            Rule()
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(StyleRegister.allCases.enumerated()), id: \.offset) { index, register in
                    if index > 0 { Rectangle().fill(Looped.rule).frame(width: 1).padding(.horizontal, 14) }
                    LoopedStat(label: register.label,
                               value: "\(learner.corpus.sampleCount(in: register))")
                }
                if !learner.corpus.corrections.isEmpty {
                    Rectangle().fill(Looped.rule).frame(width: 1).padding(.horizontal, 14)
                    LoopedStat(label: "Edits", value: "\(learner.corpus.corrections.count)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 12)

            // Style is learned per language, so one global number would imply a
            // voice match that doesn't exist in a language with no samples.
            let languages = learner.corpus.languageCounts
            if languages.count > 1 {
                Rule()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(languages, id: \.language) { entry in
                        HStack(spacing: 6) {
                            let state = learner.readiness(in: entry.language)
                            Image(systemName: state.symbolName)
                                .font(.system(size: 11, weight: .light))
                                .foregroundStyle(state == .matched ? Looped.moss : Looped.ink3)
                            Text("\(LanguageDetector.displayName(entry.language)): \(state.label.lowercased())")
                                .font(.sans(12))
                        }
                    }
                    Text("Samples are only used for passages in the same language — English samples would pull a German rewrite toward English rhythm.")
                        .lpCaption().padding(.top, 2)
                }
                .padding(.vertical, 12)
            }

            if !learner.proposals.isEmpty {
                Rule()
                proposalList.padding(.vertical, 12)
            }

            Rule()
            SettingRow("Learn my style as I use it",
                       caption: "Collects your dictation transcripts and the text you select, on this machine only. A few matching samples are sent with each rewrite — turning this off stops collection but keeps what's already learned.") {
                LoopedSwitch("Learn my style as I use it", isOn: $learningEnabled)
            }
            .onChange(of: learningEnabled) { _, new in
                d.set(new, forKey: PrefKey.styleLearningEnabled)
            }
            Rule()
            PathRow(icon: "doc.text", path: learner.fileURL.path) {
                Button("Reveal") { learner.revealInFinder() }.buttonStyle(.secondaryCompact)
                Button("Forget everything", role: .destructive) { learner.forgetEverything() }
                    .buttonStyle(.destructiveCompact)
            }
        }
    }

    /// Mined rules, offered for confirmation. Never applied on their own — a
    /// rule that switched itself on is as bad as one that silently didn't.
    private var proposalList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Suggested rules")
            ForEach(learner.proposals) { proposal in
                VStack(alignment: .leading, spacing: 6) {
                    Text(proposal.title).font(.sans(13, weight: 500))
                    Text(proposal.evidence).lpCaption()
                    HStack(spacing: 8) {
                        if proposal.acceptsReplacement {
                            // Supplying a replacement moves the rule from the
                            // tier that costs a retry into the one fixed in code.
                            LoopedField(placeholder: "replace with (optional)", text: Binding(
                                get: { replacements[proposal.id] ?? "" },
                                set: { replacements[proposal.id] = $0 }))
                                .frame(maxWidth: 200)
                        }
                        Button("Add rule") {
                            style.accept(proposal, replacement: replacements[proposal.id])
                            learner.refreshProposals(profile: style.profile)
                        }
                        .buttonStyle(.secondaryCompact)
                        Button("No thanks") { learner.dismissProposal(proposal) }
                            .buttonStyle(.quietLink)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: Looped.radius).strokeBorder(Looped.rule))
            }
        }
    }
}

// MARK: - Permissions

private struct PermissionsTab: View {
    @ObservedObject var permissions: PermissionsManager
    @State private var confirmingReset = false

    var body: some View {
        VStack(spacing: 0) {
            PaneScroll {
                SettingSection("アクセス") {
                    row("マイク", granted: permissions.microphoneAuthorized,
                        request: permissions.requestMicrophone, open: permissions.openMicrophoneSettings,
                        note: "録音に使います。")
                    Rule()
                    row("アクセシビリティ", granted: permissions.accessibilityTrusted,
                        request: permissions.requestAccessibility, open: permissions.openAccessibilitySettings,
                        note: "カーソル位置へ貼り付けるために使います。")
                    Rule()
                    row("入力監視", granted: permissions.inputMonitoringGranted,
                        request: { permissions.beginInputMonitoringSetup() }, open: permissions.openInputMonitoringSettings,
                        note: "Fn / Globe キーに使います。")
                    Rule()
                }

                SettingSection("入力監視") {
                    Text("以前の許可が古いビルドに結びついていると、システム設定ではオンに見えても、今のアプリは Fn を受け取れません。下の操作は、このアプリの入力監視だけを消して、もう一度許可を求めます。マイクとアクセシビリティはそのままです。")
                        .lpCaption().padding(.vertical, 12)
                    Button("このアプリの入力監視だけやり直す") {
                        permissions.repairInputMonitoring()
                    }
                    .buttonStyle(.primaryCompact)
                    .padding(.bottom, 12)
                }
            }
            FooterBar {
                Button("再確認") { permissions.refresh() }.buttonStyle(.secondaryCompact)
                Button("すべての権限をリセット…") { confirmingReset = true }.buttonStyle(.destructiveCompact)
                Spacer()
                Button("終了して再起動") { permissions.quitAndRelaunch() }
                    .buttonStyle(.primary)
            }
        }
        .confirmationDialog(
            "VType の権限をすべてリセットしますか？",
            isPresented: $confirmingReset, titleVisibility: .visible
        ) {
            Button("リセットして再起動", role: .destructive) { permissions.resetAndRelaunch() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("マイク、アクセシビリティ、入力監視の許可をすべて消してから再起動します。")
        }
        .onAppear { permissions.startMonitoring() }
        .onDisappear { permissions.stopMonitoring() }
    }

    private func row(_ title: String, granted: Bool, request: @escaping () -> Void,
                     open: @escaping () -> Void, note: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sans(13, weight: 500))
                Text(note).lpCaption()
            }
            Spacer()
            LoopedBadge(granted ? "許可済み" : "未許可",
                        tint: granted ? Looped.moss : Looped.oxblood)
            if !granted {
                Button("許可する", action: request).buttonStyle(.secondaryCompact)
                Button("設定を開く", action: open).buttonStyle(.secondaryCompact)
            }
        }
        .padding(.vertical, 12)
    }
}

// MARK: - About

private struct AboutTab: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var updates: UpdateChecker

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        self.updates = coordinator.updateChecker
    }

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "バージョン \(v) (\(b))"
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch updates.state {
        case .checking:
            progress("アップデートを確認しています…")
        case .updateAvailable(let v, _):
            Button {
                updates.openDownloadPage()
            } label: {
                Label("アップデートがあります: \(v)", systemImage: "arrow.down")
            }
            .buttonStyle(.primary)
        case .downloading(let v):
            progress("アップデート \(v) をダウンロードしています…")
        case .readyToInstall(let v):
            Button {
                updates.installAndRelaunch()
            } label: {
                Label("再起動して \(v) に更新", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.primary)
        case .installing:
            progress("アップデートを適用しています…")
        case .upToDate:
            Text(AppPaths.isLab || AppPaths.isDev
                 ? "新しい配布版があるときは、この画面から更新できます。"
                 : "このビルドでは、上流の配布物による上書き確認を行いません。").lpCaption()
        case .failed:
            Text("アップデートを確認できませんでした。").lpCaption()
        case .idle:
            EmptyView()
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text).lpCaption()
        }
    }

    var body: some View {
        PaneScroll {
            HStack(alignment: .top, spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("VType").font(.sans(20, weight: 500))
                    Text(version).font(.sans(12))
                        .foregroundStyle(Looped.ink3)
                    HStack(spacing: 10) {
                        Button("更新状態を確認") { coordinator.checkForUpdates() }
                            .buttonStyle(.secondaryCompact)
                        updateStatus
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.top, 18)

            Text(APIConnectionMode.current == .relay
                 ? "話した内容を、今使っているアプリへ入力します。標準の認識と整形は研究室の共通中継を使い、Groq APIキーの入力は不要です。"
                 : "話した内容を、今使っているアプリへ入力します。標準の認識と整形は Groq を使い、APIキーはキーチェーンに保存します。端末内の Whisper も選べます。")
                .font(.sans(13)).foregroundStyle(Looped.ink2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.top, 18)

            SettingSection("関連リンク") {
                HStack(spacing: 16) {
                    Link("WhisperKit", destination: URL(string: "https://github.com/argmaxinc/WhisperKit")!)
                        .buttonStyle(.quietLink)
                    Link("KeyboardShortcuts", destination: URL(string: "https://github.com/sindresorhus/KeyboardShortcuts")!)
                        .buttonStyle(.quietLink)
                }
                .padding(.vertical, 14)
            }

            Text("MIT License · Looped Whisper を基にしています")
                .font(.sans(11)).foregroundStyle(Looped.ink3)
                .padding(.top, 8)
        }
    }
}
