import XCTest
import MouserCore
@testable import MouserPlatform

final class ProcessContractsTests: XCTestCase {
    func testCaffeinateRequestFollowsTheAppWithoutStartingAProcess() {
        let request = ProcessRequest.caffeinate(appProcessID: 1234)

        XCTAssertEqual(request.executablePath, "/usr/bin/caffeinate")
        XCTAssertEqual(request.arguments, ["-dims", "-w", "1234"])
        XCTAssertNil(request.timeout)
        XCTAssertEqual(request.terminationTimeout, 5)
    }

    func testVPNPingRequestUsesExactArgumentsAndBoundedWait() throws {
        let request = try ProcessRequest.vpnPing(host: "vpn.internal")

        XCTAssertEqual(request.executablePath, "/sbin/ping")
        XCTAssertEqual(request.arguments, ["-c", "1", "-t", "3", "vpn.internal"])
        XCTAssertEqual(request.timeout, 5)
        XCTAssertEqual(request.terminationTimeout, 5)
    }

    func testVPNPingRejectsBlankShellLikeAndOptionLikeHosts() {
        let invalidHosts = ["", "two hosts", "-f", "https://vpn.internal", "vpn.internal/path"]

        for host in invalidHosts {
            XCTAssertThrowsError(try ProcessRequest.vpnPing(host: host)) { error in
                XCTAssertEqual(error as? ProcessRequestError, .invalidVPNHost)
            }
        }
    }

    func testVPNRequestReusesCoreControlCharacterAndWhitespaceValidation() {
        let invalidHosts = ["vpn\u{0}internal", "vpn\u{7}internal", "vpn.internal\tbad", "two hosts"]

        for host in invalidHosts {
            XCTAssertFalse(VPNHostValidator.isValid(host))
            XCTAssertThrowsError(try ProcessRequest.vpnPing(host: host)) { error in
                XCTAssertEqual(error as? ProcessRequestError, .invalidVPNHost)
            }
        }
    }

    func testVPNRequestAcceptsTheSameIPHostnameAndIPv6FormsAsCore() throws {
        for host in ["192.0.2.1", "vpn.internal.example", "2001:db8::1"] {
            XCTAssertTrue(VPNHostValidator.isValid(host))
            XCTAssertEqual(try ProcessRequest.vpnPing(host: host).arguments.last, host)
        }
    }

    func testVPNRequestSelectsTheToolThatSupportsTheAddressFamily() throws {
        for host in ["192.0.2.1", "vpn.internal.example"] {
            XCTAssertEqual(try ProcessRequest.vpnPing(host: host).executablePath, "/sbin/ping")
        }
        for host in ["2001:db8::1", "[2001:db8::1]"] {
            let request = try ProcessRequest.vpnPing(host: host)
            XCTAssertEqual(request.executablePath, "/sbin/ping6")
            XCTAssertEqual(request.arguments, ["-c", "1", "2001:db8::1"])
            XCTAssertEqual(request.timeout, 5)
        }
    }

    func testCaffeinateAndPingUseFiveSecondCleanupRequests() throws {
        XCTAssertEqual(ProcessRequest.caffeinate(appProcessID: 1234).terminationTimeout, 5)
        XCTAssertEqual(try ProcessRequest.vpnPing(host: "vpn.internal").terminationTimeout, 5)
    }

    func testProcessRequestUsesExactExecutableArgumentsAndTimeouts() throws {
        let sleep = ProcessRequest.caffeinate(appProcessID: 4321)
        let vpn = try ProcessRequest.vpnPing(host: "192.0.2.1")

        XCTAssertEqual(sleep.executablePath, "/usr/bin/caffeinate")
        XCTAssertEqual(sleep.arguments, ["-dims", "-w", "4321"])
        XCTAssertNil(sleep.timeout)
        XCTAssertEqual(vpn.executablePath, "/sbin/ping")
        XCTAssertEqual(vpn.arguments, ["-c", "1", "-t", "3", "192.0.2.1"])
        XCTAssertEqual(vpn.timeout, 5)
    }
}
