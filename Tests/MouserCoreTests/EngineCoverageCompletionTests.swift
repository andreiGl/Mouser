import XCTest
@testable import MouserCore

final class EngineCoverageCompletionTests: XCTestCase {
    @MainActor
    func testConsumedVPNWaitCallbackIsInertWhenReplayedAfterNextAttemptStarts() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let firstAttempt = try XCTUnwrap(harness.vpn.startTokens.first)
        try harness.completeVPN(firstAttempt)
        let waitToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        let waitCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: waitToken))

        harness.scheduler.advance(by: 60)

        let nextAttempt = try XCTUnwrap(harness.vpn.startTokens.last)
        XCTAssertEqual(harness.vpn.startTokens, [firstAttempt, nextAttempt])
        XCTAssertEqual(nextAttempt.generation, firstAttempt.generation)
        XCTAssertNotEqual(nextAttempt.operationID, firstAttempt.operationID)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        let stateBeforeReplay = harness.engine.state
        let permissionReadsBeforeReplay = harness.native.permissionReadCount
        let lockReadsBeforeReplay = harness.native.lockReadCount
        let idleReadsBeforeReplay = harness.native.idleReadCount
        let declarationsBeforeReplay = harness.native.declarationCount
        let postsBeforeReplay = harness.native.postCount
        let sleepStartsBeforeReplay = harness.sleep.startTokens
        let vpnStartsBeforeReplay = harness.vpn.startTokens
        let nativeTimerBeforeReplay = harness.scheduler.pendingToken(for: .nativeActivity)
        let nativeFireDateBeforeReplay = harness.scheduler.pendingFireDate(for: .nativeActivity)

        waitCallback(waitToken)

        XCTAssertEqual(harness.engine.state, stateBeforeReplay)
        XCTAssertEqual(harness.native.permissionReadCount, permissionReadsBeforeReplay)
        XCTAssertEqual(harness.native.lockReadCount, lockReadsBeforeReplay)
        XCTAssertEqual(harness.native.idleReadCount, idleReadsBeforeReplay)
        XCTAssertEqual(harness.native.declarationCount, declarationsBeforeReplay)
        XCTAssertEqual(harness.native.postCount, postsBeforeReplay)
        XCTAssertEqual(harness.sleep.startTokens, sleepStartsBeforeReplay)
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.startTokens, vpnStartsBeforeReplay)
        XCTAssertEqual(harness.vpn.stopTokens, [])
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), nativeTimerBeforeReplay)
        XCTAssertEqual(harness.scheduler.pendingFireDate(for: .nativeActivity), nativeFireDateBeforeReplay)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)

        try harness.completeVPN(nextAttempt)
        XCTAssertEqual(harness.engine.state.lastVPNCompletion?.token, nextAttempt)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
    }

    @MainActor
    func testConsumedSleepCompletionIsInertWhenReplayed() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        try harness.completeSleep(sleepToken, exitStatus: 0, failureReason: "sleep completed")

        let stateBeforeReplay = harness.engine.state
        let declarationsBeforeReplay = harness.native.declarationCount
        let postsBeforeReplay = harness.native.postCount
        let sleepStartsBeforeReplay = harness.sleep.startTokens
        let vpnStartsBeforeReplay = harness.vpn.startTokens
        let nativeTimerBeforeReplay = harness.scheduler.pendingToken(for: .nativeActivity)
        let nativeFireDateBeforeReplay = harness.scheduler.pendingFireDate(for: .nativeActivity)
        let nativeTimerCountBeforeReplay = harness.scheduler.pendingCount(for: .nativeActivity)
        let vpnTimerCountBeforeReplay = harness.scheduler.pendingCount(for: .vpn)
        XCTAssertFalse(stateBeforeReplay.sleepPreventionActive)
        XCTAssertEqual(
            stateBeforeReplay.sleepPreventionError,
            .exited(status: 0, reason: "sleep completed")
        )

        try harness.completeSleep(sleepToken, exitStatus: 0, failureReason: "sleep completed")

        XCTAssertEqual(harness.engine.state, stateBeforeReplay)
        XCTAssertEqual(harness.native.declarationCount, declarationsBeforeReplay)
        XCTAssertEqual(harness.native.postCount, postsBeforeReplay)
        XCTAssertEqual(harness.sleep.startTokens, sleepStartsBeforeReplay)
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.startTokens, vpnStartsBeforeReplay)
        XCTAssertEqual(harness.vpn.stopTokens, [])
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), nativeTimerBeforeReplay)
        XCTAssertEqual(harness.scheduler.pendingFireDate(for: .nativeActivity), nativeFireDateBeforeReplay)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), nativeTimerCountBeforeReplay)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), vpnTimerCountBeforeReplay)

        harness.engine.reconcile()
        XCTAssertEqual(harness.sleep.startTokens, sleepStartsBeforeReplay)
        harness.scheduler.advance(by: 30)
        XCTAssertEqual(harness.sleep.startTokens.count, sleepStartsBeforeReplay.count + 1)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
    }

    @MainActor
    func testPermissionDeniedRecoversOnNextValidEvaluation() throws {
        let harness = EngineHarness()
        harness.native.permissionResult = false

        harness.engine.setEnabled(true)

        let failedTimer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        XCTAssertEqual(harness.engine.state.nativeActionError, .permissionDenied)
        XCTAssertTrue(harness.engine.state.activityPauseReasons.contains(.permissionDenied))
        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.native.lockReadCount, 0)
        guard case .suppressed? = harness.engine.state.lastNativeActionResult else {
            return XCTFail("Expected permission denial to suppress native activity")
        }

        harness.native.permissionResult = true
        harness.scheduler.advance(by: 30)

        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [])
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, .posted(at: harness.scheduler.now))
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.native.permissionReadCount, 2)
        XCTAssertEqual(harness.native.lockReadCount, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertNotEqual(harness.scheduler.pendingToken(for: .nativeActivity), failedTimer)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .nativeActivity),
            harness.scheduler.now.addingTimeInterval(30)
        )
    }

    @MainActor
    func testInvalidIdleReadingRecoversOnNextValidEvaluation() throws {
        let harness = EngineHarness()
        harness.native.idleReading = .value(-1)

        harness.engine.apply(settings: try testSettings(idleThreshold: 30))

        let failedTimer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        XCTAssertEqual(
            harness.engine.state.nativeActionError,
            .idleUnavailable("Idle time must be a non-negative finite value")
        )
        XCTAssertEqual(harness.native.idleReadCount, 1)
        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        guard case .suppressed? = harness.engine.state.lastNativeActionResult else {
            return XCTFail("Expected an invalid idle reading to suppress native activity")
        }

        harness.native.idleReading = .value(30)
        harness.scheduler.advance(by: 30)

        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [])
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, .posted(at: harness.scheduler.now))
        XCTAssertEqual(harness.native.idleReadCount, 2)
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertNotEqual(harness.scheduler.pendingToken(for: .nativeActivity), failedTimer)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .nativeActivity),
            harness.scheduler.now.addingTimeInterval(30)
        )
    }

    @MainActor
    func testNativeEffectFailureRecoversOnNextValidEvaluation() throws {
        let harness = EngineHarness()
        harness.native.postError = TestEffectError("post failed")

        harness.engine.setEnabled(true)

        let failedTimer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        guard case .nativeFailure(let message)? = harness.engine.state.nativeActionError else {
            return XCTFail("Expected a native posting failure")
        }
        XCTAssertTrue(message.contains("post failed"))
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        guard case .suppressed? = harness.engine.state.lastNativeActionResult else {
            return XCTFail("Expected a native posting failure to suppress the result")
        }

        harness.native.postError = nil
        harness.scheduler.advance(by: 30)

        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [])
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, .posted(at: harness.scheduler.now))
        XCTAssertEqual(harness.native.declarationCount, 2)
        XCTAssertEqual(harness.native.postCount, 2)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertNotEqual(harness.scheduler.pendingToken(for: .nativeActivity), failedTimer)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .nativeActivity),
            harness.scheduler.now.addingTimeInterval(30)
        )
    }
}
