import XCTest
@testable import MouserCore

final class VPNHostValidationTests: XCTestCase {
    func testVPNHostValidationAcceptsIPHostnameAndIPv6() throws {
        for host in ["192.0.2.1", "vpn.internal.example", "2001:db8::1"] {
            let settings = try MouserSettings(isEnabled: true, vpnHost: host)
            XCTAssertEqual(settings.vpnHost, host)
        }
    }

    func testVPNHostValidationRejectsUnsafeInputs() {
        let invalidHosts = [
            "", " ", "two hosts", "vpn.internal\tbad", "-f",
            "https://vpn.internal.example", "vpn.internal.example/path",
            "vpn.internal.example:80", "192.0.2.1:80", "vpn.internal.example:domain",
            "[2001:db8::1]:80",
            "vpn\u{0}internal", "vpn\u{7}internal"
        ]

        for host in invalidHosts {
            XCTAssertThrowsError(
                try MouserSettings(isEnabled: true, vpnHost: host),
                "Accepted invalid host: \(host.debugDescription)"
            ) { error in
                XCTAssertEqual(error as? SettingsValidationError, .invalidVPNHost)
            }
        }
    }
}
