import XCTest
@testable import MouserCore

final class EngineServiceTests: XCTestCase {
    @MainActor
    func testHostClearStopsOnlyVPN() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let nativeGeneration = harness.engine.state.nativeGeneration
        let sleepGeneration = harness.engine.state.sleepGeneration
        let timer = harness.scheduler.pendingToken(for: .nativeActivity)

        harness.engine.apply(settings: try testSettings())

        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.engine.state.nativeGeneration, nativeGeneration)
        XCTAssertEqual(harness.engine.state.sleepGeneration, sleepGeneration)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timer)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.sleep.stopTokens.count, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
    }

    @MainActor
    func testNativeFailurePreservesEnabledIntentAndIndependentServices() throws {
        let harness = EngineHarness()
        harness.native.postError = TestEffectError("post failed")

        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))

        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        guard case .nativeFailure(let message)? = harness.engine.state.nativeActionError else {
            return XCTFail("Expected a native failure")
        }
        XCTAssertTrue(message.contains("post failed"))
        guard case .suppressed? = harness.engine.state.lastNativeActionResult else {
            return XCTFail("Expected suppression after the failed native effect")
        }
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertTrue(harness.engine.state.vpnActive)
        XCTAssertNil(harness.engine.state.sleepPreventionError)
        XCTAssertNil(harness.engine.state.vpnError)
    }

    @MainActor
    func testSleepStartFailurePreservesIntentAndExposesOnlySleepError() {
        let harness = EngineHarness()
        harness.sleep.startError = TestEffectError("sleep start failed")

        harness.engine.setEnabled(true)

        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        guard case .startFailed(let message)? = harness.engine.state.sleepPreventionError else {
            return XCTFail("Expected a sleep start failure")
        }
        XCTAssertTrue(message.contains("sleep start failed"))
        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertNil(harness.engine.state.vpnError)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .sleepPrevention), 0)
    }

    @MainActor
    func testVPNStartFailureOwnsExactlyOneRetryWithoutSuccessfulAttempt() throws {
        let harness = EngineHarness()
        harness.vpn.startError = TestEffectError("VPN start failed")

        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))

        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertTrue(harness.engine.state.vpnActive)
        guard case .startFailed(let message)? = harness.engine.state.vpnError else {
            return XCTFail("Expected a VPN start failure")
        }
        XCTAssertTrue(message.contains("VPN start failed"))
        XCTAssertEqual(harness.vpn.startedHosts, ["vpn.internal.example"])
        XCTAssertNil(harness.engine.state.lastVPNCompletion)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .vpn),
            harness.scheduler.now.addingTimeInterval(60)
        )
        let startToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let retryToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertEqual(startToken.generation, retryToken.generation)
        XCTAssertNotEqual(startToken.operationID, retryToken.operationID)
        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertNil(harness.engine.state.sleepPreventionError)
    }

    @MainActor
    func testVPNSchedulesSixtySecondsAfterEachCompletionWithoutOverlap() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(harness.vpn.startTokens.first)

        harness.scheduler.advance(by: 30)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)

        try harness.completeVPN(first)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .vpn),
            harness.scheduler.now.addingTimeInterval(60)
        )
        harness.scheduler.advance(by: 59)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        harness.scheduler.advance(by: 1)

        let second = try XCTUnwrap(harness.vpn.startTokens.last)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(second.generation, first.generation)
        XCTAssertNotEqual(second.operationID, first.operationID)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        try harness.completeVPN(second)
        harness.scheduler.advance(by: 60)

        let third = try XCTUnwrap(harness.vpn.startTokens.last)
        XCTAssertEqual(harness.vpn.startTokens.count, 3)
        XCTAssertEqual(third.generation, first.generation)
        XCTAssertNotEqual(third.operationID, second.operationID)
        XCTAssertEqual(harness.engine.state.lastVPNCompletion?.token, second)
        XCTAssertTrue(harness.engine.state.vpnActive)
        XCTAssertNil(harness.engine.state.vpnError)
    }

    @MainActor
    func testDuplicateVPNCompletionCannotClearNextAttemptOrScheduleWait() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(harness.vpn.startTokens.first)
        try harness.completeVPN(first)
        harness.scheduler.advance(by: 60)
        let second = try XCTUnwrap(harness.vpn.startTokens.last)
        let previousResult = harness.engine.state.lastVPNCompletion
        XCTAssertEqual(first.generation, second.generation)
        XCTAssertNotEqual(first.operationID, second.operationID)

        try harness.completeVPN(first)

        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.engine.state.lastVPNCompletion, previousResult)
        XCTAssertTrue(harness.engine.state.vpnActive)
        harness.scheduler.advance(by: 60)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertTrue(harness.engine.state.vpnActive)
    }

    @MainActor
    func testVPNStartFailureAndExitNeverRestartImmediately() throws {
        let failedStart = EngineHarness()
        failedStart.vpn.startError = TestEffectError("start failed")
        failedStart.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        failedStart.vpn.startError = nil
        failedStart.engine.reconcile()
        XCTAssertEqual(failedStart.vpn.startTokens.count, 1)
        failedStart.scheduler.advance(by: 59)
        XCTAssertEqual(failedStart.vpn.startTokens.count, 1)
        failedStart.scheduler.advance(by: 1)
        XCTAssertEqual(failedStart.vpn.startTokens.count, 2)
        XCTAssertEqual(failedStart.scheduler.pendingCount(for: .vpn), 0)

        let exited = EngineHarness()
        exited.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(exited.vpn.startTokens.first)
        try exited.completeVPN(first, exitStatus: 1, failureReason: "ping failed")
        XCTAssertEqual(exited.vpn.startTokens.count, 1)
        XCTAssertEqual(exited.scheduler.pendingCount(for: .vpn), 1)
        guard case .exited(status: let status, reason: let reason)? = exited.engine.state.vpnError else {
            return XCTFail("Expected a VPN exit error")
        }
        XCTAssertEqual(status, 1)
        XCTAssertEqual(reason, "ping failed")
        exited.scheduler.advance(by: 60)
        XCTAssertEqual(exited.vpn.startTokens.count, 2)
        let second = try XCTUnwrap(exited.vpn.startTokens.last)
        try exited.completeVPN(second)
        XCTAssertEqual(exited.engine.state.lastVPNCompletion?.token, second)
        XCTAssertNil(exited.engine.state.lastVPNCompletion?.failureReason)
    }

    @MainActor
    func testSlackPauseEditDoesNotAlterVPNCadence() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(harness.vpn.startTokens.first)
        try harness.completeVPN(first)
        let wait = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        let fireDate = harness.scheduler.pendingFireDate(for: .vpn)

        let pause = try testPause("10:00", "13:00")
        harness.engine.apply(
            settings: try testSettings(dailyPause: pause, host: "vpn.internal.example")
        )

        XCTAssertEqual(harness.scheduler.pendingToken(for: .vpn), wait)
        XCTAssertEqual(harness.scheduler.pendingFireDate(for: .vpn), fireDate)
        XCTAssertEqual(harness.engine.state.vpnGeneration, first.generation)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        harness.scheduler.advance(by: 60)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(harness.native.postCount, 1)
    }

    @MainActor
    func testDisableClearsSleepErrorBeforeRetry() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings())
        try harness.completeSleep(try XCTUnwrap(harness.sleep.startTokens.first), exitStatus: 1)
        XCTAssertNotNil(harness.engine.state.sleepPreventionError)

        harness.engine.setEnabled(false)

        XCTAssertNil(harness.engine.state.sleepPreventionError)
    }

    @MainActor
    func testSleepFailureAndUnexpectedExitRetryOnlyAtNextActivityTick() throws {
        let pause = try testPause("10:00", "13:00")
        let harness = EngineHarness(now: testDate("2026-12-18T12:00:00Z"))
        harness.sleep.startError = TestEffectError("first start failed")
        harness.engine.apply(settings: try testSettings(dailyPause: pause))
        let first = try XCTUnwrap(harness.sleep.startTokens.first)
        harness.sleep.startError = nil

        harness.engine.reconcile()
        harness.engine.wake()
        harness.scheduler.advance(by: 29.9)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        harness.scheduler.advance(by: 0.1)

        let second = try XCTUnwrap(harness.sleep.startTokens.last)
        XCTAssertEqual(harness.sleep.startTokens.count, 2)
        XCTAssertNotEqual(second, first)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.native.postCount, 0)

        try harness.completeSleep(second, exitStatus: 0)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        guard case .exited? = harness.engine.state.sleepPreventionError else {
            return XCTFail("Expected an unexpected sleep exit")
        }
        harness.engine.reconcile()
        XCTAssertEqual(harness.sleep.startTokens.count, 2)
        harness.scheduler.advance(by: 29.9)
        XCTAssertEqual(harness.sleep.startTokens.count, 2)
        harness.scheduler.advance(by: 0.1)

        XCTAssertEqual(harness.sleep.startTokens.count, 3)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.native.postCount, 0)
    }

    @MainActor
    func testNativeAndPauseOnlyEditsPreserveCurrentVPNCompletion() throws {
        let harness = EngineHarness()
        let initial = try testSettings(host: "vpn.internal.example")
        harness.engine.apply(settings: initial)
        let first = try XCTUnwrap(harness.vpn.startTokens.first)
        let pause = try testPause("08:00", "09:00")

        harness.engine.apply(
            settings: try testSettings(
                idleThreshold: 30,
                dailyPause: pause,
                host: "vpn.internal.example"
            )
        )

        XCTAssertEqual(harness.vpn.startTokens, [first])
        XCTAssertEqual(harness.vpn.stopTokens.count, 0)
        XCTAssertEqual(harness.engine.state.vpnGeneration, first.generation)
        try harness.completeVPN(first)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
        let expectedWait = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertEqual(expectedWait.generation, first.generation)
        XCTAssertNotEqual(expectedWait.operationID, first.operationID)
        XCTAssertEqual(harness.engine.state.lastVPNCompletion?.token, first)

        harness.engine.apply(settings: try testSettings(host: "192.0.2.1"))
        let replacement = try XCTUnwrap(harness.vpn.startTokens.last)
        try harness.completeVPN(first)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)

        harness.engine.setEnabled(false)
        try harness.completeVPN(replacement)
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
    }
}
