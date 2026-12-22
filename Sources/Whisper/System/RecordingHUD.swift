import AppKit
import SwiftUI

/// Bottom-of-screen recording indicator. Non-activating, so it never steals
/// focus from the app the user is dictating into.
@MainActor
final class RecordingHUDController {
    private var panel: NSPanel?
    private let model = RecordingHUDModel()
    private var hideWork: DispatchWorkItem?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    var onCopy: (() -> Void)?

    func show() {
        hideWork?.cancel()
        hideWork = nil
        model.phase = .recording
        present()
    }

    func showPhase(_ phase: RecordingHUDModel.Phase) {
        hideWork?.cancel()
        hideWork = nil
        model.phase = phase
        present()
    }

    func showError(_ message: String, canRetry: Bool, canCopy: Bool) {
        hideWork?.cancel()
        hideWork = nil
        model.phase = .error
        model.errorTitle = "エラー"
        model.errorMessage = message
        model.canRetry = canRetry
        model.canCopy = canCopy
        present()
    }

    func showSaved(_ message: String) {
        hideWork?.cancel()
        hideWork = nil
        model.phase = .error
        model.errorTitle = "保存済み"
        model.errorMessage = message
        model.canRetry = false
        model.canCopy = true
        present()
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        guard delay > 0 else {
            panel?.orderOut(nil)
            model.resetWaveform()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
            self?.model.resetWaveform()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func update(elapsed: TimeInterval, remaining: TimeInterval?, maxDuration: TimeInterval, level: Float) {
        model.elapsed = elapsed
        model.remaining = remaining
        model.maxDuration = maxDuration
        model.level = level
        model.countingDown = remaining != nil
        model.push(level: level)
    }

    private func present() {
        if panel == nil { panel = makePanel() }
        refreshFrame()
        panel?.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 312, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // Clicks reach the stop control, but the panel never becomes key.
        panel.ignoresMouseEvents = false
        panel.becomesKeyOnlyIfNeeded = true
        let root = RecordingHUDView(
            model: model,
            onStop: { [weak self] in self?.onStop?() },
            onRetry: { [weak self] in self?.onRetry?() },
            onOpenHistory: { [weak self] in self?.onOpenHistory?() },
            onCopy: { [weak self] in self?.onCopy?() }
        )
        panel.contentView = NSHostingView(rootView: root)
        return panel
    }

    private func refreshFrame() {
        guard let panel, let screen = NSScreen.main else { return }
        let size = NSSize(width: 312, height: model.phase == .error ? 108 : 72)
        panel.setContentSize(size)
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + 24
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

@MainActor
final class RecordingHUDModel: ObservableObject {
    enum Phase: Equatable {
        case recording
        case recognizing
        case formatting
        case done
        case error
    }

    static let barCount = 16

    @Published var phase: Phase = .recording
    @Published var elapsed: TimeInterval = 0
    @Published var remaining: TimeInterval?
    @Published var maxDuration: TimeInterval = 600
    @Published var level: Float = 0
    @Published var countingDown = false
    @Published var levels: [Float] = Array(repeating: 0.12, count: barCount)
    @Published var errorMessage = "内容を確認してください"
    @Published var errorTitle = "エラー"
    @Published var canRetry = false
    @Published var canCopy = false

    var progress: Double {
        guard maxDuration > 0 else { return 0 }
        return min(1, max(0, elapsed / maxDuration))
    }

    func push(level: Float) {
        var next = levels
        next.removeFirst()
        next.append(min(1, max(0.08, level)))
        levels = next
    }

    func resetWaveform() {
        levels = Array(repeating: 0.12, count: Self.barCount)
        level = 0
        phase = .recording
        countingDown = false
        elapsed = 0
        errorMessage = "内容を確認してください"
        canRetry = false
        canCopy = false
    }
}

private struct RecordingHUDView: View {
    @ObservedObject var model: RecordingHUDModel
    var onStop: () -> Void
    var onRetry: () -> Void
    var onOpenHistory: () -> Void
    var onCopy: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .opacity(model.countingDown && model.phase == .recording ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.sans(12, weight: 500))
                        .foregroundStyle(Looped.ink)
                    Text(subtitle)
                        .font(.sans(11))
                        .foregroundStyle(Looped.ink2)
                        .monospacedDigit()
                }
                Spacer(minLength: 6)
                if model.phase == .recording {
                    waveform
                    Button(action: onStop) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Looped.ink)
                            .frame(width: 10, height: 10)
                            .padding(7)
                            .background(Circle().fill(Looped.mist))
                    }
                    .buttonStyle(.plain)
                    .help("録音を停止")
                    .accessibilityLabel("録音を停止")
                } else if model.phase == .recognizing || model.phase == .formatting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Looped.accentFill)
                }
            }
            if model.phase == .error {
                HStack(spacing: 8) {
                    if model.canCopy {
                        Button("コピー", action: onCopy)
                            .buttonStyle(.plain)
                            .font(.sans(11, weight: 500))
                    }
                    if model.canRetry {
                        Button("再試行", action: onRetry)
                            .buttonStyle(.plain)
                            .font(.sans(11, weight: 500))
                    }
                    Button("履歴を開く", action: onOpenHistory)
                        .buttonStyle(.plain)
                        .font(.sans(11, weight: 500))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Looped.ink)
            }
            if model.phase == .recording {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Looped.rule)
                        Capsule().fill(Looped.accentFill)
                            .frame(width: max(6, geo.size.width * model.progress))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 312, height: model.phase == .error ? 108 : 72)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Looped.paper)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 16, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Looped.rule.opacity(0.85), lineWidth: 1)
        )
    }

    private var title: String {
        switch model.phase {
        case .recording: return model.countingDown ? "まもなく終了" : "録音中"
        case .recognizing: return "認識中"
        case .formatting: return "整形中"
        case .done: return "完了"
        case .error: return model.errorTitle
        }
    }

    private var subtitle: String {
        switch model.phase {
        case .recording:
            if let remaining = model.remaining {
                return "残り \(Self.clock(remaining))"
            }
            return "\(Self.clock(model.elapsed)) / \(Self.clock(model.maxDuration))"
        case .recognizing: return "文字にしています"
        case .formatting: return "文章を整えています"
        case .done: return "入力しました"
        case .error: return model.errorMessage
        }
    }

    private var dotColor: Color {
        model.phase == .error && model.errorTitle == "エラー" ? Looped.oxblood : Looped.accentFill
    }

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(model.levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(Looped.accentFill)
                        .frame(width: 2.5, height: barHeight(model.levels[index], index: index, time: t))
                }
            }
        }
        .frame(width: 84, height: 24)
        .accessibilityHidden(true)
    }

    private func barHeight(_ level: Float, index: Int, time: TimeInterval) -> CGFloat {
        let breath = reduceMotion ? 1 : (0.90 + 0.10 * sin(time * 2.4 + Double(index) * 0.55))
        return max(5, 22 * CGFloat(level) * CGFloat(breath))
    }

    private static func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
