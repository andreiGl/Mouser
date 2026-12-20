import XCTest
@testable import MouserCore

final class IdleGateTests: XCTestCase {
    func testIdleGatePermitsWhenIdleTimeEqualsThreshold() throws {
        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)
        var providerCallCount = 0

        let permitted = try IdleGate.permitsActivity(settings: settings) {
            providerCallCount += 1
            return .value(30)
        }

        XCTAssertTrue(permitted)
        XCTAssertEqual(providerCallCount, 1)
    }

    func testIdleGateSuppressesBelowThreshold() throws {
        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)
        var providerCallCount = 0

        let permitted = try IdleGate.permitsActivity(settings: settings) {
            providerCallCount += 1
            return .value(29.999)
        }

        XCTAssertFalse(permitted)
        XCTAssertEqual(providerCallCount, 1)
    }

    func testIdleGateWithoutThresholdDoesNotReadIdleTime() throws {
        var providerCallCount = 0

        let permitted = try IdleGate.permitsActivity(settings: .initial) {
            providerCallCount += 1
            return .value(0)
        }

        XCTAssertTrue(permitted)
        XCTAssertEqual(providerCallCount, 0)
    }

    func testIdleGateReportsMissingIdleTime() throws {
        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)
        let reading: NativeReading<TimeInterval>? = nil

        XCTAssertThrowsError(
            try IdleGate.permitsActivity(settings: settings) { reading }
        ) { error in
            XCTAssertEqual(
                error as? NativeActionError,
                .idleUnavailable("Idle time is unavailable")
            )
        }
    }

    func testIdleGateReportsUnavailableReason() throws {
        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)

        XCTAssertThrowsError(
            try IdleGate.permitsActivity(settings: settings) {
                .unavailable("Native idle query failed")
            }
        ) { error in
            XCTAssertEqual(
                error as? NativeActionError,
                .idleUnavailable("Native idle query failed")
            )
        }
    }

    func testIdleGateRejectsInvalidReadings() throws {
        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)

        for invalidValue in [-1, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertThrowsError(
                try IdleGate.permitsActivity(settings: settings) {
                    .value(invalidValue)
                }
            ) { error in
                XCTAssertEqual(
                    error as? NativeActionError,
                    .idleUnavailable("Idle time must be a non-negative finite value")
                )
            }
        }
    }
}
