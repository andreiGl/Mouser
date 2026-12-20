import XCTest
@testable import MouserCore

final class EngineShutdownTests: XCTestCase {
    @MainActor
    private func assertCleanupError(
        _ harness: EngineHarness<SpySettingsStore>,
        contains text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .userActivityReleaseFailed(let message)? = harness.engine.state.userActivityCleanupError else {
            return XCTFail("Expected a user-activity release error", file: file, line: line)
        }
        XCTAssertTrue(message.contains(text), message, file: file, line: line)
    }

    @MainActor
    func testManualDisableReleasesUserActivityAndStopsOwnedServices() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)

        harness.engine.setEnabled(false)

        XCTAssertEqual(harness.native.userActivityStopCount, 1)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertNil(harness.engine.state.userActivityCleanupError)
    }

    @MainActor
    func testSlackPauseDoesNotReleaseUserActivityOrStopIndependentServices() throws {
        let harness = EngineHarness(now: testDate("2026-12-18T23:00:00Z"))
        let pause = try testPause("22:00", "02:00")
        harness.engine.apply(settings: try testSettings(dailyPause: pause, host: "vpn.internal.example"))

        harness.scheduler.advance(by: 60)

        XCTAssertEqual(harness.native.userActivityStopCount, 0)
        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.stopTokens, [])
        XCTAssertTrue(harness.engine.state.vpnActive)
    }

    @MainActor
    func testFailedDisableReleaseExposesCleanupErrorWithoutRestartingWork() throws {
        let harness = EngineHarness()
        harness.native.userActivityStopResults = [.failure(TestEffectError("release failed"))]
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let declarationCount = harness.native.declarationCount
        let postCount = harness.native.postCount

        harness.engine.setEnabled(false)
        harness.engine.reconcile()

        assertCleanupError(harness, contains: "release failed")
        XCTAssertFalse(harness.engine.state.settings.isEnabled)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.native.declarationCount, declarationCount)
        XCTAssertEqual(harness.native.postCount, postCount)
        XCTAssertEqual(harness.native.userActivityStopCount, 1)
    }

    @MainActor
    func testLaterDisableAfterReenableRetriesFailedReleaseAndClearsError() {
        let harness = EngineHarness()
        harness.native.userActivityStopResults = [.failure(TestEffectError("first release failed"))]
        harness.engine.setEnabled(true)
        harness.engine.setEnabled(false)
        assertCleanupError(harness, contains: "first release failed")

        harness.engine.setEnabled(true)
        harness.engine.setEnabled(false)

        XCTAssertEqual(harness.native.userActivityStopCount, 2)
        XCTAssertNil(harness.engine.state.userActivityCleanupError)
        XCTAssertFalse(harness.engine.state.settings.isEnabled)
    }

    @MainActor
    func testShutdownPreservesEnabledIntentAndDoesNotSaveSettings() throws {
        let harness = EngineHarness()
        let settings = try testSettings(host: "vpn.internal.example")
        harness.engine.apply(settings: settings)
        let saveCount = harness.store.savedSettings.count

        harness.engine.shutdown()

        XCTAssertTrue(harness.engine.state.isShutdown)
        XCTAssertEqual(harness.engine.state.settings, settings)
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.store.savedSettings.count, saveCount)
        XCTAssertNil(harness.engine.state.persistenceError)
    }

    @MainActor
    func testShutdownStopsTimersProcessesAndUserActivityExactlyOnce() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)

        harness.engine.shutdown()

        XCTAssertEqual(harness.native.userActivityStopCount, 1)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertFalse(harness.engine.state.vpnActive)
    }

    @MainActor
    func testRepeatedShutdownAfterSuccessfulCleanupIsInert() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        harness.engine.shutdown()
        let state = harness.engine.state

        harness.engine.shutdown()

        XCTAssertEqual(harness.engine.state, state)
        XCTAssertEqual(harness.native.userActivityStopCount, 1)
        XCTAssertEqual(harness.sleep.stopTokens.count, 1)
        XCTAssertEqual(harness.vpn.stopTokens.count, 1)
    }

    @MainActor
    func testRepeatedShutdownRetriesOnlyFailedAssertionRelease() throws {
        let harness = EngineHarness()
        harness.native.userActivityStopResults = [.failure(TestEffectError("retry this release"))]
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let declarationCount = harness.native.declarationCount
        let postCount = harness.native.postCount
        harness.engine.shutdown()
        assertCleanupError(harness, contains: "retry this release")

        harness.engine.shutdown()

        XCTAssertEqual(harness.native.userActivityStopCount, 2)
        XCTAssertNil(harness.engine.state.userActivityCleanupError)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.native.declarationCount, declarationCount)
        XCTAssertEqual(harness.native.postCount, postCount)

        harness.engine.shutdown()

        XCTAssertEqual(harness.native.userActivityStopCount, 2)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertEqual(harness.native.declarationCount, declarationCount)
        XCTAssertEqual(harness.native.postCount, postCount)
    }

    @MainActor
    func testShutdownPreventsLaterRestoreEnableSettingsTimerCompletionAndWakeEffects() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let timer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: timer))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        harness.engine.shutdown()
        let stoppedState = harness.engine.state

        harness.engine.restore()
        harness.engine.setEnabled(false)
        harness.engine.setEnabled(true)
        harness.engine.apply(settings: try testSettings(host: "192.0.2.1"))
        timerCallback(timer)
        try harness.completeSleep(sleepToken)
        try harness.completeVPN(vpnToken)
        harness.engine.wake()
        harness.scheduler.advance(by: 90)

        XCTAssertEqual(harness.engine.state, stoppedState)
        XCTAssertEqual(harness.native.userActivityStopCount, 1)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertEqual(harness.store.savedSettings.count, 1)
    }

    @MainActor
    func testMixedShutdownFailureRetainsVisibleErrorAndLeavesSavedIntentUnchanged() throws {
        let harness = EngineHarness()
        let settings = try testSettings(host: "vpn.internal.example")
        harness.engine.apply(settings: settings)
        harness.native.userActivityStopResults = [.failure(TestEffectError("mixed release failure"))]
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let declarationCount = harness.native.declarationCount
        let postCount = harness.native.postCount
        let saveCount = harness.store.savedSettings.count

        harness.engine.shutdown()
        harness.engine.reconcile()
        harness.scheduler.advance(by: 60)

        assertCleanupError(harness, contains: "mixed release failure")
        XCTAssertTrue(harness.engine.state.isShutdown)
        XCTAssertEqual(harness.engine.state.settings, settings)
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.store.savedSettings.count, saveCount)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.native.declarationCount, declarationCount)
        XCTAssertEqual(harness.native.postCount, postCount)
    }

    @MainActor
    func testSleepAndVPNContinueDuringSlackPauseBeforeShutdown() throws {
        let harness = EngineHarness(now: testDate("2026-12-19T12:00:00Z"))
        harness.engine.apply(settings: try testSettings(weekends: true, host: "vpn.internal.example"))
        harness.scheduler.advance(by: 30)
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)

        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.vpn.stopTokens, [])
        XCTAssertEqual(harness.native.userActivityStopCount, 0)

        harness.engine.shutdown()

        XCTAssertEqual(harness.native.userActivityStopCount, 1)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
    }

    @MainActor
    func testStaleCompletionAfterShutdownCannotChangeStateOrStartWork() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        harness.engine.shutdown()
        let stoppedState = harness.engine.state

        try harness.completeSleep(sleepToken, exitStatus: nil, failureReason: "late failure")
        try harness.completeVPN(vpnToken, exitStatus: 1, failureReason: "late failure")

        XCTAssertEqual(harness.engine.state, stoppedState)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
    }
}
