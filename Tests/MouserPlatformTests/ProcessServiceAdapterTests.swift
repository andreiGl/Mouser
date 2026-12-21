import Foundation
import XCTest
@testable import MouserCore
@testable import MouserPlatform

private final class SleepServiceCompletionProbe: SleepPreventionService, @unchecked Sendable {
    private let inner: SleepProcessService
    private let receiver: RecordingMainActorCompletionReceiver

    init(inner: SleepProcessService, receiver: RecordingMainActorCompletionReceiver) {
        self.inner = inner
        self.receiver = receiver
    }

    func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        try inner.start(token: token) { result in
            MainActor.assumeIsolated {
                self.receiver.receive(result)
                completion(result)
            }
        }
    }

    func stop(token: GenerationToken) {
        inner.stop(token: token)
    }
}

@MainActor
final class ProcessServiceAdapterTests: XCTestCase {
    private func makeVPN(
        output: ProcessOutputConfiguration = .nullDevice
    ) -> (ProcessHarness, VPNProcessService, ProcessCleanupIssueObserver) {
        let process = ProcessHarness(outputConfiguration: output)
        let observer = ProcessCleanupIssueObserver()
        let service = VPNProcessService(
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: MainActorServiceCompletionDelivery()
        )
        return (process, service, observer)
    }

    private func makeReceiver() -> RecordingMainActorCompletionReceiver {
        RecordingMainActorCompletionReceiver()
    }

    private func completionHandler(
        _ receiver: RecordingMainActorCompletionReceiver
    ) -> @Sendable (ServiceCompletion) -> Void {
        { completion in
            MainActor.assumeIsolated {
                receiver.receive(completion)
            }
        }
    }

    private func platformToken(
        _ coreToken: GenerationToken
    ) -> OperationToken {
        OperationToken(ownerID: coreToken.ownerID, generation: coreToken.operationID)
    }

    func testSleepStartUsesCaffeinateDIMSAndInjectedAppPID() throws {
        let process = ProcessHarness()
        let observer = ProcessCleanupIssueObserver()
        let service = SleepProcessService(
            appProcessID: 5150,
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: MainActorServiceCompletionDelivery()
        )
        let token = process.makeCoreToken(resource: .sleepPrevention)

        try service.start(token: token, completion: completionHandler(makeReceiver()))

        let start = try XCTUnwrap(process.recordingManager.starts.last)
        XCTAssertEqual(start.request.executablePath, "/usr/bin/caffeinate")
        XCTAssertEqual(start.request.arguments, ["-dims", "-w", "5150"])
        XCTAssertNil(start.request.timeout)
        XCTAssertEqual(start.token, platformToken(token))
    }

    func testVPNStartUsesExactPingArgumentsAndFiveSecondTimeout() throws {
        let (process, service, _) = makeVPN()
        let token = process.makeCoreToken()

        try service.start(host: "192.0.2.1", token: token, completion: completionHandler(makeReceiver()))

        let start = try XCTUnwrap(process.recordingManager.starts.last)
        XCTAssertEqual(start.request.executablePath, "/sbin/ping")
        XCTAssertEqual(start.request.arguments, ["-c", "1", "-t", "3", "192.0.2.1"])
        XCTAssertEqual(start.request.timeout, 5)
        XCTAssertEqual(start.request.terminationTimeout, 5)
    }

    func testInvalidVPNHostThrowsBeforeRunnerStart() {
        let (process, service, _) = makeVPN()

        XCTAssertThrowsError(
            try service.start(
                host: "vpn\u{0}internal",
                token: process.makeCoreToken(),
                completion: completionHandler(makeReceiver())
            )
        ) { error in
            XCTAssertEqual(error as? ProcessRequestError, .invalidVPNHost)
        }
        XCTAssertEqual(process.recordingManager.starts.count, 0)
        XCTAssertEqual(process.backend.children.count, 0)
    }

