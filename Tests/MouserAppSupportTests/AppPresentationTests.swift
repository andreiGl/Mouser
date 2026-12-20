import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

final class AppPresentationTests: XCTestCase {
    private func enabledState() -> EngineState {
        EngineState(settings: try! appTestSettings())
    }

    private func makePresentation(
        _ state: EngineState,
        eventAccess: Bool? = nil,
        eventAccessKind: EventAccessKind = .preflight,
        cleanupIssues: [ManagedResource: ProcessCleanupIssue] = [:]
    ) -> AppPresentation {
        AppPresentation.make(
            state: state,
            eventAccess: eventAccess,
            eventAccessKind: eventAccessKind,
            cleanupIssues: cleanupIssues
        )
    }

    func testDisabledAndShutdownStatesAreDistinct() throws {
        let disabled = makePresentation(EngineState())
        XCTAssertEqual(disabled.runtimeText, "Mouser: disabled")
        XCTAssertEqual(disabled.sleepText, "Sleep service: inactive")

        var shutdownState = EngineState(settings: try appTestSettings())
        shutdownState.isShutdown = true
        let shutdown = makePresentation(shutdownState)
        XCTAssertEqual(shutdown.runtimeText, "Mouser: shut down")
        XCTAssertEqual(shutdown.sleepText, "Sleep service: inactive")
        XCTAssertTrue(shutdownState.settings.isEnabled)
    }

    func testEnabledSettingsAndNoActivityCallDoNotClaimRunningActivity() throws {
        let presentation = makePresentation(EngineState(settings: try appTestSettings()))

        XCTAssertEqual(presentation.runtimeText, "Mouser: enabled")
        XCTAssertEqual(presentation.lastActivityText, "No activity call yet")
        for text in [presentation.activityText, presentation.sleepText, presentation.vpnText] {
            XCTAssertFalse(text.contains("Slack active"))
            XCTAssertFalse(text.contains("connected"))
            XCTAssertFalse(text.contains("authenticated"))
            XCTAssertFalse(text.contains("event delivered"))
        }
    }

    func testPostedActivityShowsOnlyCallTimeAndDeliveryDisclaimer() {
        var state = EngineState()
        state.lastNativeActionResult = .posted(at: appTestDate())

        let presentation = makePresentation(state)

        XCTAssertEqual(presentation.lastActivityText, "Last activity call: 2026-12-19 12:00:00 UTC")
        XCTAssertEqual(
            presentation.activityHelpText,
            "An activity call does not confirm delivery or Slack state"
        )
    }

    func testPermissionAndNativeFailuresOutrankPauseWithoutFreshAccessResult() {
        var state = enabledState()
        state.activityPauseReasons = [.dailySlackInterval]
        state.nativeActionError = .permissionDenied

        let denied = makePresentation(state)
        XCTAssertEqual(denied.eventAccessText, "Event access preflight: denied")
        XCTAssertEqual(denied.activityText, "Native activity: event access denied")

        state.nativeActionError = .nativeFailure("post failed")
        let failed = makePresentation(state)
        XCTAssertTrue(failed.activityText.contains("post failed"))
    }

    func testFreshGrantedResultsAndRetainedEngineDenialAreDistinct() {
        var state = enabledState()
        state.nativeActionError = .permissionDenied

        for (kind, freshText) in [
            (EventAccessKind.preflight, "Event access preflight: granted"),
            (.request, "Event access request result: granted")
        ] {
            let presentation = makePresentation(state, eventAccess: true, eventAccessKind: kind)

            XCTAssertEqual(
                presentation.eventAccessText,
                "\(freshText). Last engine activity: event access denied"
            )
            XCTAssertEqual(presentation.activityText, "Native activity: event access denied")
        }
    }

