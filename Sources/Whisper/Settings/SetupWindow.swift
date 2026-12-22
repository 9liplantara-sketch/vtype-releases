import AppKit
import SwiftUI

/// First-run setup for the menu-bar app. Shown until the user finishes it.
@MainActor
final class SetupWindowController {
    static let shared = SetupWindowController()
    private var window: NSWindow?

    func showIfNeeded(coordinator: Coordinator) {
        guard !UserDefaults.standard.bool(forKey: PrefKey.setupCompleted) else { return }
        show(coordinator: coordinator)
    }

    func show(coordinator: Coordinator) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 740),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "VType"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            window.contentView = NSHostingView(rootView: SetupView(coordinator: coordinator) { [weak self] in
                self?.window?.close()
                if UserDefaults.standard.bool(forKey: PrefKey.setupCompleted) {
                    MainWindow.show(pane: "history")
                }
            })
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SetupView: View {
    @ObservedObject var coordinator: Coordinator
    @ObservedObject private var permissions: PermissionsManager
    var onClose: () -> Void

    @ObservedObject private var relaySession = RelaySession.shared
    @State private var apiKey = ""
    @State private var keySaved = false
    private var usesRelay: Bool { APIConnectionMode.current == .relay }

    init(coordinator: Coordinator, onClose: @escaping () -> Void) {
        self.coordinator = coordinator
        self.permissions = coordinator.permissions
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                Text("VType へようこそ")
                    .font(.sans(24, weight: 500))
                    .foregroundStyle(Looped.ink)
                Text("音声をテキストに変換する、あなたの入力パートナーです。")
                    .font(.sans(13))
                    .foregroundStyle(Looped.ink2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 36)
            .padding(.horizontal, 32)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    setupRow(1, title: "マイクの許可",
                             detail: "話した声を録音します。",
                             done: permissions.microphoneAuthorized) {
                        permissions.requestMicrophone()
                    }
                    setupRow(2, title: "アクセシビリティの許可",
                             detail: "文字を、今使っているアプリへ貼り付けます。",
                             done: permissions.accessibilityTrusted) {
                        permissions.requestAccessibility()
                    }
                    setupRow(3, title: "入力監視の許可",
                             detail: "Fnキーで開始と終了をします。予備は ⌃⌥D です。",
                             done: permissions.inputMonitoringGranted) {
                        permissions.beginInputMonitoringSetup()
                    }
                    if !permissions.inputMonitoringGranted {
                        inputMonitoringHelp
                    }
                    setupRow(4, title: "Fnキーの確認",
                             detail: fnTestDetail,
                             done: fnTestDone) {
                        coordinator.beginSetupFnTest()
                    }
                    if permissions.inputMonitoringGranted && !fnTestDone && !coordinator.fnPausedForPersonalVType {
                        Text("Fnキーを一度押して、離してください。確認できるまで、この画面で待ちます。")
                            .font(.sans(12))
                            .foregroundStyle(Looped.ink2)
                            .padding(.leading, 36)
                    }
                    Text("Fnを単独で押したときに絵文字パネルが開く場合は、システム設定 → キーボード の「🌐キーを押して」を「何もしない」にしてください。VType はこの設定を変更しません。Fnと矢印キーなどの組み合わせは、これまでどおり使えます。")
                        .font(.sans(12))
                        .foregroundStyle(Looped.ink2)
                        .padding(.leading, 36)
                    Button("キーボード設定を開く") {
                        coordinator.permissions.openKeyboardSettings()
                    }
                    .buttonStyle(.secondaryCompact)
                    .padding(.leading, 36)
                    if permissions.inputMonitoringNeedsRelaunch {
                        Text("入力監視は許可されました。Fnキーを使えるようにするため、VType を再起動しています。")
                            .font(.sans(12))
                            .foregroundStyle(Looped.ink2)
                            .padding(.leading, 36)
                    }
                    if usesRelay && AppPaths.usesLabRelay {
                        setupRow(5, title: "Macの音声認識の許可",
                                 detail: speechPermissionDetail,
                                 done: permissions.speechRecognitionAuthorized) {
                            permissions.requestSpeechRecognition()
                        }
                    }
                    if usesRelay {
                        setupRow(AppPaths.usesLabRelay ? 6 : 5, title: "研究室サイトの認証",
                                 detail: relaySession.isLoggedIn
                                    ? (relaySession.email.isEmpty ? "ログイン済みです。" : relaySession.email)
                                    : "研究室サイトにログインできるメンバーが使えます。",
                                 done: relaySession.isLoggedIn) {}
                        if !relaySession.isLoggedIn {
                            Button("研究室サイトの認証を引き継ぐ") {
                                Task { await relaySession.signIn() }
                            }
                            .buttonStyle(.secondaryCompact)
                            .padding(.leading, 36)
                        }
                        if let error = relaySession.lastError, !error.isEmpty {
                            Text(error).font(.sans(12)).foregroundStyle(Looped.ink2).padding(.leading, 36)
                        }
                    } else {
                        setupRow(5, title: "APIキーの設定",
                                 detail: keySaved ? "キーチェーンに保存済みです。" : "音声認識と文章整形に使います。",
                                 done: keySaved) {}
                        if !keySaved {
                            HStack(spacing: 8) {
                                LoopedField(placeholder: "Groq APIキー", text: $apiKey, secure: true)
                                Button("保存") {
                                    let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty else { return }
                                    Keychain.set(trimmed, account: GroqTranscriptionClient.keychainAccount)
                                    apiKey = ""
                                    keySaved = true
                                }
                                .buttonStyle(.secondaryCompact)
                                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            .padding(.leading, 36)
                        }
                    }
                    setupRow(usesRelay && AppPaths.usesLabRelay ? 7 : 6, title: "完了",
                             detail: "準備ができたら、すぐに使えます。",
                             done: ready) {}
                }
                .padding(.horizontal, 32)
                .padding(.top, 28)
                .padding(.bottom, 12)
            }

            HStack {
                Button("あとで") { onClose() }
                    .buttonStyle(.secondary)
                Spacer()
                Button("続ける") {
                    coordinator.endSetupFnTest()
                    UserDefaults.standard.set(true, forKey: PrefKey.setupCompleted)
                    onClose()
                }
                .buttonStyle(.primary)
                .disabled(!ready)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
        }
        .frame(width: 560, height: 740)
        .background(Looped.paper)
        .onAppear {
            permissions.refresh()
            permissions.startMonitoring()
            keySaved = !(Keychain.get(account: GroqTranscriptionClient.keychainAccount) ?? "").isEmpty
            Task { await relaySession.restoreIfNeeded() }
            if permissions.inputMonitoringGranted {
                coordinator.beginSetupFnTest()
            }
        }
        .onDisappear {
            permissions.stopMonitoring()
            coordinator.endSetupFnTest()
        }
        .onChange(of: permissions.inputMonitoringGranted) { _, granted in
            if granted {
                coordinator.beginSetupFnTest()
            }
        }
        .onChange(of: permissions.accessibilityTrusted) { _, _ in
            permissions.refresh()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            permissions.refresh()
            if permissions.inputMonitoringGranted && !coordinator.fnTapIsActive && !coordinator.fnPausedForPersonalVType {
                coordinator.beginSetupFnTest()
            }
        }
    }

    private var inputMonitoringHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("「許可する」を押すと、macOS が確認を出します。確認が出ない場合や、あとから変更する場合は、入力監視の設定画面を開きます。")
            Text("1. システム設定 → プライバシーとセキュリティ → 入力監視 を開きます。")
            Text("2. 一覧の VType をオンにします。確認画面に VType と出ます。変更するには、左下の鍵アイコンからロックを解除します。")
            Text("3. 一覧に VType がないときは、一覧の下の「+」を押し、アプリケーションフォルダの VType を追加してからオンにします。画面下の案内から、VType を一覧へドラッグしても追加できます。")
            Text("4. VType に戻ると、許可の状態を自動で確認します。オンにしたのに Fnキーが使えない場合は、VType が一度再起動します。")
            Button("入力監視の設定を開く") {
                permissions.inputMonitoringHelpVisible = true
                permissions.openInputMonitoringSettings()
            }
            .buttonStyle(.secondaryCompact)
        }
        .font(.sans(12))
        .foregroundStyle(Looped.ink2)
        .padding(.leading, 36)
        .padding(.bottom, 4)
    }

    private var speechPermissionDetail: String {
        if permissions.speechRecognitionAuthorized && !permissions.onDeviceSpeechAvailable {
            return "許可済みです。このMacでは端末内の音声認識を利用できないため、Appleのクラウド認識には切り替えません。"
        }
        if permissions.speechRecognitionAuthorized {
            return "Groqで認識できないときに、このMacの中で文字にします。"
        }
        return "Groqで認識できないときの予備として、Macの音声認識を許可します。処理はこのMacの中で行います。"
    }

    private var fnTestDetail: String {
        if coordinator.fnPausedForPersonalVType {
            return "このMacでは個人利用版が起動中のため、Fnキー確認は省略します。"
        }
        if coordinator.setupFnDetected {
            return "Fnキーを確認できました。"
        }
        if permissions.inputMonitoringGranted {
            return "Fnキーを一度押して、反応することを確認します。"
        }
        return "入力監視を許可すると、Fnキーを確認できます。"
    }

    private var fnTestDone: Bool {
        coordinator.fnPausedForPersonalVType || coordinator.setupFnDetected
    }

    private var ready: Bool {
        permissions.microphoneAuthorized
            && permissions.accessibilityTrusted
            && permissions.inputMonitoringGranted
            && fnTestDone
            && (usesRelay ? relaySession.isLoggedIn : keySaved)
    }

    private func setupRow(_ step: Int, title: String, detail: String, done: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Looped.accentFill : Looped.mist)
                    .frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Looped.accentText)
                } else {
                    Text("\(step)")
                        .font(.sans(11, weight: 500))
                        .foregroundStyle(Looped.ink2)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sans(14, weight: 500)).foregroundStyle(Looped.ink)
                Text(detail).font(.sans(12)).foregroundStyle(Looped.ink2)
            }
            Spacer()
            if !done && (step <= 4 || title == "Macの音声認識の許可") {
                Button(step == 4 ? "確認する" : "許可する", action: action)
                    .buttonStyle(.secondaryCompact)
            }
        }
        .padding(.vertical, 6)
    }
}
