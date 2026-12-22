import CoreGraphics
import Foundation
import IOKit.hid

/// Input Monitoring helpers shared by permission checks, setup, and tests.
/// Apple's documented listen-event APIs are `CGPreflightListenEventAccess`
/// and `CGRequestListenEventAccess`. `IOHIDCheckAccess` is kept so setup can
/// tell "not asked yet" from "already denied".
enum InputMonitoringAccess {
    enum Status: Equatable {
        case granted
        case denied
        case unknown
    }

    static let modernSettingsURL =
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent"
    static let legacySettingsURL =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"

    static var settingsURLs: [String] { [modernSettingsURL, legacySettingsURL] }

    static func status(
        preflightGranted: Bool,
        hidAccess: IOHIDAccessType
    ) -> Status {
        if preflightGranted || hidAccess == kIOHIDAccessTypeGranted {
            return .granted
        }
        if hidAccess == kIOHIDAccessTypeDenied {
            return .denied
        }
        return .unknown
    }

    static func currentStatus() -> Status {
        status(
            preflightGranted: CGPreflightListenEventAccess(),
            hidAccess: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        )
    }

    static func isGranted() -> Bool {
        currentStatus() == .granted
    }

    /// Shows the system prompt the first time. Later calls usually return
    /// immediately, so setup must open System Settings when this stays false.
    @discardableResult
    static func request() -> Bool {
        CGRequestListenEventAccess()
    }
}