    func testEventAccessChangeRequirementTracksDeniedGrantedAndUnknownStates() throws {
        var state = enabledState()
        XCTAssertFalse(makePresentation(state).eventAccessChangeRequired)

        state.nativeActionError = .permissionDenied
        XCTAssertTrue(makePresentation(state).eventAccessChangeRequired)
        XCTAssertTrue(makePresentation(state, eventAccess: true).eventAccessChangeRequired)
        XCTAssertTrue(makePresentation(state, eventAccess: false).eventAccessChangeRequired)

        state.isShutdown = true
        XCTAssertFalse(makePresentation(state).eventAccessChangeRequired)
    }

    func testLockIdleDailyAndWeekendReasonsHaveDistinctText() {
        let cases: [(ActivityPauseReason, String, Bool)] = [
            (.screenLocked, "Native activity: screen is locked", false),
            (.idleThresholdNotMet, "Native activity: idle threshold not met", false),
            (.dailySlackInterval, "Slack activity paused: daily interval", true),
            (.slackWeekend, "Slack activity paused: weekend", true)
        ]

        for (reason, expected, isSlackPause) in cases {
            var state = enabledState()
            state.activityPauseReasons = [reason]
            let presentation = makePresentation(state)
            XCTAssertEqual(presentation.activityText, expected)
            XCTAssertEqual(presentation.activityText.contains("Slack activity paused"), isSlackPause)
        }
    }

    func testSleepAndVPNServiceStateSurvivesSlackPauseWithoutConnectivityClaims() throws {
        var state = EngineState(settings: try appTestSettings(host: "vpn.internal.example"))
        state.sleepPreventionActive = true
        state.vpnActive = true
        state.activityPauseReasons = [.dailySlackInterval]

        let paused = makePresentation(state)
        state.activityPauseReasons = []
        let unpaused = makePresentation(state)
        XCTAssertEqual(paused.sleepText, "Sleep service: active")
        XCTAssertEqual(paused.vpnText, "VPN service: active for vpn.internal.example")
        XCTAssertEqual(paused.sleepText, unpaused.sleepText)
        XCTAssertEqual(paused.vpnText, unpaused.vpnText)

        state.lastVPNCompletion = ServiceCompletion(token: appTestToken(), exitStatus: 0, failureReason: nil)
        let completed = makePresentation(state)
        XCTAssertEqual(completed.vpnCompletionText, "Last ping exit: 0")
        XCTAssertFalse(completed.vpnText.contains("connected"))
        XCTAssertFalse(completed.vpnText.contains("authenticated"))
    }

    func testNativePersistenceAndServiceErrorsRemainVisible() {
        var state = enabledState()
        state.settings = try! appTestSettings(host: "vpn.internal.example")
        state.nativeActionError = .lockStateUnavailable("lock missing")
        state.userActivityCleanupError = .userActivityReleaseFailed("release failed")
        state.sleepPreventionError = .startFailed("sleep start")
        state.vpnError = .exited(status: 2, reason: "ping failed")
        state.persistenceError = .saveFailed("disk full")

        let presentation = makePresentation(state)
        XCTAssertTrue(presentation.activityText.contains("lock missing"))
        XCTAssertTrue(presentation.userActivityCleanupText.contains("release failed"))
        XCTAssertTrue(presentation.sleepText.contains("sleep start"))
        XCTAssertTrue(presentation.vpnText.contains("ping failed"))
        XCTAssertTrue(presentation.persistenceText.contains("disk full"))
        XCTAssertTrue(presentation.persistenceText.contains("save"))

        state.persistenceError = .loadFailed("bad payload")
        XCTAssertTrue(makePresentation(state).persistenceText.contains("load"))
    }

    func testCleanupIssuesKeepResourceReasonWithoutCrossResourceOrdering() {
        let sleep = ProcessCleanupIssue(
            token: appTestToken(resource: .sleepPrevention, operationID: 10),
            resource: .sleepPrevention,
            outcome: .collected,
            exitStatus: 9,
            reason: "sleep signal failed"
        )
        let vpn = ProcessCleanupIssue(
            token: appTestToken(resource: .vpn, operationID: 11),
            resource: .vpn,
            outcome: .unresolved,
            exitStatus: nil,
            reason: "VPN collection unresolved"
        )

        let presentation = makePresentation(
            EngineState(),
            cleanupIssues: [.sleepPrevention: sleep, .vpn: vpn]
        )

        XCTAssertEqual(presentation.cleanupTextByResource.count, 2)
        XCTAssertEqual(presentation.cleanupTextByResource[.sleepPrevention], "sleep signal failed")
        XCTAssertEqual(presentation.cleanupTextByResource[.vpn], "VPN collection unresolved")
    }

