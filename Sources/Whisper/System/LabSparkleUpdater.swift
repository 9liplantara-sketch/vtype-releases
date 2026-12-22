import AppKit
import Combine
import Sparkle

/// Lab/dev Sparkle updater. Personal VType never starts this path.
/// Dictionary, history, pending recovery data, settings, and Keychain live
/// outside the app bundle, so replacing VType.app leaves them in place.
/// Sparkle verifies the EdDSA signature and the Developer ID code signature
/// before installing.
@MainActor
final class LabSparkleUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = LabSparkleUpdater()

    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?
    private var postponeInstall: (() -> Void)?
    private var busyTimer: Timer?

    var feedURL: String {
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func startIfNeeded() {
        guard AppPaths.isLab || AppPaths.isDev else { return }
        guard controller == nil else { return }
        guard !feedURL.isEmpty,
              let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !publicKey.isEmpty else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        controller.updater.automaticallyChecksForUpdates = true
        controller.updater.updateCheckInterval = 60 * 60
        self.controller = controller
        canCheck = true
    }

    func checkForUpdates() {
        startIfNeeded()
        controller?.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if Self.isBusy {
            throw NSError(
                domain: "VTypeUpdate",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "録音中または処理中のため、更新確認を後回しにします。"]
            )
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard Self.isBusy else { return false }
        postponeInstall = installHandler
        startBusyWatch()
        return true
    }

    private func startBusyWatch() {
        busyTimer?.invalidate()
        busyTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard !Self.isBusy, let install = self.postponeInstall else { return }
                self.postponeInstall = nil
                self.busyTimer?.invalidate()
                self.busyTimer = nil
                install()
            }
        }
    }

    private static var isBusy: Bool {
        guard let coordinator = AppDelegate.coordinator else { return false }
        return coordinator.state.isRecording || coordinator.state.isBusy
    }
}
