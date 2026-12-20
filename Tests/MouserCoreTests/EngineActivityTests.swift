import XCTest
@testable import MouserCore

final class EngineActivityTests: XCTestCase {
    @MainActor
    func testDefaultDisabledInitialStateMakesNoEffectCalls() {
        let harness = EngineHarness()

        XCTAssertFalse(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.native.permissionReadCount, 0)
        XCTAssertEqual(harness.native.lockReadCount, 0)
        XCTAssertEqual(harness.native.idleReadCount, 0)
        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 0)
        XCTAssertEqual(harness.vpn.startTokens.count, 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
    }

    @MainActor
    func testNativeEvaluationSequenceAdvancesForEachDeniedEvaluationOnly() {
        let harness = EngineHarness()
        harness.native.permissionResult = false
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, 0)

        harness.engine.setEnabled(true)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, 1)

        harness.engine.reconcile()
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, 1)

        harness.scheduler.advance(by: 30)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, 2)

        harness.scheduler.advance(by: 30)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, 3)
        XCTAssertEqual(harness.native.permissionReadCount, 3)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.engine.state.nativeActionError, .permissionDenied)
    }

    @MainActor
    func testEnablePerformsImmediateNativeActionAndSchedulesOneThirtySecondOwner() {
        let harness = EngineHarness()

        harness.engine.setEnabled(true)

        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .nativeActivity),
            harness.scheduler.now.addingTimeInterval(30)
        )
        let timer = harness.scheduler.pendingToken(for: .nativeActivity)
        XCTAssertEqual(timer?.ownerID, harness.engine.state.activityTimerOwnerID)
        XCTAssertEqual(timer?.generation, harness.engine.state.nativeGeneration)
        XCTAssertEqual(timer?.operationID, harness.engine.state.activityTimerOperationID)
    }

    @MainActor
    func testManualDisableCancelsActivityAndBothIndependentServices() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let activityTimer = harness.scheduler.pendingToken(for: .nativeActivity)
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        XCTAssertNotNil(activityTimer)

        harness.engine.setEnabled(false)
        let postCount = harness.native.postCount
        harness.scheduler.advance(by: 90)
        try harness.completeSleep(sleepToken)
        try harness.completeVPN(vpnToken)

        XCTAssertFalse(harness.engine.state.settings.isEnabled)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertNil(harness.engine.state.activityTimerOwnerID)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.native.postCount, postCount)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
    }

    @MainActor
    func testDailyAndWeekendPausesSuppressOnlyNativeActivity() throws {
        let pause = try testPause("22:00", "02:00")
        let scenarios = [
            (testDate("2026-12-18T23:00:00Z"), try testSettings(dailyPause: pause, host: "vpn.internal.example"),
             Set<ActivityPauseReason>([.dailySlackInterval])),
            (testDate("2026-12-19T12:00:00Z"), try testSettings(weekends: true, host: "vpn.internal.example"),
             Set<ActivityPauseReason>([.slackWeekend])),
            (testDate("2026-12-19T23:00:00Z"), try testSettings(dailyPause: pause, weekends: true, host: "vpn.internal.example"),
             Set<ActivityPauseReason>([.dailySlackInterval, .slackWeekend]))
        ]

        for (date, settings, expectedReasons) in scenarios {
            let harness = EngineHarness(now: date)
            harness.engine.apply(settings: settings)
            harness.scheduler.advance(by: 30)

            XCTAssertEqual(harness.engine.state.activityPauseReasons, expectedReasons)
            XCTAssertEqual(harness.native.declarationCount, 0)
            XCTAssertEqual(harness.native.postCount, 0)
            XCTAssertEqual(harness.sleep.startTokens.count, 1)
            XCTAssertTrue(harness.engine.state.sleepPreventionActive)
            XCTAssertEqual(harness.vpn.startedHosts, [settings.vpnHost!])
            XCTAssertTrue(harness.engine.state.vpnActive)
        }
    }

    @MainActor
    func testSettingsTransitionOutOfPausePerformsImmediateFirstActivity() throws {
        let pause = try testPause("22:00", "02:00")
        let harness = EngineHarness(now: testDate("2026-12-18T23:00:00Z"))
        harness.engine.apply(settings: try testSettings(dailyPause: pause, host: "vpn.internal.example"))
        let timer = harness.scheduler.pendingToken(for: .nativeActivity)
        let sleepStartCount = harness.sleep.startTokens.count
        let vpnStartCount = harness.vpn.startTokens.count

        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))

        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timer)
        XCTAssertEqual(harness.sleep.startTokens.count, sleepStartCount)
        XCTAssertEqual(harness.vpn.startTokens.count, vpnStartCount)
    }

    @MainActor
    func testRepeatedActivityTicksPerformOneActionPerTickWithoutDuplicateOwners() {
        let harness = EngineHarness()
        harness.engine.setEnabled(true)

        harness.scheduler.advance(by: 60)

        XCTAssertEqual(harness.native.declarationCount, 3)
        XCTAssertEqual(harness.native.postCount, 3)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(
            harness.scheduler.pendingFireDate(for: .nativeActivity),
            harness.scheduler.now.addingTimeInterval(30)
        )
    }

    @MainActor
    func testPreviousSameGenerationNativeTimerCallbackIsInertAfterSuccessor() throws {
        let harness = EngineHarness()
        harness.engine.setEnabled(true)
        let oldToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let oldCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: oldToken))

        harness.scheduler.advance(by: 30)
        let successor = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let result = harness.engine.state.lastNativeActionResult
        let reads = harness.native.permissionReadCount
        let declarations = harness.native.declarationCount
        let posts = harness.native.postCount
        XCTAssertEqual(oldToken.generation, successor.generation)
        XCTAssertNotEqual(oldToken.operationID, successor.operationID)

        oldCallback(oldToken)

        XCTAssertEqual(harness.native.permissionReadCount, reads)
        XCTAssertEqual(harness.native.declarationCount, declarations)
        XCTAssertEqual(harness.native.postCount, posts)
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, result)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), successor)
    }

    @MainActor
    func testCoordinatorIdleThresholdEqualityBelowThresholdAndAbsentRead() throws {
        let equality = EngineHarness()
        equality.native.idleReading = .value(30)
        equality.engine.apply(settings: try testSettings(idleThreshold: 30))
        XCTAssertEqual(equality.native.idleReadCount, 1)
        XCTAssertEqual(equality.native.postCount, 1)
        XCTAssertNil(equality.engine.state.nativeActionError)

        let below = EngineHarness()
        below.native.idleReading = .value(29.999)
        below.engine.apply(settings: try testSettings(idleThreshold: 30))
        XCTAssertEqual(below.native.idleReadCount, 1)
        XCTAssertEqual(below.native.postCount, 0)
        XCTAssertEqual(below.engine.state.activityPauseReasons, [.idleThresholdNotMet])

        let absent = EngineHarness()
        absent.native.idleReading = .unavailable("must not be read")
        absent.engine.setEnabled(true)
        XCTAssertEqual(absent.native.idleReadCount, 0)
        XCTAssertEqual(absent.native.postCount, 1)
        XCTAssertNil(absent.engine.state.nativeActionError)
    }

    @MainActor
    func testLoweringIdleThresholdReevaluatesWithoutAdvancingTimerOrReplacingServices() throws {
        let harness = EngineHarness()
        harness.native.idleReading = .value(30)
        harness.engine.apply(settings: try testSettings(idleThreshold: 60, host: "vpn.internal.example"))
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [.idleThresholdNotMet])
        let timer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)

        harness.engine.apply(settings: try testSettings(idleThreshold: 15, host: "vpn.internal.example"))

        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.idleThresholdNotMet))
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timer)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.stopTokens, [])
    }

    @MainActor
    func testRemovingIdleThresholdWhileIdlePausedPostsWithoutAnotherIdleRead() throws {
        let harness = EngineHarness()
        harness.native.idleReading = .value(30)
        harness.engine.apply(settings: try testSettings(idleThreshold: 60))
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [.idleThresholdNotMet])
        let idleReadCount = harness.native.idleReadCount
        XCTAssertEqual(idleReadCount, 1)

        harness.engine.apply(settings: try testSettings())

        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.idleThresholdNotMet))
        XCTAssertEqual(harness.native.idleReadCount, idleReadCount)
    }

    @MainActor
    func testLoweringIdleThresholdBetweenPermittedValuesDoesNotEvaluateAgain() throws {
        let harness = EngineHarness()
        harness.native.idleReading = .value(60)
        harness.engine.apply(settings: try testSettings(idleThreshold: 30))
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.idleThresholdNotMet))
        let postCount = harness.native.postCount
        let declarationCount = harness.native.declarationCount
        let nativeEvaluationSequence = harness.engine.state.nativeEvaluationSequence

        harness.engine.apply(settings: try testSettings(idleThreshold: 15))

        XCTAssertEqual(harness.native.postCount, postCount)
        XCTAssertEqual(harness.native.declarationCount, declarationCount)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, nativeEvaluationSequence)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.idleThresholdNotMet))
    }

    @MainActor
    func testCoordinatorRequiredIdleFailuresSuppressAndExposeErrors() throws {
        let invalidMessage = "Idle time must be a non-negative finite value"
        let cases: [(NativeReading<TimeInterval>?, String)] = [
            (nil, "Idle time is unavailable"),
            (.unavailable("Native idle query failed"), "Native idle query failed"),
            (.value(-1), invalidMessage),
            (.value(.nan), invalidMessage),
            (.value(.infinity), invalidMessage),
            (.value(-.infinity), invalidMessage)
        ]

        for (reading, message) in cases {
            let harness = EngineHarness()
            harness.native.idleReading = reading
            harness.engine.apply(settings: try testSettings(idleThreshold: 30))

            XCTAssertEqual(harness.native.idleReadCount, 1)
            XCTAssertEqual(harness.native.declarationCount, 0)
            XCTAssertEqual(harness.native.postCount, 0)
            XCTAssertEqual(harness.engine.state.nativeActionError, .idleUnavailable(message))
            XCTAssertTrue(harness.engine.state.settings.isEnabled)
            guard case .suppressed? = harness.engine.state.lastNativeActionResult else {
                return XCTFail("Expected a suppressed native result")
            }
        }
    }

    @MainActor
    func testLockedScreenSuppressesAndUnknownLockExposesTypedError() throws {
        let locked = EngineHarness()
        locked.native.lockReading = .value(true)
        locked.engine.setEnabled(true)
        XCTAssertEqual(locked.native.postCount, 0)
        XCTAssertEqual(locked.engine.state.activityPauseReasons, [.screenLocked])

        let harness = EngineHarness()
        harness.native.lockReading = .unavailable("CGSession state unavailable")
        harness.engine.setEnabled(true)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(
            harness.engine.state.nativeActionError,
            .lockStateUnavailable("CGSession state unavailable")
        )

        harness.native.lockReading = .value(false)
        harness.scheduler.advance(by: 30)

        XCTAssertNil(harness.engine.state.nativeActionError)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.screenLocked))
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, .posted(at: harness.scheduler.now))
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
    }

    @MainActor
    func testPermissionDenialDuringInactivityHasPriorityAndPreservesServices() throws {
        let harness = EngineHarness(now: testDate("2026-12-18T23:00:00Z"))
        harness.native.permissionResult = false
        let pause = try testPause("22:00", "02:00")
        harness.engine.apply(
            settings: try testSettings(dailyPause: pause, host: "vpn.internal.example")
        )

        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.native.lockReadCount, 0)
        XCTAssertEqual(harness.engine.state.nativeActionError, .permissionDenied)
        XCTAssertEqual(harness.engine.state.activityPauseReason, .permissionDenied)
        XCTAssertEqual(
            harness.engine.state.activityPauseReasons,
            [.dailySlackInterval, .permissionDenied]
        )
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertTrue(harness.engine.state.vpnActive)
    }

    @MainActor
    func testRepeatedEnableReconcileDisableAndUnchangedSaveAreIdempotent() throws {
        let harness = EngineHarness()
        let settings = try testSettings(host: "vpn.internal.example")
        harness.engine.apply(settings: settings)
        let nativeGeneration = harness.engine.state.nativeGeneration
        let sleepGeneration = harness.engine.state.sleepGeneration
        let vpnGeneration = harness.engine.state.vpnGeneration
        let timer = harness.scheduler.pendingToken(for: .nativeActivity)
        let sleepToken = harness.sleep.startTokens.first
        let vpnToken = harness.vpn.startTokens.first
        let nativePosts = harness.native.postCount
        let savedSettings = harness.store.savedSettings

        harness.engine.setEnabled(true)
        harness.engine.reconcile()
        harness.engine.apply(settings: settings)

        XCTAssertEqual(harness.engine.state.nativeGeneration, nativeGeneration)
        XCTAssertEqual(harness.engine.state.sleepGeneration, sleepGeneration)
        XCTAssertEqual(harness.engine.state.vpnGeneration, vpnGeneration)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timer)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken!])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken!])
        XCTAssertEqual(harness.native.postCount, nativePosts)
        XCTAssertEqual(harness.store.savedSettings, savedSettings)

        harness.engine.setEnabled(false)
        harness.engine.setEnabled(false)
        XCTAssertEqual(harness.sleep.stopTokens.count, 1)
        XCTAssertEqual(harness.vpn.stopTokens.count, 1)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
    }

    @MainActor
    func testSettingsEditInvalidatesOnlyAffectedResourceAndPreservesOtherSettings() throws {
        let pause = try testPause("08:00", "09:00")
        let initial = try testSettings(
            idleThreshold: 30,
            dailyPause: pause,
            weekends: true,
            host: "vpn.internal.example"
        )
        let harness = EngineHarness()
        harness.engine.apply(settings: initial)
        let nativeGeneration = harness.engine.state.nativeGeneration
        let sleepGeneration = harness.engine.state.sleepGeneration
        let vpnGeneration = harness.engine.state.vpnGeneration
        let oldVPNToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let timer = harness.scheduler.pendingToken(for: .nativeActivity)

        let nativeEdit = try testSettings(
            idleThreshold: 60,
            dailyPause: pause,
            weekends: true,
            host: "vpn.internal.example"
        )
        harness.engine.apply(settings: nativeEdit)
        XCTAssertEqual(harness.engine.state.nativeGeneration, nativeGeneration)
        XCTAssertEqual(harness.engine.state.sleepGeneration, sleepGeneration)
        XCTAssertEqual(harness.engine.state.vpnGeneration, vpnGeneration)
        XCTAssertEqual(harness.vpn.startTokens, [oldVPNToken])
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timer)

        let hostEdit = try testSettings(
            idleThreshold: 60,
            dailyPause: pause,
            weekends: true,
            host: "192.0.2.1"
        )
        harness.engine.apply(settings: hostEdit)

        XCTAssertEqual(harness.engine.state.settings, hostEdit)
        XCTAssertEqual(harness.engine.state.settings.nativeIdleThreshold, 60)
        XCTAssertEqual(harness.engine.state.settings.dailySlackPause, pause)
        XCTAssertTrue(harness.engine.state.settings.slackOffWeekends)
        XCTAssertEqual(harness.engine.state.nativeGeneration, nativeGeneration)
        XCTAssertEqual(harness.engine.state.sleepGeneration, sleepGeneration)
        XCTAssertNotEqual(harness.engine.state.vpnGeneration, vpnGeneration)
        XCTAssertEqual(harness.vpn.stopTokens, [oldVPNToken])
        XCTAssertEqual(harness.vpn.startedHosts, ["vpn.internal.example", "192.0.2.1"])
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
    }

    @MainActor
    func testWakeReevaluatesCalendarAndDoesNotReuseExpiredPause() throws {
        let pause = try testPause("22:00", "02:00")
        let harness = EngineHarness(now: testDate("2026-12-18T23:00:00Z"))
        harness.engine.apply(settings: try testSettings(dailyPause: pause))
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [.dailySlackInterval])

        let laterTime = testDate("2026-12-19T03:00:00Z")
        harness.scheduler.moveTime(to: laterTime)
        XCTAssertEqual(harness.scheduler.now, laterTime)
        harness.engine.wake()
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.dailySlackInterval))

        harness.scheduler.advance(by: 0)
        XCTAssertEqual(harness.scheduler.now, laterTime)
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, .posted(at: laterTime))
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertFalse(harness.engine.state.activityPauseReasons.contains(.dailySlackInterval))
    }

    @MainActor
    func testStaleTimerAndOperationCallbacksLeaveStoppedAndReplacedWorkUnchanged() throws {
        let disabled = EngineHarness()
        disabled.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let timer = try XCTUnwrap(disabled.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(disabled.scheduler.capturedCallback(for: timer))
        let sleepToken = try XCTUnwrap(disabled.sleep.startTokens.first)
        let posts = disabled.native.postCount
        disabled.engine.setEnabled(false)

        timerCallback(timer)
        try disabled.completeSleep(sleepToken)
        XCTAssertEqual(disabled.native.postCount, posts)
        XCTAssertEqual(disabled.sleep.startTokens.count, 1)
        XCTAssertFalse(disabled.engine.state.sleepPreventionActive)
        XCTAssertEqual(disabled.scheduler.pendingCount(for: .nativeActivity), 0)

        let replaced = EngineHarness()
        replaced.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let oldVPNToken = try XCTUnwrap(replaced.vpn.startTokens.first)
        replaced.engine.apply(settings: try testSettings(host: "192.0.2.1"))
        try replaced.completeVPN(oldVPNToken)

        XCTAssertEqual(replaced.vpn.startedHosts, ["vpn.internal.example", "192.0.2.1"])
        XCTAssertNil(replaced.engine.state.lastVPNCompletion)
        XCTAssertNil(replaced.engine.state.vpnError)
        XCTAssertEqual(replaced.scheduler.pendingCount(for: .vpn), 0)
    }

    @MainActor
    func testCompletionAfterDisableOrHostClearCannotRestartWork() throws {
        let disabled = EngineHarness()
        disabled.engine.setEnabled(true)
        let sleepToken = try XCTUnwrap(disabled.sleep.startTokens.first)
        disabled.engine.setEnabled(false)
        let posts = disabled.native.postCount
        try disabled.completeSleep(sleepToken)
        disabled.scheduler.advance(by: 60)

        XCTAssertEqual(disabled.native.postCount, posts)
        XCTAssertEqual(disabled.sleep.startTokens.count, 1)
        XCTAssertFalse(disabled.engine.state.sleepPreventionActive)

        let cleared = EngineHarness()
        cleared.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let vpnToken = try XCTUnwrap(cleared.vpn.startTokens.first)
        cleared.engine.apply(settings: try testSettings())
        try cleared.completeVPN(vpnToken)

        XCTAssertFalse(cleared.engine.state.vpnActive)
        XCTAssertEqual(cleared.vpn.startTokens.count, 1)
        XCTAssertEqual(cleared.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(cleared.sleep.startTokens.count, 1)
        XCTAssertTrue(cleared.engine.state.sleepPreventionActive)
        XCTAssertEqual(cleared.scheduler.pendingCount(for: .nativeActivity), 1)
    }
}
