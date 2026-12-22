import AppKit
import CryptoKit
import Darwin
import Foundation

/// Optional long-term history in the user's own Google account.
/// Audio never leaves this Mac. The lab server never receives the text.
@MainActor
final class SheetsHistorySync: ObservableObject {
    static let shared = SheetsHistorySync()

    @Published private(set) var connected = false
    @Published private(set) var lastSyncAt: Date?
    @Published private(set) var unsyncedCount = 0
    @Published private(set) var lastError: String?
    @Published private(set) var spreadsheetURL: URL?
    @Published var isSyncing = false

    private let queueURL: URL
    private var queue: [DictationHistory.Entry] = []
    private var syncedIDs: Set<String> = []

    init(queueURL: URL = AppPaths.sheetsQueueFile) {
        self.queueURL = queueURL
        load()
        refreshStatus()
    }

    var cloudEnabled: Bool {
        CloudHistoryMode.current == .longTerm
    }

    func refreshStatus() {
        connected = GoogleSheetsAuth.hasRefreshToken
        lastSyncAt = UserDefaults.standard.object(forKey: PrefKey.sheetsLastSyncAt) as? Date
        if let raw = UserDefaults.standard.string(forKey: PrefKey.sheetsSpreadsheetURL) {
            spreadsheetURL = URL(string: raw)
        } else {
            spreadsheetURL = nil
        }
        unsyncedCount = queue.count
    }

    func setCloudEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(
            (enabled ? CloudHistoryMode.longTerm : CloudHistoryMode.localOnly).rawValue,
            forKey: PrefKey.cloudHistoryMode
        )
        if enabled {
            Task { await connectAndSync() }
        }
        refreshStatus()
    }

    func connectAndSync() async {
        lastError = nil
        do {
            if !GoogleSheetsAuth.hasRefreshToken {
                try await GoogleSheetsAuth.connect()
            }
            try await ensureSpreadsheet()
            await syncNow()
        } catch {
            lastError = error.localizedDescription
        }
        refreshStatus()
    }

    func disconnect() {
        GoogleSheetsAuth.disconnect()
        UserDefaults.standard.set(CloudHistoryMode.localOnly.rawValue, forKey: PrefKey.cloudHistoryMode)
        lastError = nil
        refreshStatus()
    }

    func enqueue(_ entry: DictationHistory.Entry) {
        guard CloudHistoryMode.current == .longTerm else { return }
        guard !syncedIDs.contains(entry.id.uuidString) else { return }
        queue.removeAll { $0.id == entry.id }
        queue.append(entry)
        save()
        refreshStatus()
        Task { await syncNow() }
    }

    func restorePending(_ entries: [DictationHistory.Entry]) {
        for entry in entries where entry.needsCloudSync {
            enqueue(entry)
        }
    }

    func syncNow() async {
        guard CloudHistoryMode.current == .longTerm else { return }
        guard GoogleSheetsAuth.hasRefreshToken else {
            lastError = "Googleアカウントが未接続です。"
            refreshStatus()
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        defer {
            isSyncing = false
            refreshStatus()
        }
        do {
            try await ensureSpreadsheet()
            let pending = queue
            guard !pending.isEmpty else {
                lastSyncAt = Date()
                UserDefaults.standard.set(lastSyncAt, forKey: PrefKey.sheetsLastSyncAt)
                return
            }
            let existing = try await GoogleSheetsAuth.existingIDs()
            let fresh = pending.filter { !existing.contains($0.id.uuidString) && !syncedIDs.contains($0.id.uuidString) }
            if !fresh.isEmpty {
                try await GoogleSheetsAuth.append(fresh)
            }
            for entry in pending {
                syncedIDs.insert(entry.id.uuidString)
            }
            queue.removeAll { syncedIDs.contains($0.id.uuidString) }
            save()
            lastSyncAt = Date()
            UserDefaults.standard.set(lastSyncAt, forKey: PrefKey.sheetsLastSyncAt)
            lastError = nil
        } catch {
            lastError = "同期できませんでした。未同期の入力はこのMacに残しています。"
        }
    }

    func openSpreadsheet() {
        guard let spreadsheetURL else {
            lastError = "長期履歴のスプレッドシートがまだありません。"
            return
        }
        NSWorkspace.shared.open(spreadsheetURL)
    }

    private func ensureSpreadsheet() async throws {
        if UserDefaults.standard.string(forKey: PrefKey.sheetsSpreadsheetID)?.isEmpty == false { return }
        let created = try await GoogleSheetsAuth.createSpreadsheet()
        UserDefaults.standard.set(created.id, forKey: PrefKey.sheetsSpreadsheetID)
        UserDefaults.standard.set(created.url.absoluteString, forKey: PrefKey.sheetsSpreadsheetURL)
        spreadsheetURL = created.url
    }

    private func load() {
        guard let data = try? Data(contentsOf: queueURL),
              let stored = try? JSONDecoder().decode(QueueFile.self, from: data) else { return }
        queue = stored.pending
        syncedIDs = Set(stored.syncedIDs)
    }

    private func save() {
        let payload = QueueFile(pending: queue, syncedIDs: Array(syncedIDs))
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: queueURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: queueURL.path)
    }

    private struct QueueFile: Codable {
        var pending: [DictationHistory.Entry]
        var syncedIDs: [String]
    }
}

