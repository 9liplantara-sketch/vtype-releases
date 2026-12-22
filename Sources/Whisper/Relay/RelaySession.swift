import Foundation

/// Keeps the VType ticket from the lab site. After the first handoff,
/// later launches reuse the Keychain ticket and do not ask again.
@MainActor
final class RelaySession: ObservableObject {
    static let shared = RelaySession()

    @Published private(set) var email: String = UserDefaults.standard.string(forKey: "vtypeRelayEmail") ?? ""
    @Published private(set) var isAdmin = UserDefaults.standard.bool(forKey: "vtypeRelayAdmin")
    @Published private(set) var dictations = UserDefaults.standard.integer(forKey: "vtypeRelayDictations")
    @Published private(set) var audioSeconds = UserDefaults.standard.double(forKey: "vtypeRelayAudioSeconds")
    @Published private(set) var estimatedYen = UserDefaults.standard.integer(forKey: "vtypeRelayEstimatedYen")
    @Published private(set) var monthlyAudioSecondsLimit = UserDefaults.standard.double(forKey: "vtypeRelayAudioLimit")
    @Published var lastError: String?

    func refreshUsage() async {
        await refreshProfile()
    }

    var isLoggedIn: Bool { RelayClient.sessionToken != nil }

    func restoreIfNeeded() async {
        guard APIConnectionMode.current == .relay else { return }
        if RelayClient.sessionToken != nil {
            await refreshProfile()
        }
    }

    func signIn() async {
        lastError = nil
        do {
            let ticket = try await LabAuth.signIn()
            Keychain.set(ticket, account: RelayClient.sessionAccount)
            await refreshProfile()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func signOut() {
        Keychain.set("", account: RelayClient.sessionAccount)
        email = ""
        isAdmin = false
        dictations = 0
        audioSeconds = 0
        estimatedYen = 0
        monthlyAudioSecondsLimit = 0
        UserDefaults.standard.removeObject(forKey: "vtypeRelayEmail")
        UserDefaults.standard.removeObject(forKey: "vtypeRelayAdmin")
        UserDefaults.standard.removeObject(forKey: "vtypeRelayDictations")
        UserDefaults.standard.removeObject(forKey: "vtypeRelayAudioSeconds")
        UserDefaults.standard.removeObject(forKey: "vtypeRelayEstimatedYen")
        UserDefaults.standard.removeObject(forKey: "vtypeRelayAudioLimit")
    }

    private func refreshProfile() async {
        guard let token = RelayClient.sessionToken else { return }
        var parts = URLComponents(url: LabAuth.apiBase.appendingPathComponent("api/vtype"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "action", value: "me")]
        var request = URLRequest(url: parts.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return }
        if status == 401 || status == 403 {
            Keychain.set("", account: RelayClient.sessionAccount)
            email = ""
            isAdmin = false
            return
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            email = (json["email"] as? String) ?? email
            isAdmin = json["admin"] as? Bool ?? isAdmin
            UserDefaults.standard.set(email, forKey: "vtypeRelayEmail")
            UserDefaults.standard.set(isAdmin, forKey: "vtypeRelayAdmin")
            if let usage = json["usage"] as? [String: Any] {
                dictations = usage["dictations"] as? Int ?? dictations
                audioSeconds = usage["audioSeconds"] as? Double ?? Double(usage["audioSeconds"] as? Int ?? Int(audioSeconds))
                estimatedYen = usage["estimatedYen"] as? Int ?? estimatedYen
                monthlyAudioSecondsLimit = usage["monthlyAudioSecondsLimit"] as? Double
                    ?? Double(usage["monthlyAudioSecondsLimit"] as? Int ?? Int(monthlyAudioSecondsLimit))
                UserDefaults.standard.set(dictations, forKey: "vtypeRelayDictations")
                UserDefaults.standard.set(audioSeconds, forKey: "vtypeRelayAudioSeconds")
                UserDefaults.standard.set(estimatedYen, forKey: "vtypeRelayEstimatedYen")
                UserDefaults.standard.set(monthlyAudioSecondsLimit, forKey: "vtypeRelayAudioLimit")
            }
        }
    }
}
