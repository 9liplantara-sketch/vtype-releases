import SwiftUI

/// Dictionary list first. The add/edit form appears only when requested.
struct VocabularyPane: View {
    @ObservedObject var vocabulary: VocabularyStore
    @State private var query = ""
    @State private var editor: EditorMode?

    private enum EditorMode: Identifiable {
        case add
        case edit(VocabularyEntry)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let entry): return entry.id.uuidString
            }
        }
    }

    private var recognitionCount: Int {
        let prompt = VocabularySelector.recognitionPrompt(
            from: vocabulary.entries,
            includeReadings: UserDefaults.standard.bool(forKey: PrefKey.includeReadingsInPrompt))
        guard !prompt.isEmpty else { return 0 }
        return prompt.split(separator: "、").count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vocabulary.entries.isEmpty
                     ? "用語はまだありません"
                     : "\(vocabulary.entries.count) 語（認識に使う上限内: \(recognitionCount) 語）")
                    .font(.sans(12))
                    .foregroundStyle(Looped.ink2)
                Spacer()
                Button("＋追加") { editor = .add }
                    .buttonStyle(.primaryCompact)
            }
            .padding(.horizontal, Looped.gutter)
            .padding(.top, 8)
            .padding(.bottom, 12)

            PaneScroll {
                LoopedField(placeholder: "検索", text: $query)
                    .padding(.bottom, 12)

                if vocabulary.entries.isEmpty {
                    EmptyState(title: "まだ用語がありません",
                               message: "誤認識されやすい名前や専門用語を登録します。辞書は履歴とは別に保存されます。")
                } else if vocabulary.filtered(query: query).isEmpty {
                    EmptyState(title: "見つかりません", message: "「\(query)」を含む用語はありません。")
                }

                ForEach(vocabulary.filtered(query: query)) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.spelling).font(.sans(14, weight: 500))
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
                        Button("編集") { editor = .edit(entry) }
                            .buttonStyle(.quietLink)
                        Button(role: .destructive) { vocabulary.remove(entry) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.icon)
                        .help("削除")
                    }
                    .padding(.vertical, 14)
                    Rule()
                }
            }
        }
        .onAppear { vocabulary.reload() }
        .sheet(item: $editor) { mode in
            switch mode {
            case .add:
                VocabularyEditor(entry: VocabularyEntry(spelling: "")) { entry in
                    vocabulary.add(entry.spelling, reading: entry.reading, aliases: entry.aliases, priority: entry.priority)
                }
            case .edit(let entry):
                VocabularyEditor(entry: entry) { vocabulary.update($0) }
            }
        }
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
            Text(entry.spelling.isEmpty ? "用語を追加" : "用語を編集")
                .font(.sans(16, weight: 500))
            LoopedField(placeholder: "正式表記", text: $entry.spelling)
            LoopedField(placeholder: "読み（任意）", text: $entry.reading)
            LoopedField(placeholder: "別表記（読点区切り）", text: $aliasesText)
            Toggle("優先用語", isOn: $entry.priority)
                .toggleStyle(.loopedCheckbox)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .buttonStyle(.secondary)
                Button("保存") {
                    entry.aliases = aliasesText
                        .split(separator: "、")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    onSave(entry)
                    dismiss()
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(entry.spelling.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(Looped.paper)
    }
}