    func testUnconfiguredVPNAndInactiveOwnedServicesAreFactual() {
        let presentation = makePresentation(EngineState())

        XCTAssertEqual(presentation.vpnText, "VPN: not configured")
        XCTAssertEqual(presentation.sleepText, "Sleep service: inactive")
        XCTAssertFalse(presentation.vpnText.contains("connected"))
        XCTAssertFalse(presentation.sleepText.contains("assertion"))
    }

    func testStatusIndicatorDescribesSavedDisabledAndEnabledIntent() {
        let disabled = makePresentation(EngineState())
        XCTAssertEqual(disabled.statusIndicator, .disabled)
        XCTAssertEqual(disabled.runtimeText, "Mouser: disabled")

        let enabled = makePresentation(enabledState())
        XCTAssertEqual(enabled.statusIndicator, .enabled)
        XCTAssertEqual(enabled.runtimeText, "Mouser: enabled")
    }

    func testPauseAndBlockedStatesUsePausedIndicatorAndGreyNativeCallCenter() {
        let cases: [(ActivityPauseReason, String)] = [
            (.dailySlackInterval, "Slack activity paused: daily interval"),
            (.slackWeekend, "Slack activity paused: weekend"),
            (.screenLocked, "Native activity: screen is locked"),
            (.idleThresholdNotMet, "Native activity: idle threshold not met")
        ]

        for (reason, expectedText) in cases {
            var state = enabledState()
            state.activityPauseReasons = [reason]
            state.lastNativeActionResult = .posted(at: appTestDate())

            let presentation = makePresentation(state)

            XCTAssertEqual(presentation.statusIndicator, .paused, expectedText)
            XCTAssertEqual(presentation.nativeCallIndicator, .inactive, expectedText)
            XCTAssertEqual(presentation.runtimeText, "Mouser: enabled", expectedText)
            XCTAssertEqual(presentation.activityText, expectedText)
            XCTAssertEqual(presentation.activityHelpText, "An activity call does not confirm delivery or Slack state")
        }
    }

    func testPermissionAndNativeErrorsUseErrorIndicatorsDespiteCachedAccess() {
        var deniedState = enabledState()
        deniedState.nativeActionError = .permissionDenied

        let denied = makePresentation(deniedState, eventAccess: true)

        XCTAssertEqual(denied.statusIndicator, .error)
        XCTAssertEqual(denied.nativeCallIndicator, .error)
        XCTAssertEqual(denied.activityText, "Native activity: event access denied")
        XCTAssertTrue(denied.eventAccessText.contains("Event access preflight: granted"))
        XCTAssertTrue(denied.eventAccessText.contains("Last engine activity: event access denied"))

        for error in [
            NativeActionError.idleUnavailable("idle missing"),
            .lockStateUnavailable("lock missing"),
            .nativeFailure("post failed")
        ] {
            var state = enabledState()
            state.nativeActionError = error
            state.lastNativeActionResult = .posted(at: appTestDate())

            let presentation = makePresentation(state)

            XCTAssertEqual(presentation.statusIndicator, .error, String(describing: error))
            XCTAssertEqual(presentation.nativeCallIndicator, .error, String(describing: error))
            XCTAssertTrue(presentation.activityText.contains(String(describing: error)))
            XCTAssertEqual(presentation.runtimeText, "Mouser: enabled")
        }
    }

