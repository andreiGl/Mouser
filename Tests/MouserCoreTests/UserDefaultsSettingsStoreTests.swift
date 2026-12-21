import Foundation
import XCTest
@testable import MouserCore

final class UserDefaultsSettingsStoreTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDownWithError() throws {
        for suiteName in suiteNames {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        suiteNames.removeAll()
        try super.tearDownWithError()
    }

    private func makeSuite() -> String {
        let suiteName = "ca.glotov.mouser.app.tests.\(UUID().uuidString)"
        print("test_suite=\(suiteName)")
        suiteNames.append(suiteName)
        return suiteName
    }

    private func makeStore() throws -> (UserDefaultsSettingsStore, String) {
        let suiteName = makeSuite()
        let store = try UserDefaultsSettingsStore(suiteName: suiteName)
        return (store, suiteName)
    }

    private func writePayload(_ payload: Any, suiteName: String) throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create isolated test defaults")
        }
        defaults.set(data, forKey: "ca.glotov.mouser.app.settings")
    }

    private func validPayload() -> [String: Any] {
        [
            "version": 1,
            "isEnabled": true,
            "nativeIdleThreshold": 30.0,
            "dailySlackStart": "22:00",
            "dailySlackEnd": "02:00",
            "slackOffWeekends": true,
            "vpnHost": "vpn.internal.example"
        ]
    }

    @MainActor
    func testEmptyStoreReturnsNilAndCoordinatorStaysInitialWithoutEffects() throws {
        let (store, _) = try makeStore()
        XCTAssertNil(try store.loadSettings())

        let harness = EngineHarness(store: store)
        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, .initial)
        XCTAssertNil(harness.engine.state.persistenceError)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 0)
        XCTAssertEqual(harness.vpn.startTokens.count, 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
    }

    func testEveryAcceptedSettingSurvivesANewStoreInstance() throws {
        let (store, suiteName) = try makeStore()
        let pause = try testPause("22:00", "02:00")
        let settings = try testSettings(
            idleThreshold: 30,
            dailyPause: pause,
            weekends: true,
            host: "vpn.internal.example"
        )
        try store.saveSettings(settings)

        let restoredStore = try UserDefaultsSettingsStore(suiteName: suiteName)
        let restored = try XCTUnwrap(try restoredStore.loadSettings())

        XCTAssertEqual(restored, settings)
        XCTAssertTrue(restored.isEnabled)
        XCTAssertEqual(restored.nativeIdleThreshold, 30)
        XCTAssertEqual(restored.dailySlackPause, pause)
        XCTAssertTrue(restored.slackOffWeekends)
        XCTAssertEqual(restored.vpnHost, "vpn.internal.example")
    }

    func testDisabledSettingsAndNilOptionalValuesSurviveANewStoreInstance() throws {
        let (store, suiteName) = try makeStore()
        try store.saveSettings(.initial)

        let restoredStore = try UserDefaultsSettingsStore(suiteName: suiteName)
        let restored = try XCTUnwrap(try restoredStore.loadSettings())

        XCTAssertEqual(restored, .initial)
        XCTAssertFalse(restored.isEnabled)
        XCTAssertNil(restored.nativeIdleThreshold)
        XCTAssertNil(restored.dailySlackPause)
        XCTAssertNil(restored.vpnHost)
    }

    func testWrongPayloadAndFieldTypesThrow() throws {
        let (store, suiteName) = try makeStore()
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create isolated test defaults")
        }
        defaults.set("not data", forKey: "ca.glotov.mouser.app.settings")
        XCTAssertThrowsError(try store.loadSettings())
        defaults.set(Data("not json".utf8), forKey: "ca.glotov.mouser.app.settings")
        XCTAssertThrowsError(try store.loadSettings())

        let wrongValues: [(String, Any)] = [
            ("version", "1"),
            ("isEnabled", 1),
            ("nativeIdleThreshold", "30"),
            ("dailySlackStart", 2200),
            ("dailySlackEnd", false),
            ("slackOffWeekends", 1),
            ("vpnHost", 42)
        ]
        for (key, value) in wrongValues {
            var payload = validPayload()
            payload[key] = value
            try writePayload(payload, suiteName: suiteName)
            XCTAssertThrowsError(try store.loadSettings(), "Accepted wrong type for \(key)")
        }
    }

    func testMalformedTimesIntervalsAndEqualEndpointsThrow() throws {
        let (store, suiteName) = try makeStore()
        let invalidTimes = [
            ("dailySlackStart", "24:00"),
            ("dailySlackStart", "22:00x"),
            ("dailySlackEnd", "2:00"),
            ("dailySlackEnd", "02:60"),
            ("dailySlackStart", "22:00")
        ]

        for (key, value) in invalidTimes {
            var payload = validPayload()
            payload[key] = value
            if key == "dailySlackStart" && value == "22:00" {
                payload["dailySlackEnd"] = "22:00"
            }
            try writePayload(payload, suiteName: suiteName)
            XCTAssertThrowsError(try store.loadSettings())
        }

        var missingEnd = validPayload()
        missingEnd.removeValue(forKey: "dailySlackEnd")
        try writePayload(missingEnd, suiteName: suiteName)
        XCTAssertThrowsError(try store.loadSettings())

        var missingStart = validPayload()
        missingStart.removeValue(forKey: "dailySlackStart")
        try writePayload(missingStart, suiteName: suiteName)
        XCTAssertThrowsError(try store.loadSettings())
    }

    func testInvalidPersistedThresholdsAndHostsThrow() throws {
        let (store, suiteName) = try makeStore()
        for threshold in [0.0, -1.0] {
            var payload = validPayload()
            payload["nativeIdleThreshold"] = threshold
            try writePayload(payload, suiteName: suiteName)
            XCTAssertThrowsError(try store.loadSettings())
        }

        for host in [
            "", "-f", "two hosts", "https://vpn.internal.example", "vpn/internal",
            "vpn.internal.example:80", "192.0.2.1:80", "vpn.internal.example:domain",
            "[2001:db8::1]:80"
        ] {
            var payload = validPayload()
            payload["vpnHost"] = host
            try writePayload(payload, suiteName: suiteName)
            XCTAssertThrowsError(try store.loadSettings())
        }
    }

    func testSavingOverUnreadableSettingsKeepsTheOriginalPayload() throws {
        let (store, suiteName) = try makeStore()
        var payload = validPayload()
        payload["version"] = 2
        try writePayload(payload, suiteName: suiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let original = try XCTUnwrap(defaults.data(forKey: "ca.glotov.mouser.app.settings"))
        let backupKey = "ca.glotov.mouser.app.settings.unreadable-backup"

        try store.saveSettings(try MouserSettings(isEnabled: true))
        XCTAssertEqual(defaults.data(forKey: backupKey), original)
        XCTAssertEqual(try store.loadSettings(), try MouserSettings(isEnabled: true))

        try store.saveSettings(.initial)
        XCTAssertEqual(defaults.data(forKey: backupKey), original, "A readable payload must not replace the backup")
    }

    func testSavingOverReadableSettingsCreatesNoBackup() throws {
        let (store, suiteName) = try makeStore()
        try store.saveSettings(try MouserSettings(isEnabled: true))
        try store.saveSettings(.initial)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertNil(defaults.object(forKey: "ca.glotov.mouser.app.settings.unreadable-backup"))
    }

    func testUnsupportedSchemaVersionThrows() throws {
        let (store, suiteName) = try makeStore()
        var payload = validPayload()
        payload["version"] = 2
        try writePayload(payload, suiteName: suiteName)

        XCTAssertThrowsError(try store.loadSettings()) { error in
            guard case .loadFailed? = error as? SettingsPersistenceError else {
                return XCTFail("Expected a typed load error")
            }
        }
    }
}

