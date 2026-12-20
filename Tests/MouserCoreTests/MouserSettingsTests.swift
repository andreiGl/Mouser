import XCTest
@testable import MouserCore

final class MouserSettingsTests: XCTestCase {
    func testInitialStateKeepsActivityAndOwnedServicesDisabled() {
        let state = EngineState()

        XCTAssertEqual(state.settings, .initial)
        XCTAssertFalse(state.settings.isEnabled)
        XCTAssertNil(state.settings.nativeIdleThreshold)
        XCTAssertNil(state.settings.dailySlackPause)
        XCTAssertFalse(state.settings.slackOffWeekends)
        XCTAssertNil(state.settings.vpnHost)
        XCTAssertNil(state.activityPauseReason)
        XCTAssertTrue(state.activityPauseReasons.isEmpty)
        XCTAssertNil(state.activityTimerOwnerID)
        XCTAssertNil(state.activityTimerGeneration)
        XCTAssertNil(state.activityTimerOperationID)
        XCTAssertEqual(state.nativeGeneration, 0)
        XCTAssertEqual(state.sleepGeneration, 0)
        XCTAssertEqual(state.vpnGeneration, 0)
        XCTAssertNil(state.nativeActionError)
        XCTAssertNil(state.sleepPreventionError)
        XCTAssertNil(state.vpnError)
        XCTAssertNil(state.persistenceError)
        XCTAssertNil(state.lastNativeActionResult)
        XCTAssertFalse(state.sleepPreventionActive)
        XCTAssertFalse(state.vpnActive)
    }

    func testIdleThresholdMustBePositiveAndFinite() throws {
        for invalidValue in [0, -1, Double.nan, Double.infinity] {
            XCTAssertThrowsError(
                try MouserSettings(isEnabled: true, nativeIdleThreshold: invalidValue)
            ) { error in
                XCTAssertEqual(error as? SettingsValidationError, .nonPositiveIdleThreshold)
            }
        }

        let settings = try MouserSettings(isEnabled: true, nativeIdleThreshold: 30)
        XCTAssertEqual(settings.nativeIdleThreshold, 30)
    }
}