    func testPersistenceSleepAndVPNErrorsUseErrorIndicatorWithActualErrorText() throws {
        var persistenceState = enabledState()
        persistenceState.persistenceError = .saveFailed("disk full")
        let saveFailure = makePresentation(persistenceState)
        XCTAssertEqual(saveFailure.statusIndicator, .error)
        XCTAssertTrue(saveFailure.persistenceText.contains("disk full"))

        persistenceState.persistenceError = .loadFailed("bad payload")
        let loadFailure = makePresentation(persistenceState)
        XCTAssertEqual(loadFailure.statusIndicator, .error)
        XCTAssertTrue(loadFailure.persistenceText.contains("bad payload"))

        var sleepState = enabledState()
        sleepState.sleepPreventionError = .startFailed("sleep start")
        let sleepFailure = makePresentation(sleepState)
        XCTAssertEqual(sleepFailure.statusIndicator, .error)
        XCTAssertTrue(sleepFailure.sleepText.contains("sleep start"))

        var vpnState = EngineState(settings: try appTestSettings(host: "vpn.internal.example"))
        vpnState.vpnError = .exited(status: 2, reason: "ping failed")
        let vpnFailure = makePresentation(vpnState)
        XCTAssertEqual(vpnFailure.statusIndicator, .error)
        XCTAssertTrue(vpnFailure.vpnText.contains("ping failed"))
    }

    func testCleanupErrorsUseErrorIndicatorAndRetainTheirResourceText() {
        var userActivityState = enabledState()
        userActivityState.userActivityCleanupError = .userActivityReleaseFailed("release failed")

        let userActivityFailure = makePresentation(userActivityState)

        XCTAssertEqual(userActivityFailure.statusIndicator, .error)
        XCTAssertTrue(userActivityFailure.userActivityCleanupText.contains("release failed"))

        let issue = ProcessCleanupIssue(
            token: appTestToken(resource: .nativeActivity),
            resource: .nativeActivity,
            outcome: .collected,
            exitStatus: 9,
            reason: "event helper cleanup failed"
        )
        let processFailure = makePresentation(enabledState(), cleanupIssues: [.nativeActivity: issue])

        XCTAssertEqual(processFailure.statusIndicator, .error)
        XCTAssertEqual(processFailure.cleanupTextByResource[.nativeActivity], "event helper cleanup failed")
    }

    func testNativeCallIndicatorRequiresRecentPermittedCallAndDisclaimsDelivery() {
        var postedState = enabledState()
        postedState.lastNativeActionResult = .posted(at: appTestDate())
        let posted = makePresentation(postedState)

        XCTAssertEqual(posted.statusIndicator, .enabled)
        XCTAssertEqual(posted.nativeCallIndicator, .recent)
        XCTAssertEqual(posted.lastActivityText, "Last activity call: 2026-12-19 12:00:00 UTC")
        XCTAssertEqual(posted.activityHelpText, "An activity call does not confirm delivery or Slack state")

        let noCall = makePresentation(enabledState())
        XCTAssertEqual(noCall.nativeCallIndicator, .inactive)
        XCTAssertEqual(noCall.lastActivityText, "No activity call yet")

        var suppressedState = enabledState()
        suppressedState.lastNativeActionResult = .suppressed(reason: "manual suppression")
        let suppressed = makePresentation(suppressedState)
        XCTAssertEqual(suppressed.nativeCallIndicator, .inactive)
        XCTAssertEqual(suppressed.lastActivityText, "Last activity result: manual suppression")
        XCTAssertEqual(suppressed.activityHelpText, "An activity call does not confirm delivery or Slack state")
    }