    func testPlatformTokenMapsBackToExactFullCoreToken() async throws {
        let (process, service, _) = makeVPN()
        let coreToken = process.makeCoreToken(resource: .vpn, generation: 23, operationID: 91)
        let receiver = makeReceiver()
        let delivered = expectation(description: "Mapped completion")
        receiver.onCompletion = { delivered.fulfill() }
        try service.start(host: "vpn.internal", token: coreToken, completion: completionHandler(receiver))

        process.recordingManager.emit(
            ProcessTermination(token: platformToken(coreToken), exitStatus: 0, failureReason: nil)
        )
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.completions, [ServiceCompletion(token: coreToken, exitStatus: 0, failureReason: nil)])
    }

    func testConsumedRegistrationReplayEmitsNoSecondCompletion() async throws {
        let (process, service, _) = makeVPN()
        let coreToken = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "One completion")
        receiver.onCompletion = { delivered.fulfill() }
        try service.start(host: "vpn.internal", token: coreToken, completion: completionHandler(receiver))
        let termination = ProcessTermination(token: platformToken(coreToken), exitStatus: 0, failureReason: nil)

        process.recordingManager.emit(termination)
        await fulfillment(of: [delivered], timeout: 1)
        process.recordingManager.emit(termination)
        await process.drainAsync()

        XCTAssertEqual(receiver.completions.count, 1)
    }

    func testProcessTerminationPublicInitializerRetainsExistingArgumentOrderAndDefaults() {
        let token = OperationToken(ownerID: UUID(), generation: 7)
        let original = ProcessTermination(token: token, exitStatus: 2, failureReason: "status 2")
        let full = ProcessTermination(
            token: token,
            exitStatus: nil,
            failureReason: "unknown",
            collectionOutcome: .unresolved,
            cleanupIssueReason: "collection failed"
        )

        XCTAssertEqual(original.token, token)
        XCTAssertEqual(original.exitStatus, 2)
        XCTAssertEqual(original.failureReason, "status 2")
        XCTAssertEqual(original.collectionOutcome, .collected)
        XCTAssertNil(original.cleanupIssueReason)
        XCTAssertEqual(full.collectionOutcome, .unresolved)
        XCTAssertEqual(full.cleanupIssueReason, "collection failed")
    }

    func testCleanupIssueReplayUsesFullTokenForDeduplicationRegardlessOfReason() async throws {
        let (process, service, observer) = makeVPN()
        let coreToken = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "Original completion")
        receiver.onCompletion = { delivered.fulfill() }
        var issueChanges = 0
        observer.issuesDidChange = { issueChanges += 1 }
        try service.start(host: "vpn.internal", token: coreToken, completion: completionHandler(receiver))

        process.recordingManager.emit(
            ProcessTermination(
                token: platformToken(coreToken), exitStatus: nil, failureReason: "first",
                collectionOutcome: .unresolved, cleanupIssueReason: "first"
            )
        )
        await fulfillment(of: [delivered], timeout: 1)
        process.recordingManager.emit(
            ProcessTermination(
                token: platformToken(coreToken), exitStatus: nil, failureReason: "second",
                collectionOutcome: .unresolved, cleanupIssueReason: "second"
            )
        )
        await process.drainAsync()

        XCTAssertEqual(issueChanges, 1)
        XCTAssertEqual(observer.issue(for: .vpn)?.token, coreToken)
        XCTAssertEqual(receiver.completions.count, 1)
    }

    func testNormalExitMapsToCurrentFullTokenCompletion() async throws {
        let (process, service, _) = makeVPN()
        let token = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "Normal completion")
        receiver.onCompletion = { delivered.fulfill() }
        try service.start(host: "vpn.internal", token: token, completion: completionHandler(receiver))

        process.recordingManager.emit(
            ProcessTermination(token: platformToken(token), exitStatus: 0, failureReason: nil)
        )
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.completions.first?.exitStatus, 0)
        XCTAssertNil(receiver.completions.first?.failureReason)
    }

    func testNonzeroPingExitIsFactualAndNotAnAuthenticationResult() async throws {
        let (process, service, observer) = makeVPN()
        let token = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "Nonzero completion")
        receiver.onCompletion = { delivered.fulfill() }
        try service.start(host: "vpn.internal", token: token, completion: completionHandler(receiver))

        process.recordingManager.emit(
            ProcessTermination(token: platformToken(token), exitStatus: 2, failureReason: nil)
        )
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.completions.first?.exitStatus, 2)
        XCTAssertNil(receiver.completions.first?.failureReason)
        XCTAssertNil(observer.issue(for: .vpn))
    }

    func testAbnormalExitMapsStatusReasonAndFullToken() async throws {
        let (process, service, observer) = makeVPN()
        let token = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "Abnormal completion")
        receiver.onCompletion = { delivered.fulfill() }
        try service.start(host: "vpn.internal", token: token, completion: completionHandler(receiver))

        process.recordingManager.emit(
            ProcessTermination(
                token: platformToken(token), exitStatus: nil, failureReason: "reader failed",
                collectionOutcome: .collected, cleanupIssueReason: "reader failed"
            )
        )
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.completions.first?.token, token)
        XCTAssertNil(receiver.completions.first?.exitStatus)
        XCTAssertEqual(receiver.completions.first?.failureReason, "reader failed")
        XCTAssertEqual(observer.issue(for: .vpn)?.outcome, .collected)
    }

    func testRealQueuedHandoffRunsOnMainActorAfterStartReturns() async throws {
        let (process, service, _) = makeVPN()
        process.backend.exitDuringRun = true
        let token = process.makeCoreToken()
        let receiver = makeReceiver()
        let delivered = expectation(description: "Queued main completion")
        receiver.onCompletion = { delivered.fulfill() }
        receiver.startReturned = false

        try service.start(host: "vpn.internal", token: token, completion: completionHandler(receiver))
        receiver.startReturned = true
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.mainThreadFlags, [true])
        XCTAssertEqual(receiver.startReturnedFlags, [true])
    }

    func testImmediateRunnerTerminationCannotPrecedeAdapterRegistration() async throws {
        let runner = GatedStartProcessManager()
        let observer = ProcessCleanupIssueObserver()
        let delivery = MainActorServiceCompletionDelivery()
        let sleep = SleepProcessService(
            appProcessID: 5150,
            processManager: runner,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let vpn = VPNProcessService(
            processManager: runner,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let scheduler = PlatformFakeTimerScheduler()
        let native = PlatformFakeNativeEffects()
        let store = ReplacementSettingsStore()
        let receiver = makeReceiver()
        let probe = SleepServiceCompletionProbe(inner: sleep, receiver: receiver)
        let engine = MouserEngine(
            settingsStore: store,
            timeProvider: scheduler,
            timerScheduler: scheduler,
            pauseEvaluator: SlackPauseEvaluator(),
            nativeGate: native,
            userActivity: native,
            nativeActivity: native,
            sleepService: probe,
            vpnService: vpn
        )
        let delivered = expectation(description: "Gated early exit handled")
        var activeAtCompletion: [Bool] = []
        receiver.onCompletion = {
            activeAtCompletion.append(engine.state.sleepPreventionActive)
            delivered.fulfill()
        }
        let settings = try MouserSettings(
            isEnabled: true,
            nativeIdleThreshold: nil,
            dailySlackPause: nil,
            slackOffWeekends: false,
            vpnHost: nil
        )

        runner.emitTerminationDuringStart()
        engine.apply(settings: settings)
        receiver.startReturned = true
        await fulfillment(of: [delivered, runner.terminationReturned], timeout: 1)

        runner.replayTermination()
        let replayDrained = expectation(description: "Replay handoff drained")
        DispatchQueue.main.async {
            replayDrained.fulfill()
        }
        await fulfillment(of: [replayDrained], timeout: 1)

        let completion = try XCTUnwrap(receiver.completions.first)
        XCTAssertEqual(runner.terminationPhase, .afterRunReturnBeforeServiceReturn)
        XCTAssertEqual(receiver.mainThreadFlags, [true])
        XCTAssertEqual(receiver.startReturnedFlags, [true])
        XCTAssertEqual(receiver.completions.count, 1)
        XCTAssertEqual(completion.token.resource, .sleepPrevention)
        XCTAssertEqual(completion.exitStatus, 0)
        XCTAssertEqual(
            runner.registeredToken,
            OperationToken(ownerID: completion.token.ownerID, generation: completion.token.operationID)
        )
        XCTAssertEqual(activeAtCompletion, [true])
        XCTAssertFalse(engine.state.sleepPreventionActive)
        guard case .exited(let status, _) = engine.state.sleepPreventionError else {
            return XCTFail("Core did not consume the queued completion")
        }
        XCTAssertEqual(status, 0)
    }

    func testLaunchFailureRemovesRegistrationAndReturnsSynchronousError() async {
        let (process, service, observer) = makeVPN()
        process.backend.runError = PlatformTestError("launch failed")
        let receiver = makeReceiver()
        let token = process.makeCoreToken()

        XCTAssertThrowsError(
            try service.start(host: "vpn.internal", token: token, completion: completionHandler(receiver))
        )
        process.recordingManager.emit(
            ProcessTermination(token: platformToken(token), exitStatus: 0, failureReason: nil)
        )
        await process.drainAsync()

        XCTAssertEqual(receiver.completions.count, 0)
        XCTAssertNil(observer.issue(for: .vpn))
    }

    func testStartDuringLiveResourceOperationRejectsResourceBusy() throws {
        let (process, service, _) = makeVPN()
        let first = process.makeCoreToken(operationID: 10)
        let second = process.makeCoreToken(operationID: 11)
        try service.start(host: "vpn.internal", token: first, completion: completionHandler(makeReceiver()))

        XCTAssertThrowsError(
            try service.start(host: "vpn.internal", token: second, completion: completionHandler(makeReceiver()))
        ) { error in
            XCTAssertEqual(error as? ProcessServiceStartError, .resourceBusy(resource: .vpn, activeToken: first))
        }
        XCTAssertEqual(process.recordingManager.starts.count, 1)
    }

    func testStartDuringCleanupThrowsDistinctCleanupPendingAndStartsNoProcess() async throws {
        let (process, service, _) = makeVPN(output: .capture(retainedByteLimit: 16, readerCloseTimeout: 0.1))
        let first = process.makeCoreToken(operationID: 10)
        let second = process.makeCoreToken(operationID: 11)
        try service.start(host: "vpn.internal", token: first, completion: completionHandler(makeReceiver()))
        service.stop(token: first)

        XCTAssertThrowsError(
            try service.start(host: "vpn.internal", token: second, completion: completionHandler(makeReceiver()))
        ) { error in
            XCTAssertEqual(error as? ProcessServiceStartError, .cleanupPending(resource: .vpn, pendingToken: first))
        }
        let child = try XCTUnwrap(process.backend.latestChild)
        process.backend.fireTermination(child)
        await process.drainAsync()
        XCTAssertThrowsError(
            try service.start(host: "vpn.internal", token: second, completion: completionHandler(makeReceiver()))
        )
        XCTAssertEqual(process.recordingManager.starts.count, 1)
        XCTAssertEqual(process.backend.children.count, 1)

        let output = try XCTUnwrap(child.outputOwner)
        output.complete(stream: .standardOutput)
        output.complete(stream: .standardError)
        await process.drainAsync()
    }

    func testCleanupIssueUsesOriginalFullTokenResourceOutcomeAndReason() async throws {
        let (process, service, observer) = makeVPN()
        let token = process.makeCoreToken(resource: .vpn, generation: 31, operationID: 77)
        try service.start(host: "vpn.internal", token: token, completion: completionHandler(makeReceiver()))
        let changed = expectation(description: "Issue retained")
        observer.issuesDidChange = { changed.fulfill() }

        process.recordingManager.emit(
            ProcessTermination(
                token: platformToken(token), exitStatus: 137, failureReason: "signal failed",
                collectionOutcome: .collected, cleanupIssueReason: "signal failed"
            )
        )
        await fulfillment(of: [changed], timeout: 1)

        let issue = try XCTUnwrap(observer.issue(for: .vpn))
        XCTAssertEqual(issue.token, token)
        XCTAssertEqual(issue.resource, .vpn)
        XCTAssertEqual(issue.outcome, .collected)
        XCTAssertEqual(issue.exitStatus, 137)
        XCTAssertEqual(issue.reason, "signal failed")
    }

    func testOldCleanupIssueStaysVisibleWhileTheReplacementStartsOnce() async throws {
        let harness = PlatformEngineHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        let oldToken = try XCTUnwrap(harness.process.recordingManager.starts.last?.token)
        harness.engine.apply(settings: try harness.settings(host: "192.0.2.1"))
        let saveCount = harness.store.savedSettings.count
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
        let changed = expectation(description: "Old issue")
        harness.observer.issuesDidChange = { changed.fulfill() }

        harness.process.recordingManager.emit(
            ProcessTermination(
                token: oldToken, exitStatus: nil, failureReason: "old cleanup issue",
                collectionOutcome: .collected, cleanupIssueReason: "old cleanup issue"
            )
        )
        await fulfillment(of: [changed], timeout: 1)

        XCTAssertEqual(harness.process.recordingManager.starts.last?.request.arguments.last, "192.0.2.1")
        XCTAssertNil(harness.engine.state.vpnError)
        XCTAssertEqual(harness.store.savedSettings.count, saveCount)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertEqual(harness.observer.issue(for: .vpn)?.token.operationID, oldToken.generation)
    }

    func testCleanupIssueReplayDoesNotEmitAnotherObservation() async throws {
        let (process, service, observer) = makeVPN()
        let token = process.makeCoreToken()
        try service.start(host: "vpn.internal", token: token, completion: completionHandler(makeReceiver()))
        var count = 0
        let changed = expectation(description: "First issue")
        observer.issuesDidChange = {
            count += 1
            changed.fulfill()
        }
        let termination = ProcessTermination(
            token: platformToken(token), exitStatus: nil, failureReason: "fault",
            collectionOutcome: .unresolved, cleanupIssueReason: "fault"
        )

        process.recordingManager.emit(termination)
        await fulfillment(of: [changed], timeout: 1)
        process.recordingManager.emit(termination)
        process.recordingManager.emit(termination)
        await process.drainAsync()

        XCTAssertEqual(count, 1)
    }

    func testSleepAndVPNCleanupAdmissionAreIndependent() throws {
        let process = ProcessHarness()
        let observer = ProcessCleanupIssueObserver()
        let delivery = MainActorServiceCompletionDelivery()
        let sleep = SleepProcessService(
            appProcessID: 5150,
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let vpn = VPNProcessService(
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let sleepA = process.makeCoreToken(resource: .sleepPrevention, operationID: 20)
        let sleepB = process.makeCoreToken(resource: .sleepPrevention, operationID: 21)
        let vpnA = process.makeCoreToken(resource: .vpn, operationID: 23)
        try sleep.start(token: sleepA, completion: completionHandler(makeReceiver()))
        sleep.stop(token: sleepA)

        try vpn.start(host: "other.internal", token: vpnA, completion: completionHandler(makeReceiver()))

        XCTAssertThrowsError(try sleep.start(token: sleepB, completion: completionHandler(makeReceiver())))
        XCTAssertEqual(process.recordingManager.stopTokens, [platformToken(sleepA)])
        XCTAssertEqual(process.recordingManager.starts.count, 2)
    }

    func testIssueDeliveryChangesNoPreferencesNativeActivityOrSleepService() async throws {
        let harness = PlatformEngineHarness()
        harness.engine.apply(settings: try harness.settings())
        let token = try XCTUnwrap(harness.process.recordingManager.starts.last?.token)
        harness.engine.apply(settings: try harness.settings(host: "192.0.2.1"))
        let savedCount = harness.store.savedSettings.count
        let nativePosts = harness.native.postCount
        let state = harness.engine.state
        let changed = expectation(description: "Issue only")
        harness.observer.issuesDidChange = { changed.fulfill() }

        harness.process.recordingManager.emit(
            ProcessTermination(
                token: token, exitStatus: nil, failureReason: "reader issue",
                collectionOutcome: .collected, cleanupIssueReason: "reader issue"
            )
        )
        await fulfillment(of: [changed], timeout: 1)

        XCTAssertEqual(harness.store.savedSettings.count, savedCount)
        XCTAssertEqual(harness.native.postCount, nativePosts)
        XCTAssertEqual(harness.engine.state.settings, state.settings)
        XCTAssertEqual(harness.engine.state.nativeEvaluationSequence, state.nativeEvaluationSequence)
        XCTAssertEqual(harness.engine.state.nativeGeneration, state.nativeGeneration)
        XCTAssertEqual(harness.engine.state.sleepGeneration, state.sleepGeneration)
        XCTAssertTrue(harness.engine.state.sleepPreventionActive)
    }
}