final class EnginePersistenceTests: XCTestCase {
    @MainActor
    private func assertRepeatedRestoreCleanup(
        _ harness: EngineHarness<SpySettingsStore>,
        timerToken: GenerationToken,
        timerCallback: @MainActor (GenerationToken) -> Void,
        sleepToken: GenerationToken,
        vpnToken: GenerationToken,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0, file: file, line: line)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0, file: file, line: line)
        XCTAssertEqual(harness.native.userActivityStopCount, 1, file: file, line: line)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken], file: file, line: line)
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken], file: file, line: line)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive, file: file, line: line)
        XCTAssertFalse(harness.engine.state.vpnActive, file: file, line: line)
        let stoppedState = harness.engine.state

        timerCallback(timerToken)
        try harness.completeSleep(sleepToken, exitStatus: 1, failureReason: "stale sleep completion")
        try harness.completeVPN(vpnToken, exitStatus: 1, failureReason: "stale VPN completion")

        XCTAssertEqual(harness.engine.state, stoppedState, file: file, line: line)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken], file: file, line: line)
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken], file: file, line: line)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0, file: file, line: line)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0, file: file, line: line)
    }

    @MainActor
    func testRepeatedNilRestoreStopsEnabledResourcesAndRejectsStaleCallbacks() throws {
        let store = SpySettingsStore()
        store.loadResult = .success(try testSettings(host: "vpn.internal.example"))
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        let timerToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: timerToken))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let previousState = harness.engine.state
        store.loadResult = .success(nil)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, .initial)
        XCTAssertNil(harness.engine.state.persistenceError)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousState.nativeEvaluationSequence)
        XCTAssertGreaterThan(harness.engine.state.nativeGeneration, previousState.nativeGeneration)
        XCTAssertGreaterThan(harness.engine.state.sleepGeneration, previousState.sleepGeneration)
        XCTAssertGreaterThan(harness.engine.state.vpnGeneration, previousState.vpnGeneration)
        try assertRepeatedRestoreCleanup(
            harness,
            timerToken: timerToken,
            timerCallback: timerCallback,
            sleepToken: sleepToken,
            vpnToken: vpnToken
        )
    }

    @MainActor
    func testRepeatedLoadErrorRestoreStopsEnabledResourcesAndPreservesError() throws {
        let store = SpySettingsStore()
        store.loadResult = .success(try testSettings(host: "vpn.internal.example"))
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        let timerToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: timerToken))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let previousState = harness.engine.state
        store.loadResult = .failure(TestEffectError("second restore failed"))

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, .initial)
        guard case .loadFailed(let message)? = harness.engine.state.persistenceError else {
            return XCTFail("Expected the second restore load failure")
        }
        XCTAssertTrue(message.contains("second restore failed"))
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousState.nativeEvaluationSequence)
        XCTAssertGreaterThan(harness.engine.state.nativeGeneration, previousState.nativeGeneration)
        XCTAssertGreaterThan(harness.engine.state.sleepGeneration, previousState.sleepGeneration)
        XCTAssertGreaterThan(harness.engine.state.vpnGeneration, previousState.vpnGeneration)
        try assertRepeatedRestoreCleanup(
            harness,
            timerToken: timerToken,
            timerCallback: timerCallback,
            sleepToken: sleepToken,
            vpnToken: vpnToken
        )
    }

    @MainActor
    func testEnabledToDisabledRestoreStopsResourcesAndRejectsStaleCallbacks() throws {
        let store = SpySettingsStore()
        store.loadResult = .success(try testSettings(host: "vpn.internal.example"))
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        let timerToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: timerToken))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        let previousState = harness.engine.state
        let disabled = try testSettings(isEnabled: false, host: "vpn.internal.example")
        store.loadResult = .success(disabled)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, disabled)
        XCTAssertNil(harness.engine.state.persistenceError)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousState.nativeEvaluationSequence)
        XCTAssertGreaterThan(harness.engine.state.nativeGeneration, previousState.nativeGeneration)
        XCTAssertGreaterThan(harness.engine.state.sleepGeneration, previousState.sleepGeneration)
        XCTAssertGreaterThan(harness.engine.state.vpnGeneration, previousState.vpnGeneration)
        try assertRepeatedRestoreCleanup(
            harness,
            timerToken: timerToken,
            timerCallback: timerCallback,
            sleepToken: sleepToken,
            vpnToken: vpnToken
        )
    }

    @MainActor
    func testSameSettingsEnabledRestorePreservesLiveStateAndOwnership() throws {
        let settings = try testSettings(host: "vpn.internal.example")
        let store = SpySettingsStore()
        store.loadResult = .success(settings)
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        harness.native.permissionResult = false
        harness.scheduler.advance(by: 30)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, [.permissionDenied])
        XCTAssertEqual(harness.engine.state.nativeActionError, .permissionDenied)

        let timerToken = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let timerCallback = try XCTUnwrap(harness.scheduler.capturedCallback(for: timerToken))
        let timerFireDate = try XCTUnwrap(harness.scheduler.pendingFireDate(for: .nativeActivity))
        let previousSequence = harness.engine.state.nativeEvaluationSequence
        let previousNativeGeneration = harness.engine.state.nativeGeneration
        let previousSleepGeneration = harness.engine.state.sleepGeneration
        let previousVPNGeneration = harness.engine.state.vpnGeneration
        let previousPauseReasons = harness.engine.state.activityPauseReasons
        let previousNativeError = harness.engine.state.nativeActionError
        let previousNativeResult = harness.engine.state.lastNativeActionResult
        let previousDeclarationCount = harness.native.declarationCount
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, settings)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousSequence)
        XCTAssertGreaterThanOrEqual(harness.engine.state.nativeGeneration, previousNativeGeneration)
        XCTAssertGreaterThanOrEqual(harness.engine.state.sleepGeneration, previousSleepGeneration)
        XCTAssertGreaterThanOrEqual(harness.engine.state.vpnGeneration, previousVPNGeneration)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), timerToken)
        XCTAssertEqual(harness.scheduler.pendingFireDate(for: .nativeActivity), timerFireDate)
        XCTAssertEqual(harness.engine.state.activityTimerOwnerID, timerToken.ownerID)
        XCTAssertEqual(harness.engine.state.activityTimerGeneration, timerToken.generation)
        XCTAssertEqual(harness.engine.state.activityTimerOperationID, timerToken.operationID)
        XCTAssertEqual(harness.engine.state.activityPauseReasons, previousPauseReasons)
        XCTAssertEqual(harness.engine.state.nativeActionError, previousNativeError)
        XCTAssertEqual(harness.engine.state.lastNativeActionResult, previousNativeResult)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertTrue(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.native.declarationCount, previousDeclarationCount)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.stopTokens, [])

        harness.scheduler.consume(token: timerToken)
        timerCallback(timerToken)

        let successorTimer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousSequence + 1)
        XCTAssertGreaterThanOrEqual(successorTimer.generation, timerToken.generation)
        XCTAssertNotEqual(successorTimer.operationID, timerToken.operationID)
        XCTAssertEqual(harness.engine.state.activityTimerOwnerID, successorTimer.ownerID)
        XCTAssertEqual(harness.engine.state.activityTimerGeneration, successorTimer.generation)
        XCTAssertEqual(harness.engine.state.activityTimerOperationID, successorTimer.operationID)
        XCTAssertEqual(harness.native.declarationCount, previousDeclarationCount)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
        XCTAssertTrue(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.stopTokens, [])

        try harness.completeSleep(sleepToken)
        try harness.completeVPN(vpnToken)

        guard case .exited(status: let status, reason: let reason)? = harness.engine.state.sleepPreventionError
        else {
            return XCTFail("Expected the original sleep completion to remain current")
        }
        XCTAssertEqual(status, 0)
        XCTAssertNil(reason)
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(harness.engine.state.lastVPNCompletion?.token, vpnToken)
        XCTAssertNil(harness.engine.state.vpnError)
        XCTAssertTrue(harness.engine.state.vpnActive)
        let vpnWait = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertGreaterThanOrEqual(vpnWait.generation, vpnToken.generation)
        XCTAssertNotEqual(vpnWait.operationID, vpnToken.operationID)
        XCTAssertEqual(harness.sleep.startTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.startTokens, [vpnToken])
        XCTAssertEqual(harness.sleep.stopTokens, [])
        XCTAssertEqual(harness.vpn.stopTokens, [])
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, previousSequence + 1)
    }

    @MainActor
    func testRestoreEnabledUsesImmediateFirstActivityPath() throws {
        let settings = try testSettings(host: "vpn.internal.example")
        let store = SpySettingsStore()
        store.loadResult = .success(settings)
        let harness = EngineHarness(store: store)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, settings)
        XCTAssertEqual(harness.native.declarationCount, 1)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.startedHosts, ["vpn.internal.example"])
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 1)
        XCTAssertEqual(store.loadCallCount, 1)
        XCTAssertEqual(store.savedSettings.count, 0)
    }

    @MainActor
    func testRestoreDisabledMakesNoEffects() throws {
        let settings = try testSettings(isEnabled: false, host: "vpn.internal.example")
        let store = SpySettingsStore()
        store.loadResult = .success(settings)
        let harness = EngineHarness(store: store)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, settings)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 0)
        XCTAssertEqual(harness.vpn.startTokens.count, 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(store.savedSettings.count, 0)
    }

    @MainActor
    func testMalformedRestoreStaysInitialWithNoEffectsAndExposesError() {
        let store = SpySettingsStore()
        store.loadResult = .failure(TestEffectError("malformed payload"))
        let harness = EngineHarness(store: store)

        harness.engine.restore()

        XCTAssertEqual(harness.engine.state.settings, .initial)
        guard case .loadFailed(let message)? = harness.engine.state.persistenceError else {
            return XCTFail("Expected a load failure")
        }
        XCTAssertTrue(message.contains("malformed payload"))
        XCTAssertEqual(harness.native.declarationCount, 0)
        XCTAssertEqual(harness.native.postCount, 0)
        XCTAssertEqual(harness.sleep.startTokens.count, 0)
        XCTAssertEqual(harness.vpn.startTokens.count, 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(store.savedSettings.count, 0)
    }

    @MainActor
    func testAcceptedEnablingEditSavesExactlyOnceBeforeEffects() {
        let harness = EngineHarness()
        harness.store.saveObserver = {
            XCTAssertEqual(harness.native.declarationCount, 0)
            XCTAssertEqual(harness.native.postCount, 0)
            XCTAssertEqual(harness.sleep.startTokens.count, 0)
            XCTAssertEqual(harness.vpn.startTokens.count, 0)
        }

        harness.engine.setEnabled(true)

        XCTAssertEqual(harness.store.savedSettings.count, 1)
        XCTAssertTrue(harness.store.savedSettings[0].isEnabled)
        XCTAssertEqual(harness.native.postCount, 1)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
    }

    @MainActor
    func testFailedEnablingSavePreservesAcceptedStateAndMakesNoEffects() throws {
        let failedEnable = EngineHarness()
        failedEnable.store.saveError = TestEffectError("save failed")
        failedEnable.engine.setEnabled(true)

        XCTAssertEqual(failedEnable.engine.state.settings, .initial)
        guard case .saveFailed? = failedEnable.engine.state.persistenceError else {
            return XCTFail("Expected an enable save failure")
        }
        XCTAssertEqual(failedEnable.native.postCount, 0)
        XCTAssertEqual(failedEnable.sleep.startTokens.count, 0)
        XCTAssertEqual(failedEnable.vpn.startTokens.count, 0)
        XCTAssertEqual(failedEnable.scheduler.pendingCount(for: .nativeActivity), 0)

        let enabled = EngineHarness()
        enabled.engine.setEnabled(true)
        let priorSettings = enabled.engine.state.settings
        let timer = enabled.scheduler.pendingToken(for: .nativeActivity)
        let posts = enabled.native.postCount
        let sleepStarts = enabled.sleep.startTokens.count
        enabled.store.saveError = TestEffectError("edit save failed")
        enabled.engine.apply(settings: try testSettings(idleThreshold: 30))

        XCTAssertEqual(enabled.engine.state.settings, priorSettings)
        XCTAssertEqual(enabled.scheduler.pendingToken(for: .nativeActivity), timer)
        XCTAssertEqual(enabled.native.postCount, posts)
        XCTAssertEqual(enabled.sleep.startTokens.count, sleepStarts)
        XCTAssertEqual(enabled.vpn.startTokens.count, 0)
        guard case .saveFailed? = enabled.engine.state.persistenceError else {
            return XCTFail("Expected an edit save failure")
        }
    }

    @MainActor
    func testFailedDisableSaveStopsEveryOwnedResourceAndPreservesError() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let sleepToken = try XCTUnwrap(harness.sleep.startTokens.first)
        let vpnToken = try XCTUnwrap(harness.vpn.startTokens.first)
        harness.store.saveError = TestEffectError("disable save failed")

        harness.engine.setEnabled(false)

        XCTAssertFalse(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.sleep.stopTokens, [sleepToken])
        XCTAssertEqual(harness.vpn.stopTokens, [vpnToken])
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertFalse(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .nativeActivity), 0)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        guard case .saveFailed(let message)? = harness.engine.state.persistenceError else {
            return XCTFail("Expected a disable save failure")
        }
        XCTAssertTrue(message.contains("disable save failed"))

        harness.scheduler.advance(by: 60)
        XCTAssertEqual(harness.sleep.startTokens.count, 1)
        XCTAssertEqual(harness.vpn.startTokens.count, 1)
        XCTAssertFalse(harness.engine.state.settings.isEnabled)
    }

    @MainActor
    func testFailedDisableSaveSameValueApplyRetriesAndClearsError() throws {
        let store = SpySettingsStore()
        store.loadResult = .success(try testSettings())
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        let disabledSettings = try testSettings(isEnabled: false)
        harness.store.saveError = TestEffectError("disable save failed")

        harness.engine.setEnabled(false)

        XCTAssertEqual(harness.engine.state.settings, disabledSettings)
        XCTAssertEqual(harness.store.savedSettings, [disabledSettings])
        guard case .saveFailed? = harness.engine.state.persistenceError else {
            return XCTFail("Expected a disable save failure")
        }

        harness.store.saveError = nil
        harness.engine.apply(settings: harness.engine.state.settings)

        XCTAssertEqual(harness.store.savedSettings, [disabledSettings, disabledSettings])
        XCTAssertNil(harness.engine.state.persistenceError)
    }

    @MainActor
    func testMalformedRestoreSameValueApplySavesAndClearsError() {
        let store = SpySettingsStore()
        store.loadResult = .failure(TestEffectError("malformed payload"))
        let harness = EngineHarness(store: store)
        harness.engine.restore()
        XCTAssertEqual(harness.engine.state.settings, .initial)
        guard case .loadFailed? = harness.engine.state.persistenceError else {
            return XCTFail("Expected a load failure")
        }

        harness.engine.apply(settings: harness.engine.state.settings)

        XCTAssertEqual(store.savedSettings, [.initial])
        XCTAssertNil(harness.engine.state.persistenceError)
    }
}