enum GoogleSheetsAuth {
    enum AuthError: LocalizedError {
        case missingClient
        case cancelled
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .missingClient: return "Google連携の準備がまだです。"
            case .cancelled: return "Google認証がキャンセルされました。"
            case .failed(let message): return message
            }
        }
    }

    static var hasRefreshToken: Bool {
        !(Keychain.get(account: "google-sheets-refresh") ?? "").isEmpty
    }

    static var clientID: String {
        (Bundle.main.object(forInfoDictionaryKey: "VTypeGoogleClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static var clientSecret: String {
        (Bundle.main.object(forInfoDictionaryKey: "VTypeGoogleClientSecret") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @MainActor
    static func connect() async throws {
        guard !clientID.isEmpty else { throw AuthError.missingClient }
        let verifier = randomURLSafe(64)
        let challenge = sha256URLSafe(verifier)
        let server = try SheetsLoopbackServer()
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(server.port)/sheets-auth"
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        let callback = try await present(url: components.url!, server: server)
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw AuthError.failed("Googleから認証コードを受け取れませんでした。")
        }
        try await exchange(code: code, verifier: verifier, redirect: redirect)
    }

    static func disconnect() {
        Keychain.set("", account: "google-sheets-refresh")
        Keychain.set("", account: "google-sheets-access")
        UserDefaults.standard.removeObject(forKey: PrefKey.sheetsSpreadsheetID)
        UserDefaults.standard.removeObject(forKey: PrefKey.sheetsSpreadsheetURL)
        UserDefaults.standard.removeObject(forKey: PrefKey.sheetsLastSyncAt)
    }

    static func createSpreadsheet() async throws -> (id: String, url: URL) {
        let token = try await accessToken()
        var request = URLRequest(url: URL(string: "https://sheets.googleapis.com/v4/spreadsheets")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "properties": ["title": "VType 履歴"],
            "sheets": [["properties": ["title": "履歴"]]],
        ])
        let json = try await send(request)
        guard let id = json["spreadsheetId"] as? String else {
            throw AuthError.failed("スプレッドシートを作成できませんでした。")
        }
        try await writeHeader(id: id, token: token)
        let url = URL(string: "https://docs.google.com/spreadsheets/d/\(id)")!
        return (id, url)
    }

    static func existingIDs() async throws -> Set<String> {
        guard let id = UserDefaults.standard.string(forKey: PrefKey.sheetsSpreadsheetID), !id.isEmpty else { return [] }
        let token = try await accessToken()
        let encoded = "履歴!A:A".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "履歴!A:A"
        var request = URLRequest(url: URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(id)/values/\(encoded)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let json = try await send(request)
        let values = json["values"] as? [[String]] ?? []
        return Set(values.compactMap(\.first).filter { $0 != "id" })
    }

    static func append(_ entries: [DictationHistory.Entry]) async throws {
        guard let id = UserDefaults.standard.string(forKey: PrefKey.sheetsSpreadsheetID), !id.isEmpty else {
            throw AuthError.failed("スプレッドシートがありません。")
        }
        let token = try await accessToken()
        var components = URLComponents(string: "https://sheets.googleapis.com/v4/spreadsheets/\(id)/values/履歴!A1:append")!
        components.queryItems = [
            URLQueryItem(name: "valueInputOption", value: "RAW"),
            URLQueryItem(name: "insertDataOption", value: "INSERT_ROWS"),
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "values": entries.map(SheetsSafeText.row(for:)),
        ])
        _ = try await send(request)
    }

    private static func writeHeader(id: String, token: String) async throws {
        var components = URLComponents(string: "https://sheets.googleapis.com/v4/spreadsheets/\(id)/values/履歴!A1:G1")!
        components.queryItems = [URLQueryItem(name: "valueInputOption", value: "RAW")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "values": [["id", "日時", "認識原文", "整形後", "貼り付け文", "録音秒", "処理状態"]],
        ])
        _ = try await send(request)
    }

    private static func accessToken() async throws -> String {
        if let cached = Keychain.get(account: "google-sheets-access"), !cached.isEmpty,
           let expiry = UserDefaults.standard.object(forKey: "googleSheetsAccessExpiry") as? Date,
           expiry > Date().addingTimeInterval(60) {
            return cached
        }
        guard let refresh = Keychain.get(account: "google-sheets-refresh"), !refresh.isEmpty else {
            throw AuthError.failed("Googleアカウントが未接続です。")
        }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var fields = [
            "client_id": clientID,
            "refresh_token": refresh,
            "grant_type": "refresh_token",
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        request.httpBody = Data(formBody(fields).utf8)
        let json: [String: Any]
        do {
            json = try await send(request)
        } catch {
            disconnect()
            throw AuthError.failed("Googleの接続期限が切れたか、解除されています。もう一度接続してください。")
        }
        guard let access = json["access_token"] as? String else {
            throw AuthError.failed("Googleの利用券を更新できませんでした。")
        }
        Keychain.set(access, account: "google-sheets-access")
        let expires = Date().addingTimeInterval(TimeInterval(json["expires_in"] as? Int ?? 3500))
        UserDefaults.standard.set(expires, forKey: "googleSheetsAccessExpiry")
        return access
    }

    private static func exchange(code: String, verifier: String, redirect: String) async throws {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var fields = [
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirect,
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        request.httpBody = Data(formBody(fields).utf8)
        let json = try await send(request)
        guard let refresh = json["refresh_token"] as? String, let access = json["access_token"] as? String else {
            throw AuthError.failed("Googleの更新用トークンを受け取れませんでした。")
        }
        Keychain.set(refresh, account: "google-sheets-refresh")
        Keychain.set(access, account: "google-sheets-access")
        let expires = Date().addingTimeInterval(TimeInterval(json["expires_in"] as? Int ?? 3500))
        UserDefaults.standard.set(expires, forKey: "googleSheetsAccessExpiry")
    }

    private static func send(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status) else {
            let detail = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "Googleへの保存に失敗しました。"
            throw AuthError.failed(detail)
        }
        return json
    }

    private static func formBody(_ fields: [String: String]) -> String {
        fields.map { key, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
    }

    @MainActor
    private static func present(url: URL, server: SheetsLoopbackServer) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var finished = false
            server.onCallback = { callback in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: callback)
            }
            if !NSWorkspace.shared.open(url) {
                finished = true
                continuation.resume(throwing: AuthError.failed("Googleの認証画面を開けませんでした。"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
                guard !finished else { return }
                finished = true
                continuation.resume(throwing: AuthError.cancelled)
            }
        }
    }

    private static func randomURLSafe(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sha256URLSafe(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class SheetsLoopbackServer: @unchecked Sendable {
    let port: UInt16
    var onCallback: ((URL) -> Void)?
    private let fd: Int32
    private var running = true

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GoogleSheetsAuth.AuthError.failed("認証用の受信ポートを開けませんでした。") }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw GoogleSheetsAuth.AuthError.failed("認証用の受信ポートを開けませんでした。")
        }
        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        getsockname(fd, withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 }
        }, &length)
        let assignedPort = UInt16(bigEndian: assigned.sin_port)
        guard assignedPort != 0 else {
            close(fd)
            throw GoogleSheetsAuth.AuthError.failed("認証用の受信ポートを開けませんでした。")
        }
        self.fd = fd
        self.port = assignedPort
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        close(fd)
    }

    private func acceptLoop() {
        while running {
            let client = accept(fd, nil, nil)
            if client < 0 { break }
            handle(client)
        }
    }

    private func handle(_ client: Int32) {
        defer { close(client) }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = recv(client, &buffer, buffer.count, 0)
        guard count > 0, let request = String(bytes: buffer.prefix(count), encoding: .utf8) else { return }
        let first = request.split(separator: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let path = String(parts[1])
        let body = "認証を受け付けました。この画面を閉じて VType に戻ってください。"
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        _ = response.withCString { send(client, $0, strlen($0), 0) }
        if let url = URL(string: "http://127.0.0.1\(path)") {
            onCallback?(url)
        }
    }
}
