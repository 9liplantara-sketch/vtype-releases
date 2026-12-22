import AppKit
import CryptoKit
import Darwin
import Foundation

/// Hands the existing lab-site login to this Mac. The browser session JWT is
/// never copied into the app. A one-time PKCE code becomes a VType ticket.
enum LabAuth {
    struct Handoff {
        var verifier: String
        var challenge: String
        var redirect: String
    }

    enum AuthError: LocalizedError {
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: return "認証がキャンセルされました。"
            case .failed(let message): return message
            }
        }
    }

    static var apiBase: URL {
        let raw = (UserDefaults.standard.string(forKey: PrefKey.labAPIBaseURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: raw), !raw.isEmpty { return url }
        return URL(string: AppPaths.isDev ? "http://127.0.0.1:8790" : "https://ta-rabo-works.vercel.app")!
    }

    static var siteOrigin: URL {
        let raw = (UserDefaults.standard.string(forKey: PrefKey.labSiteOrigin) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: raw), !raw.isEmpty { return url }
        return URL(string: AppPaths.isDev ? "http://127.0.0.1:8888" : "https://works.ta-rabo.com")!
    }

    @MainActor
    static func signIn() async throws -> String {
        let verifier = randomURLSafe(64)
        let challenge = sha256URLSafe(verifier)
        let server = try LoopbackServer()
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(server.port)/vtype-auth"
        var components = URLComponents(url: siteOrigin.appendingPathComponent("vtype-connect.html"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "challenge", value: challenge),
            URLQueryItem(name: "redirect", value: redirect)
        ]
        let callback = try await present(url: components.url!, server: server)
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw AuthError.failed("研究室サイトから認証コードを受け取れませんでした。")
        }
        return try await exchange(code: code, verifier: verifier, redirect: redirect)
    }

    static func exchange(code: String, verifier: String, redirect: String) async throws -> String {
        var request = URLRequest(url: apiBase.appendingPathComponent("api/vtype"))
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "action", value: "exchange")]
        request.url = parts.url
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code,
            "verifier": verifier,
            "redirect_uri": redirect
        ])
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ticket = json["ticket"] as? String else {
            throw AuthError.failed("VType の利用券を受け取れませんでした。")
        }
        return ticket
    }

    @MainActor
    private static func present(url: URL, server: LoopbackServer) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var finished = false
            server.onCallback = { callback in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: callback)
            }
            if !NSWorkspace.shared.open(url) {
                finished = true
                continuation.resume(throwing: AuthError.failed("研究室サイトを開けませんでした。"))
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

private final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    var onCallback: ((URL) -> Void)?
    private let fd: Int32
    private var running = true

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LabAuth.AuthError.failed("認証用の受信ポートを開けませんでした。")
        }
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
            throw LabAuth.AuthError.failed("認証用の受信ポートを開けませんでした。")
        }
        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        let assignedPort = UInt16(bigEndian: assigned.sin_port)
        guard nameResult == 0, assignedPort != 0 else {
            close(fd)
            throw LabAuth.AuthError.failed("認証用の受信ポートを開けませんでした。")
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