    func testStatusIndicatorDescribesScheduleAndAllCardFactsWithoutConnectivityClaims() throws {
        var state = EngineState(
            settings: try appTestSettings(
                dailyPause: try appTestPause(),
                weekends: true,
                host: "vpn.internal.example"
            )
        )
        state.lastNativeActionResult = .posted(at: appTestDate())
        state.lastVPNCompletion = ServiceCompletion(
            token: appTestToken(),
            exitStatus: 2,
            failureReason: "ping failed"
        )
        state.persistenceError = .saveFailed("disk full")
        state.sleepPreventionError = .startFailed("sleep start")
        state.vpnError = .exited(status: 2, reason: "VPN exited")
        let cleanup = ProcessCleanupIssue(
            token: appTestToken(resource: .sleepPrevention),
            resource: .sleepPrevention,
            outcome: .collected,
            exitStatus: 9,
            reason: "sleep cleanup failed"
        )

        let presentation = makePresentation(state, cleanupIssues: [.sleepPrevention: cleanup])

        XCTAssertTrue(presentation.scheduleText.contains("22:00"))
        XCTAssertTrue(presentation.scheduleText.contains("02:00"))
        XCTAssertTrue(presentation.scheduleText.localizedCaseInsensitiveContains("weekend"))
        XCTAssertTrue(presentation.scheduleText.localizedCaseInsensitiveContains("daily"))
        XCTAssertEqual(presentation.lastActivityText, "Last activity call: 2026-12-19 12:00:00 UTC")
        XCTAssertEqual(presentation.activityHelpText, "An activity call does not confirm delivery or Slack state")
        XCTAssertEqual(presentation.vpnCompletionText, "Last ping failure: ping failed")
        XCTAssertEqual(presentation.persistenceText, "Settings save failed: disk full")
        XCTAssertEqual(presentation.cleanupTextByResource[.sleepPrevention], "sleep cleanup failed")
        XCTAssertTrue(presentation.sleepText.contains("sleep start"))
        XCTAssertTrue(presentation.vpnText.contains("VPN exited"))
        for text in [presentation.sleepText, presentation.vpnText, presentation.vpnCompletionText] {
            XCTAssertFalse(text.contains("connected"))
            XCTAssertFalse(text.contains("authenticated"))
            XCTAssertFalse(text.contains("Slack active"))
        }

        state.lastVPNCompletion = ServiceCompletion(token: appTestToken(), exitStatus: 0, failureReason: nil)
        XCTAssertEqual(makePresentation(state).vpnCompletionText, "Last ping exit: 0")
    }

    func testMixedStatesFollowIndicatorPrecedenceAndRetainErrorText() throws {
        var state = enabledState()
        state.activityPauseReasons = [.dailySlackInterval]
        state.nativeActionError = .nativeFailure("post failed")
        state.persistenceError = .saveFailed("disk full")
        state.lastNativeActionResult = .posted(at: appTestDate())

        let realError = makePresentation(state)
        XCTAssertEqual(realError.statusIndicator, .error)
        XCTAssertEqual(realError.nativeCallIndicator, .error)
        XCTAssertTrue(realError.activityText.contains("post failed"))
        XCTAssertTrue(realError.persistenceText.contains("disk full"))

        state.nativeActionError = nil
        state.persistenceError = nil
        let paused = makePresentation(state)
        XCTAssertEqual(paused.statusIndicator, .paused)
        XCTAssertEqual(paused.nativeCallIndicator, .inactive)

        state.activityPauseReasons = []
        state.persistenceError = nil
        let enabled = makePresentation(state)
        XCTAssertEqual(enabled.statusIndicator, .enabled)
        XCTAssertEqual(enabled.nativeCallIndicator, .recent)

        state.settings = try appTestSettings(isEnabled: false)
        state.nativeActionError = .nativeFailure("disabled failure")
        state.persistenceError = .saveFailed("disabled save failed")
        let disabled = makePresentation(state)
        XCTAssertEqual(disabled.statusIndicator, .disabled)
        XCTAssertEqual(disabled.nativeCallIndicator, .inactive)
        XCTAssertTrue(disabled.activityText.contains("disabled failure"))
        XCTAssertTrue(disabled.persistenceText.contains("disabled save failed"))

        state.isShutdown = true
        let shutdown = makePresentation(state)
        XCTAssertEqual(shutdown.statusIndicator, .disabled)
        XCTAssertEqual(shutdown.nativeCallIndicator, .inactive)
        XCTAssertTrue(shutdown.activityText.contains("disabled failure"))
        XCTAssertTrue(shutdown.persistenceText.contains("disabled save failed"))
    }
}
