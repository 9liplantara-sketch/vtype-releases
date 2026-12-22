import AppKit
import SwiftUI

/// Developer-only connection controls. Personal use stays on the local Groq key
/// unless this Mac is deliberately switched to the shared relay.
struct RelayDeveloperSettings: View {
    @ObservedObject private var session = RelaySession.shared
    @State private var mode = APIConnectionMode.current.rawValue
    @State private var relayURL = UserDefaults.standard.string(forKey: PrefKey.relayBaseURL) ?? ""
    @State private var labAPI = UserDefaults.standard.string(forKey: PrefKey.labAPIBaseURL) ?? ""
    @State private var labSite = UserDefaults.standard.string(forKey: PrefKey.labSiteOrigin) ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("複数人利用の接続")
                .font(.sans(13, weight: 500))
                .foregroundStyle(Looped.ink)
            Text("標準はこのMacのAPIキーです。共通中継は検証用で、切り替えても個人利用のキーは残ります。")
                .font(.sans(12))
                .foregroundStyle(Looped.ink2)
            LoopedSelect(selection: $mode, options: APIConnectionMode.allCases.map { ($0.rawValue, $0.label) })
                .frame(maxWidth: 320)
                .onChange(of: mode) { _, value in
                    UserDefaults.standard.set(value, forKey: PrefKey.apiConnectionMode)
                }
            if mode == APIConnectionMode.relay.rawValue {
                LoopedField(placeholder: "中継URL  例: http://127.0.0.1:8787", text: $relayURL)
                    .onChange(of: relayURL) { _, value in
                        UserDefaults.standard.set(value, forKey: PrefKey.relayBaseURL)
                    }
                LoopedField(placeholder: "研究室API  例: http://127.0.0.1:8790", text: $labAPI)
                    .onChange(of: labAPI) { _, value in
                        UserDefaults.standard.set(value, forKey: PrefKey.labAPIBaseURL)
                    }
                LoopedField(placeholder: "研究室サイト  例: http://127.0.0.1:8888", text: $labSite)
                    .onChange(of: labSite) { _, value in
                        UserDefaults.standard.set(value, forKey: PrefKey.labSiteOrigin)
                    }
                HStack(spacing: 8) {
                    if session.isLoggedIn {
                        Text(session.email.isEmpty ? "ログイン済み" : session.email)
                            .font(.sans(12))
                            .foregroundStyle(Looped.ink2)
                        Button("ログアウト") { session.signOut() }
                            .buttonStyle(.secondaryCompact)
                        if session.isAdmin, let url = URL(string: (UserDefaults.standard.string(forKey: PrefKey.labSiteOrigin) ?? "") + "/lab_manager.html?page=software") {
                            Button("ソフトウェア管理を開く") { NSWorkspace.shared.open(url) }
                                .buttonStyle(.secondaryCompact)
                        }
                    } else {
                        Button("研究室サイトの認証を引き継ぐ") {
                            Task { await session.signIn() }
                        }
                        .buttonStyle(.primaryCompact)
                    }
                }
                if let error = session.lastError, !error.isEmpty {
                    Text(error).font(.sans(12)).foregroundStyle(Looped.ink2)
                }
            }
        }
        .padding(.vertical, 8)
    }
}

/// Lab distribution status. Users never enter a Groq API key.
struct LabRelayStatusSettings: View {
    @ObservedObject private var session = RelaySession.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("研究室の共通接続")
                .font(.sans(13, weight: 500))
                .foregroundStyle(Looped.ink)
            Text("Groq のAPIキー入力は不要です。研究室サイトのログイン状態を使います。")
                .font(.sans(12))
                .foregroundStyle(Looped.ink2)
            HStack(spacing: 8) {
                if session.isLoggedIn {
                    Text(session.email.isEmpty ? "ログイン済み" : session.email)
                        .font(.sans(12))
                        .foregroundStyle(Looped.ink2)
                    Button("ログアウト") { session.signOut() }
                        .buttonStyle(.secondaryCompact)
                } else {
                    Button("研究室サイトの認証を引き継ぐ") {
                        Task { await session.signIn() }
                    }
                    .buttonStyle(.primaryCompact)
                }
            }
            if session.isLoggedIn {
                Text(usageLine)
                    .font(.sans(12))
                    .foregroundStyle(Looped.ink2)
            }
            if let error = session.lastError, !error.isEmpty {
                Text(error).font(.sans(12)).foregroundStyle(Looped.ink2)
            }
        }
        .padding(.vertical, 8)
        .onAppear { Task { await session.refreshUsage() } }
    }

    private var usageLine: String {
        let minutes = session.audioSeconds / 60
        let used = String(format: "今月の利用: %d回、%.1f分", session.dictations, minutes)
        if session.monthlyAudioSecondsLimit > 0 {
            return used + String(format: " / 上限 %.0f分", session.monthlyAudioSecondsLimit / 60)
        }
        if session.estimatedYen > 0 {
            return used + "、概算 \(session.estimatedYen)円"
        }
        return used
    }
}
