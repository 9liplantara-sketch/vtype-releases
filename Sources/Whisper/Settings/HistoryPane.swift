import SwiftUI

/// Two-column dictation history: a compact list and a detail pane.
struct HistoryPane: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var state: AppState
    @ObservedObject private var history: DictationHistory
    @ObservedObject private var pendingHistory: PendingDictationStore
    @ObservedObject private var sheets = SheetsHistorySync.shared
    @State private var search = ""
    @State private var selectedID: UUID?
    @State private var editing: DictationHistory.Entry?
    @State private var confirmingClear = false
    @State private var confirmingPendingClear = false
    @State private var pendingToDelete: UUID?
    @State private var showRaw = false
    @State private var cloudOn = CloudHistoryMode.current == .longTerm

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        self.state = coordinator.state
        self.history = coordinator.history
        self.pendingHistory = coordinator.pendingHistory
    }

    private var matches: [DictationHistory.Entry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter {
            $0.text.localizedCaseInsensitiveContains(query)
                || ($0.rawText?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.formattedText?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.targetAppName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var selected: DictationHistory.Entry? {
        matches.first(where: { $0.id == selectedID }) ?? matches.first
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                listColumn
                Rectangle().fill(Looped.rule).frame(width: 1)
                detailColumn
            }
            if CloudHistoryMode.syncAvailable {
                cloudControls
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Looped.mist.opacity(0.55))
            }
            if state.pendingRecordingCount > 0 {
                pendingRecordingsBar
            }
            FooterBar {
                VStack(alignment: .leading, spacing: 2) {
                    Text(history.entries.isEmpty ? "履歴はありません" : "最新 \(history.entries.count) / 10 件")
                        .font(.sans(12))
                        .foregroundStyle(Looped.ink3)
                    if state.pendingRecordingCount > 0 {
                        Text("復元待ち \(state.pendingRecordingCount) 件  \(Self.byteLabel(state.pendingRecordingBytes))")
                            .font(.sans(11))
                            .foregroundStyle(Looped.ink3)
                    } else if !pendingHistory.entries.isEmpty {
                        Text("未完了 \(pendingHistory.entries.count) 件は、確認するまで残します")
                            .font(.sans(11))
                            .foregroundStyle(Looped.ink3)
                    }
                }
                Spacer()
                Button("直前の入力をコピー") { coordinator.copyLastDictation() }
                    .buttonStyle(.secondaryCompact)
                    .disabled(history.entries.isEmpty && history.latestFailed == nil)
                Button("履歴を消去…") { confirmingClear = true }
                    .buttonStyle(.destructiveCompact)
                    .disabled(history.entries.isEmpty)
            }
        }
        .onAppear {
            if selectedID == nil { selectedID = history.entries.first?.id }
            sheets.refreshStatus()
            cloudOn = CloudHistoryMode.current == .longTerm
        }
        .onChange(of: history.entries.map(\.id)) { _, ids in
            if let selectedID, ids.contains(selectedID) { return }
            self.selectedID = ids.first
        }
        .sheet(item: $editing) { entry in
            CorrectionEditor(entry: entry) { text in
                _ = coordinator.correctDictation(entry.id, to: text)
            }
        }
        .confirmationDialog("履歴をすべて消去しますか？", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("履歴を消去", role: .destructive) { history.clear() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("入力の記録だけを消します。辞書は残ります。")
        }
        .confirmationDialog("復元待ちの録音をすべて削除しますか？", isPresented: $confirmingPendingClear,
                            titleVisibility: .visible) {
            Button("復元待ちを削除", role: .destructive) { coordinator.discardAllPendingRecordings() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("未処理の録音だけを消します。通常の履歴10件は残ります。")
        }
        .confirmationDialog("この復元待ち録音を削除しますか？", isPresented: Binding(
            get: { pendingToDelete != nil },
            set: { if !$0 { pendingToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                if let pendingToDelete { coordinator.discardPendingRecording(pendingToDelete) }
                pendingToDelete = nil
            }
            Button("キャンセル", role: .cancel) { pendingToDelete = nil }
        }
    }

    private var pendingRecordingsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("復元待ちの録音")
                    .font(.sans(12, weight: 500))
                Spacer()
                Text("\(state.pendingRecordingCount) 件  \(Self.byteLabel(state.pendingRecordingBytes))")
                    .font(.sans(11))
                    .foregroundStyle(Looped.ink3)
                Button("すべて削除…") { confirmingPendingClear = true }
                    .buttonStyle(.destructiveCompact)
            }
            ForEach(coordinator.pendingRecordingSessions(), id: \.id) { session in
                HStack(spacing: 8) {
                    Text(Self.stamp.string(from: session.startedAt))
                        .font(.sans(11))
                        .foregroundStyle(Looped.ink3)
                    Text(session.targetAppName?.isEmpty == false ? session.targetAppName! : "入力先不明")
                        .font(.sans(11))
                        .foregroundStyle(Looped.ink2)
                    Spacer()
                    Button("再処理") { coordinator.recoverHistoryEntry(historyID(for: session) ?? session.id) }
                        .buttonStyle(.secondaryCompact)
                    Button("削除") { pendingToDelete = session.id }
                        .buttonStyle(.destructiveCompact)
                }
            }
            Text("通常の履歴は最新10件です。復元待ちは別管理で、削除するまで残します。")
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Looped.mist.opacity(0.55))
    }

    private func historyID(for session: RecordingArchive.Session) -> UUID? {
        history.entries.first(where: { $0.audioFile == session.id.uuidString })?.id
            ?? pendingHistory.entries.first(where: { $0.audioFile == session.id.uuidString })?.id
    }

    private static func byteLabel(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    private var cloudControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("クラウドへ長期保存", isOn: $cloudOn)
                .toggleStyle(.switch)
                .font(.sans(12))
                .onChange(of: cloudOn) { _, enabled in
                    sheets.setCloudEnabled(enabled)
                    if enabled {
                        for entry in history.entries {
                            sheets.enqueue(entry)
                        }
                    }
                }
            Text(sheets.connected ? "Googleアカウント: 接続済み" : "Googleアカウント: 未接続")
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
            Text(lastSyncLabel)
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
            Text("未同期 \(sheets.unsyncedCount) 件")
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
            HStack(spacing: 8) {
                Button("長期履歴を開く") { sheets.openSpreadsheet() }
                    .buttonStyle(.secondaryCompact)
                    .disabled(sheets.spreadsheetURL == nil)
                Button("今すぐ同期") { Task { await sheets.syncNow() } }
                    .buttonStyle(.secondaryCompact)
                    .disabled(!cloudOn || sheets.isSyncing)
                if sheets.connected {
                    Button("Google連携を解除") { sheets.disconnect(); cloudOn = false }
                        .buttonStyle(.secondaryCompact)
                }
            }
            if let error = sheets.lastError {
                Text(error)
                    .font(.sans(11))
                    .foregroundStyle(Looped.oxblood)
            }
            Text("初期設定はこのMacだけです。音声はクラウドへ送りません。")
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
            Text("Google連携は任意です。許可するまで、履歴はこのMacだけに残します。")
                .font(.sans(11))
                .foregroundStyle(Looped.ink3)
        }
    }

    private var lastSyncLabel: String {
        guard let date = sheets.lastSyncAt else { return "最終同期: まだありません" }
        return "最終同期: \(Self.stamp.string(from: date))"
    }

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            LoopedField(placeholder: "検索", text: $search)
            if history.entries.isEmpty {
                EmptyState(title: "まだ入力がありません",
                           message: "文字起こしが終わると、ここに残ります。")
                Spacer()
            } else if matches.isEmpty {
                EmptyState(title: "見つかりません", message: "「\(search)」を含む入力はありません。")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(matches) { entry in
                            Button {
                                selectedID = entry.id
                                showRaw = false
                            } label: {
                                listRow(entry, selected: selected?.id == entry.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
        .padding(20)
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Looped.mist.opacity(0.55))
    }

    private func listRow(_ entry: DictationHistory.Entry, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(Self.stamp.string(from: entry.date))
                    .font(.sans(11))
                    .foregroundStyle(Looped.ink3)
                Spacer(minLength: 0)
                Text(statusLabel(entry))
                    .font(.sans(11, weight: 500))
                    .foregroundStyle(selected ? Looped.ink : Looped.ink2)
            }
            Text(preview(entry.text))
                .font(.sans(13))
                .foregroundStyle(Looped.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                Text(durationLabel(entry.duration))
                Text(entry.targetAppName?.isEmpty == false ? entry.targetAppName! : "入力先不明")
            }
            .font(.sans(11))
            .foregroundStyle(Looped.ink3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Looped.accentWash : Looped.paper)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Looped.accentFill.opacity(0.7) : Looped.rule, lineWidth: 1)
        )
    }

    private var detailColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let entry = selected {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.stamp.string(from: entry.date))
                            .font(.sans(13, weight: 500))
                        Text("\(durationLabel(entry.duration))  ·  \(entry.targetAppName ?? "入力先不明")  ·  \(statusLabel(entry))")
                            .font(.sans(12))
                            .foregroundStyle(Looped.ink2)
                    }
                    Spacer()
                }

                Picker("表示", selection: $showRaw) {
                    Text("整形後").tag(false)
                    Text("認識原文").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)

                ScrollView {
                    Text(detailText(entry))
                        .font(.sans(14))
                        .foregroundStyle(Looped.ink)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 8) {
                    Button("コピー") { ClipboardService.set(detailText(entry)) }
                        .buttonStyle(.secondaryCompact)
                        .disabled(!entry.hasRecognizedText)
                    if entry.isRestoreWaiting {
                        Button("録音から再処理") { coordinator.recoverHistoryEntry(entry.id) }
                            .buttonStyle(.secondaryCompact)
                            .disabled(coordinator.state.isBusy || coordinator.state.isRecording)
                    }
                    Button("再整形") { coordinator.reformatDictation(entry.id) }
                        .buttonStyle(.secondaryCompact)
                        .disabled(!entry.canReformat || coordinator.state.isBusy)
                    Button("訂正") { editing = entry }
                        .buttonStyle(.secondaryCompact)
                    Spacer()
                    Button("削除") {
                        history.delete(entry.id)
                    }
                    .buttonStyle(.destructiveCompact)
                }
            } else {
                EmptyState(title: "履歴を選んでください",
                           message: "左の一覧から入力を選ぶと、全文を確認できます。")
                Spacer()
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func detailText(_ entry: DictationHistory.Entry) -> String {
        if showRaw {
            return (entry.rawText?.isEmpty == false ? entry.rawText : entry.text) ?? entry.text
        }
        return (entry.formattedText?.isEmpty == false ? entry.formattedText : entry.text) ?? entry.text
    }

    private func preview(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        return lines.prefix(2).joined(separator: "\n")
    }

    private func durationLabel(_ duration: TimeInterval?) -> String {
        // Missing or sub-second leftovers are not a real measured length.
        guard let duration, duration >= 1 else { return "—" }
        let s = Int(duration.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func statusLabel(_ entry: DictationHistory.Entry) -> String {
        if entry.isRestoreWaiting { return "復元待ち" }
        if entry.isCorrected { return "訂正済み" }
        if entry.formattingRejected == true { return "原文を使用" }
        if entry.formattedText?.isEmpty == false { return "整形済み" }
        return "認識のみ"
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
            Text("入力を訂正")
                .font(.sans(20, weight: 500))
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

            HStack(spacing: 8) {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Button("訂正を保存") {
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
