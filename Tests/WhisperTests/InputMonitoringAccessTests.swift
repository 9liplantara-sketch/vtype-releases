import XCTest
import IOKit.hid
@testable import Whisper

final class InputMonitoringAccessTests: XCTestCase {
    func testGrantedWhenPreflightSucceeds() {
        XCTAssertEqual(
            InputMonitoringAccess.status(preflightGranted: true, hidAccess: kIOHIDAccessTypeDenied),
            .granted
        )
    }

    func testGrantedWhenHIDReportsGranted() {
        XCTAssertEqual(
            InputMonitoringAccess.status(preflightGranted: false, hidAccess: kIOHIDAccessTypeGranted),
            .granted
        )
    }

    func testDeniedWhenHIDReportsDenied() {
        XCTAssertEqual(
            InputMonitoringAccess.status(preflightGranted: false, hidAccess: kIOHIDAccessTypeDenied),
            .denied
        )
    }

    func testUnknownWhenNeitherGrantNorDenialIsKnown() {
        XCTAssertEqual(
            InputMonitoringAccess.status(preflightGranted: false, hidAccess: kIOHIDAccessTypeUnknown),
            .unknown
        )
    }

    func testSettingsURLsPreferModernPrivacyPane() {
        XCTAssertEqual(
            InputMonitoringAccess.settingsURLs.first,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent"
        )
        XCTAssertTrue(
            InputMonitoringAccess.settingsURLs.contains(
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
            )
        )
    }
}
