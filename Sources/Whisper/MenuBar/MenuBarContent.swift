import SwiftUI

struct MenuBarContent: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var state: AppState
    @ObservedObject private var history: DictationHistory

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        self.state = coordinator.state
        self.history = coordinator.history
    }

    var body: some View {
        Text(appName)
        Text(state.status.menuLabel)

        if let error = state.lastError {
            Text(error.displayText)
            Button("閉じる") { state.clearError() }
        }

        if let warning = state.lastWarning {
            Text(warning)
        }

        Divider()

        Button("VTypeを開く") {
            MainWindow.show(pane: "history")
        }

        Button(state.isRecording ? "録音を停止" : "録音を開始（Fn）") {
            coordinator.toggleRecording()
        }

        Button("直前の入力をコピー") {
            coordinator.copyLastDictation()
        }
        .disabled(history.entries.isEmpty)

        Button("直前の入力を貼り付け") {
            coordinator.pasteLastDictation()
        }
        .disabled(history.entries.isEmpty || state.isRecording || state.isBusy)

        Menu("最近の入力") {
            if history.entries.isEmpty {
                Text("まだ入力がありません")
            } else {
                ForEach(history.entries.prefix(10)) { entry in
                    Button("\(MenuBarContent.stamp.string(from: entry.date))  \(MenuBarContent.preview(entry.text))") {
                        coordinator.copyHistoryEntry(entry.id)
                    }
                }
            }
        }
        .disabled(history.entries.isEmpty)

        Button("履歴画面を開く") {
            openSettingsPane("history")
        }

        Button("辞書を開く") {
            openSettingsPane("vocabulary")
        }

        Button("設定") {
            openSettingsPane("general")
        }
        .keyboardShortcut(",")

        if APIConnectionMode.current == .relay {
            Button("利用状況・認証状態") {
                openSettingsPane("general")
            }
        }

        if state.pendingRecordingCount > 0 {
            Menu("未処理の録音（\(state.pendingRecordingCount)件）") {
                Button("復元") {
                    coordinator.recoverLatestRecording()
                }
                Button("履歴で確認") {
                    MainWindow.show(pane: "history")
                }
                Button("削除") {
                    coordinator.discardLatestPendingRecording()
                }
            }
            .disabled(state.isRecording || state.isBusy)
        }

        Divider()

        Button("VTypeについて") {
            openSettingsPane("about")
        }

        Button("VTypeを終了") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    /// One menu line's worth of a dictation. Kept for history previews and tests.
    nonisolated static func preview(_ text: String, limit: Int = 48) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    private func openSettingsPane(_ pane: String) {
        MainWindow.show(pane: pane)
    }

    private var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "VType"
    }
}

enum SettingsNavigation {
    static let paneKey = "vtypeSettingsPane"
    static let note = Notification.Name("vtypeOpenSettingsPane")

    static func open(_ pane: String) {
        UserDefaults.standard.set(pane, forKey: paneKey)
        NotificationCenter.default.post(name: note, object: pane)
    }
}
