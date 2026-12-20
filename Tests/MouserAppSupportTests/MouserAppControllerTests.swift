import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class MouserAppControllerTests: XCTestCase {
    func testRestoreStartsOneWakeObserverAndRendersWithoutAccessRequest() {
        let harness = ControllerHarness()

        harness.controller.start()
        harness.controller.start()

        XCTAssertEqual(harness.engine.restoreCount, 1)
        XCTAssertEqual(harness.wake.startCount, 1)
        XCTAssertEqual(harness.log.values, ["restore", "wakeStart", "render"])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.urlOpener.openedURLs, [])
    }

    func testEnableWithAccessPreflightsOnceDoesNotRequestAndRendersAfterEngine() {
        let harness = ControllerHarness(preflightResults: [true])

        harness.controller.enable()

        XCTAssertEqual(harness.log.values, ["preflight", "setEnabled(true)", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [true])
        XCTAssertEqual(harness.urlOpener.openedURLs, [])
    }

    func testEnableWhenDeniedRequestsOnceAndSavesIntentForEitherRequestResult() {
        for requestResult in [false, true] {
            let harness = ControllerHarness(preflightResults: [false], requestResult: requestResult)

            harness.controller.enable()

            XCTAssertEqual(harness.log.values, ["preflight", "request", "setEnabled(true)", "render"])
            XCTAssertEqual(harness.engine.enabledValues, [true])
            XCTAssertTrue(harness.engine.state.settings.isEnabled)
            let expected = requestResult ? "Event access request result: granted" : "Event access request result: denied"
            XCTAssertEqual(harness.menuBarView.renderedPresentation?.eventAccessText, expected)
        }
    }

    func testDisableCallsOnlySetEnabledFalseAndRenders() throws {
        let harness = ControllerHarness(settings: try appTestSettings())

        harness.controller.disable()

        XCTAssertEqual(harness.log.values, ["setEnabled(false)", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [false])
        XCTAssertEqual(harness.engine.appliedSettings, [])
    }

    private func assertIntent(
        _ harness: ControllerHarness,
        expectedEnabled: Bool,
        expectedShutdown: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let enable = harness.menuBarView.enableMenuItem
        let disable = harness.menuBarView.disableMenuItem
        XCTAssertEqual(enable?.isHidden, false, file: file, line: line)
        XCTAssertEqual(disable?.isHidden, false, file: file, line: line)
        XCTAssertEqual(enable?.state, expectedEnabled ? .on : .off, file: file, line: line)
        XCTAssertEqual(disable?.state, expectedEnabled ? .off : .on, file: file, line: line)
        XCTAssertEqual(enable?.isEnabled, expectedShutdown ? false : !expectedEnabled, file: file, line: line)
        XCTAssertEqual(disable?.isEnabled, expectedShutdown ? false : expectedEnabled, file: file, line: line)
    }

    func testMenuEnableDisableAvailabilityAndCheckStateMatchIntentFailuresAndShutdown() throws {
        let disabled = ControllerHarness()
        disabled.controller.render()
        assertIntent(disabled, expectedEnabled: false)

        let enabled = ControllerHarness(settings: try appTestSettings())
        enabled.controller.render()
        assertIntent(enabled, expectedEnabled: true)
        XCTAssertNotEqual(enabled.menuBarView.renderedPresentation?.activityText, "Mouser is running")

        let denied = ControllerHarness(settings: try appTestSettings())
        denied.engine.state.nativeActionError = .permissionDenied
        denied.controller.render()
        assertIntent(denied, expectedEnabled: true)

        let nativeFailure = ControllerHarness(settings: try appTestSettings())
        nativeFailure.engine.state.nativeActionError = .nativeFailure("post failed")
        nativeFailure.controller.render()
        assertIntent(nativeFailure, expectedEnabled: true)

        let processFailure = ControllerHarness(settings: try appTestSettings())
        processFailure.cleanupIssues.record(
            ProcessCleanupIssue(
                token: appTestToken(resource: .vpn),
                resource: .vpn,
                outcome: .unresolved,
                exitStatus: nil,
                reason: "collection failed"
            )
        )
        processFailure.controller.render()
        assertIntent(processFailure, expectedEnabled: true)

        let saveFailure = ControllerHarness(settings: try appTestSettings())
        saveFailure.engine.state.persistenceError = .saveFailed("save failed")
        saveFailure.controller.render()
        assertIntent(saveFailure, expectedEnabled: true)

        let loadFailure = ControllerHarness()
        loadFailure.engine.state.persistenceError = .loadFailed("load failed")
        loadFailure.controller.render()
        assertIntent(loadFailure, expectedEnabled: false)

        enabled.controller.quit()
        enabled.controller.render()
        assertIntent(enabled, expectedEnabled: true, expectedShutdown: true)
        disabled.controller.quit()
        disabled.controller.render()
        assertIntent(disabled, expectedEnabled: false, expectedShutdown: true)
    }

    func testStandalonePermissionActionRequestsOnceWithoutEnablingOrOpeningPane() {
        for result in [false, true] {
            let harness = ControllerHarness(requestResult: result)

            harness.controller.requestPermissionAccess()

            XCTAssertEqual(harness.log.values, ["request", "render"])
            XCTAssertEqual(harness.engine.enabledValues, [])
            XCTAssertEqual(harness.engine.appliedSettings, [])
            XCTAssertEqual(harness.urlOpener.openedURLs, [])
            let expected = result ? "Event access request result: granted" : "Event access request result: denied"
            XCTAssertEqual(harness.menuBarView.renderedPresentation?.eventAccessText, expected)
        }
    }

    func testCheckEventAccessUsesOnlyPreflight() {
        for result in [false, true] {
            let harness = ControllerHarness(preflightResults: [result])

            harness.controller.checkEventAccess()

            XCTAssertEqual(harness.log.values, ["preflight", "render"])
            XCTAssertEqual(harness.engine.enabledValues, [])
            XCTAssertEqual(harness.urlOpener.openedURLs, [])
        }
    }

    func testPrivacySettingsUsesExactURLOnceWithoutAccessOrEngineChanges() {
        let harness = ControllerHarness()

        harness.controller.openPrivacySettings()

        XCTAssertEqual(
            harness.urlOpener.openedURLs.map(\.absoluteString),
            ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        )
        XCTAssertEqual(harness.log.values, ["open", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertNil(harness.menuBarView.privacySettingsFailureText)
    }

    func testAuthorProfileUsesExactURLWithoutEngineOrSettingsChanges() {
        let harness = ControllerHarness()

        harness.controller.openAuthorProfile()

        XCTAssertEqual(harness.urlOpener.openedURLs.map(\.absoluteString), ["https://github.com/andreiGl"])
        XCTAssertEqual(harness.log.values, ["open"])
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.restoreCount, 0)
        XCTAssertEqual(harness.engine.reconcileCount, 0)
        XCTAssertNil(harness.menuBarView.privacySettingsFailureText)
    }

    func testPrivacySettingsFailureStoresManualInstructionsInMenuModelWithoutReportingSuccess() {
        let harness = ControllerHarness()
        harness.urlOpener.result = false

        harness.controller.openPrivacySettings()

        let instructions = harness.menuBarView.privacySettingsFailureText ?? ""
        XCTAssertTrue(instructions.contains("Privacy & Security > Accessibility"))
        XCTAssertTrue(instructions.contains("System & App Protection Override"))
        XCTAssertTrue(instructions.contains("You control any security change"))
        XCTAssertFalse(instructions.contains("opened successfully"))
        XCTAssertEqual(harness.log.values, ["open", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [])
    }

    func testRepeatedQuitShutsDownBeforeOneTerminationAndPreservesIntent() throws {
        let harness = ControllerHarness(settings: try appTestSettings())

        harness.controller.quit()
        harness.controller.quit()

        XCTAssertEqual(harness.engine.shutdownCount, 1)
        XCTAssertEqual(harness.wake.teardownCount, 1)
        XCTAssertEqual(harness.log.values, ["shutdown", "wakeTeardown", "terminate"])
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.urlOpener.openedURLs, [])
    }

    func testCleanupIssueNotificationRefreshesWithoutReconcilingOrStartingWork() {
        let harness = ControllerHarness(settings: .initial)

        harness.cleanupIssues.issuesDidChange?()

        XCTAssertNotNil(harness.cleanupIssues.issuesDidChange)
        XCTAssertEqual(harness.log.values, ["render"])
        XCTAssertEqual(harness.engine.restoreCount, 0)
        XCTAssertEqual(harness.engine.reconcileCount, 0)
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
    }
}
