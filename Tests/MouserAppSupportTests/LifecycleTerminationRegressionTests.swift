import AppKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class LifecycleTerminationRegressionTests: XCTestCase {
    func testLateCollectionAfterUnresolvedStartsOnlyCurrentVPNRetry() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "a.internal"))
        let childA = try harness.vpnChild()
        harness.process.backend.gatedCollectionProcessIDs = [childA.processID]
        var issueNotificationCount = 0
        harness.observer.issuesDidChange = { issueNotificationCount += 1 }

        harness.engine.apply(settings: try harness.settings(host: "b.internal"))
        let retryB = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        harness.engine.apply(settings: try harness.settings(host: "c.internal"))
        let retryC = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertNotEqual(retryB, retryC)
        XCTAssertEqual(harness.pingStarts(host: "b.internal"), 0)
        XCTAssertEqual(harness.pingStarts(host: "c.internal"), 0)

        harness.process.scheduler.fire(at: 100 + 5_000_000_000)
        await harness.process.drainAsync()
        XCTAssertEqual(harness.observer.issue(for: .vpn)?.outcome, .unresolved)
        XCTAssertEqual(issueNotificationCount, 1)
        let stateAfterUnresolved = harness.engine.state

        harness.process.backend.finishHeldCollection(
            childA,
            result: .collected(exitStatus: 0, failureReason: nil)
        )
        await harness.process.drainAsync()
        XCTAssertEqual(harness.engine.state, stateAfterUnresolved)
        XCTAssertNil(harness.observer.issue(for: .vpn), "Late clean collection must clear the issue.")
        XCTAssertEqual(issueNotificationCount, 2)
        XCTAssertEqual(harness.pingStarts(host: "b.internal"), 0)
        XCTAssertEqual(harness.pingStarts(host: "c.internal"), 0)

        await harness.advance(60)

        XCTAssertEqual(harness.pingStarts(host: "b.internal"), 0)
        XCTAssertEqual(
            harness.pingStarts(host: "c.internal"),
            1,
            "Late collection must release the registration so the current host retry can start."
        )
        XCTAssertEqual(issueNotificationCount, 2)

        harness.engine.shutdown()
        await harness.process.drainAsync()
    }

    func testLateCollectionDoesNotReplayCompletionOrShutdownWaiters() async throws {
        let process = LifecycleProcessHarness()
        let observer = ProcessCleanupIssueObserver()
        let service = VPNProcessService(
            processManager: process.manager,
            issueObserver: observer,
            completionDelivery: MainActorServiceCompletionDelivery()
        )
        let token = appTestToken()
        let probe = ServiceCompletionProbe(log: AppEventLog())
        let shutdownCounter = AppEventCounter()
        var issueNotificationCount = 0
        observer.issuesDidChange = { issueNotificationCount += 1 }
        try service.start(host: "a.internal", token: token) { completion in
            MainActor.assumeIsolated {
                probe.receive(completion)
            }
        }
        probe.startReturned = true
        let child = try XCTUnwrap(process.backend.latestChild)
        process.backend.gatedCollectionProcessIDs = [child.processID]
        service.stop(token: token)
        service.waitForShutdown { shutdownCounter.increment() }
        service.waitForShutdown { shutdownCounter.increment() }

        process.scheduler.fire(at: 100 + 5_000_000_000)
        await process.drainAsync()

        XCTAssertEqual(probe.completions.count, 1)
        XCTAssertEqual(probe.startReturnedFlags, [true])
        XCTAssertEqual(observer.issue(for: .vpn)?.outcome, .unresolved)
        XCTAssertEqual(issueNotificationCount, 1)
        XCTAssertEqual(shutdownCounter.value, 2)

        process.backend.finishHeldCollection(child)
        await process.drainAsync()

        XCTAssertEqual(probe.completions.count, 1)
        XCTAssertEqual(issueNotificationCount, 2)
        XCTAssertEqual(shutdownCounter.value, 2)
    }

    func testQuitWaitsForControlledChildCollectionBeforeOneTermination() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        let vpnChild = try harness.vpnChild()
        harness.process.backend.gatedCollectionProcessIDs = [vpnChild.processID]

        harness.controller.quit()
        await harness.process.drainAsync()

        XCTAssertTrue(
            harness.process.backend.collectionChildren.contains { $0 === vpnChild },
            "The real manager must reach the held VPN collection."
        )
        XCTAssertEqual(
            harness.terminationCount,
            0,
            "Application termination must wait for controlled child collection."
        )
        XCTAssertNotNil(
            harness.cleanupIssues.issuesDidChange,
            "Cleanup issue observation must remain active during the shutdown wait."
        )

        harness.process.backend.finishHeldCollection(vpnChild)
        await harness.process.drainAsync()
        harness.controller.quit()

        XCTAssertEqual(harness.terminationCount, 1)
        XCTAssertEqual(harness.wake.teardownCount, 1)
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
    }

    func testSaveDuringPendingQuitDoesNotWriteOrReportSuccess() async throws {
        let harness = LifecycleIntegrationHarness()
        let originalSettings = try harness.settings(host: "original.internal")
        harness.engine.apply(settings: originalSettings)
        let vpnChild = try harness.vpnChild()
        harness.process.backend.gatedCollectionProcessIDs = [vpnChild.processID]

        harness.controller.quit()
        await harness.process.drainAsync()

        XCTAssertTrue(harness.engine.state.isShutdown)
        XCTAssertEqual(harness.terminationCount, 0)
        let popover = harness.popover
        popover.showSettings()
        popover.loadCurrentSettings()
        popover.vpnHostField.stringValue = "replacement.internal"
        let initialSize = popover.preferredContentSize
        var callbackSizes: [NSSize] = []
        var callbackStatuses: [String] = []
        popover.onPreferredContentSizeChange = { size in
            callbackSizes.append(size)
            callbackStatuses.append(popover.saveStatusLabel.stringValue)
        }
        let savedWritesBeforeSave = harness.store.savedSettings
        let savedEnabledBeforeSave = try XCTUnwrap(savedWritesBeforeSave.last).isEnabled
        let settingsBeforeSave = harness.engine.state.settings
        XCTAssertEqual(savedWritesBeforeSave, [originalSettings])
        XCTAssertTrue(savedEnabledBeforeSave)
        XCTAssertEqual(settingsBeforeSave, originalSettings)
        XCTAssertEqual(popover.selectedSection, .settings)

        popover.save()

        XCTAssertEqual(harness.store.savedSettings, savedWritesBeforeSave)
        XCTAssertEqual(harness.store.savedSettings.last?.isEnabled, savedEnabledBeforeSave)
        XCTAssertEqual(harness.engine.state.settings, settingsBeforeSave)
        XCTAssertEqual(harness.engine.state.settings.isEnabled, savedEnabledBeforeSave)
        XCTAssertEqual(popover.selectedSection, .settings)
        XCTAssertFalse(popover.saveStatusLabel.stringValue.isEmpty)
        XCTAssertNotEqual(popover.saveStatusLabel.stringValue, "Settings saved")
        XCTAssertEqual(
            popover.saveStatusLabel.stringValue,
            "Settings were not saved because Mouser is shutting down"
        )
        XCTAssertFalse(popover.saveStatusLabel.isHiddenOrHasHiddenAncestor)
        popover.settingsView.layoutSubtreeIfNeeded()
        let expectedSize = NSSize(
            width: 420,
            height: popover.sectionControl.fittingSize.height + popover.settingsView.fittingSize.height + 44
        )
        XCTAssertGreaterThan(expectedSize.height, initialSize.height)
        XCTAssertEqual(popover.preferredContentSize, expectedSize)
        XCTAssertEqual(popover.view.frame.size, expectedSize)
        XCTAssertEqual(callbackSizes.last, expectedSize)
        XCTAssertEqual(callbackStatuses.last, popover.saveStatusLabel.stringValue)

        harness.process.backend.finishHeldCollection(vpnChild)
        await harness.process.drainAsync()
        XCTAssertEqual(harness.terminationCount, 1)
    }

    func testQuitWithNoRegistrationsTerminatesImmediately() {
        let harness = LifecycleIntegrationHarness()

        harness.controller.quit()

        XCTAssertEqual(harness.terminationCount, 1)
        XCTAssertEqual(harness.wake.teardownCount, 1)
        XCTAssertNil(harness.cleanupIssues.issuesDidChange)
        harness.controller.quit()
        XCTAssertEqual(harness.terminationCount, 1)
    }

    func testShutdownWaitIncludesStoppingVPNAfterHostReplacement() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "a.internal"))
        let oldChild = try harness.vpnChild()
        let sleepChild = try XCTUnwrap(
            harness.process.backend.children.first { $0.request?.executablePath == "/usr/bin/caffeinate" }
        )
        harness.process.backend.gatedCollectionProcessIDs = [oldChild.processID]
        harness.engine.apply(settings: try harness.settings(host: "b.internal"))
        let completionCounter = AppEventCounter()

        harness.engine.shutdown { completionCounter.increment() }
        await harness.process.drainAsync()

        XCTAssertFalse(sleepChild.running)
        XCTAssertTrue(oldChild.running)
        XCTAssertEqual(completionCounter.value, 0)

        harness.process.backend.finishHeldCollection(oldChild)
        await harness.process.drainAsync()

        XCTAssertEqual(completionCounter.value, 1)
    }

    func testQuitTerminatesOnceAfterBothRegistrationsReachUnresolvedDeadline() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        let vpnChild = try harness.vpnChild()
        let sleepChild = try XCTUnwrap(
            harness.process.backend.children.first { $0.request?.executablePath == "/usr/bin/caffeinate" }
        )
        harness.process.backend.gatedCollectionProcessIDs = [sleepChild.processID, vpnChild.processID]

        harness.controller.quit()
        await harness.process.drainAsync()
        XCTAssertEqual(harness.terminationCount, 0)
        XCTAssertNotNil(harness.cleanupIssues.issuesDidChange)

        harness.process.scheduler.fire(at: 100 + 5_000_000_000)
        await harness.process.drainAsync()

        XCTAssertEqual(harness.observer.issue(for: .sleepPrevention)?.outcome, .unresolved)
        XCTAssertEqual(harness.observer.issue(for: .vpn)?.outcome, .unresolved)
        XCTAssertEqual(harness.terminationCount, 1)
        XCTAssertEqual(harness.wake.teardownCount, 1)
        XCTAssertNil(harness.cleanupIssues.issuesDidChange)
        harness.controller.quit()
        XCTAssertEqual(harness.terminationCount, 1)
    }

    func testApplicationTerminationRepliesLaterDuringCleanupAndNowAfterCompletion() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        let vpnChild = try harness.vpnChild()
        harness.process.backend.gatedCollectionProcessIDs = [vpnChild.processID]
        let initialReply = harness.controller.applicationShouldTerminate()
        await harness.process.drainAsync()

        XCTAssertEqual(initialReply, .terminateLater)
        XCTAssertEqual(harness.controller.applicationShouldTerminate(), .terminateLater)
        XCTAssertEqual(harness.terminationCount, 0)

        harness.process.backend.finishHeldCollection(vpnChild)
        await harness.process.drainAsync()

        XCTAssertEqual(harness.terminationReplyCount, 1, "AppKit requires one reply after terminateLater.")
        XCTAssertEqual(harness.terminationCount, 0)
        XCTAssertEqual(harness.controller.applicationShouldTerminate(), .terminateNow)
        XCTAssertEqual(harness.terminationReplyCount, 1)
        XCTAssertEqual(harness.wake.teardownCount, 1)
    }

    func testApplicationTerminationWithNothingToCleanUpAnswersNowWithoutAnotherCall() {
        let harness = LifecycleIntegrationHarness()

        XCTAssertEqual(harness.controller.applicationShouldTerminate(), .terminateNow)

        XCTAssertEqual(harness.terminationCount, 0)
        XCTAssertEqual(harness.terminationReplyCount, 0)
    }

    func testApplicationTerminationDuringPendingQuitReceivesTheReply() async throws {
        let harness = LifecycleIntegrationHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        let vpnChild = try harness.vpnChild()
        harness.process.backend.gatedCollectionProcessIDs = [vpnChild.processID]
        harness.controller.quit()
        XCTAssertEqual(harness.controller.applicationShouldTerminate(), .terminateLater)

        harness.process.backend.finishHeldCollection(vpnChild)
        await harness.process.drainAsync()

        XCTAssertEqual(harness.terminationReplyCount, 1)
        XCTAssertEqual(harness.terminationCount, 0)
    }
}
