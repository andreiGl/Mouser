import Darwin
import Foundation
import XCTest
@testable import MouserCore
@testable import MouserPlatform

final class OwnedProcessManagerTests: XCTestCase {
    private let grace: UInt64 = 200_000_000
    private let cleanup: UInt64 = 500_000_000
    private let applicationTimeout: UInt64 = 1_000_000_000

    private func finishReaders(_ harness: ProcessHarness) throws {
        let owner = try XCTUnwrap(harness.backend.latestChild?.outputOwner)
        owner.complete(stream: .standardOutput)
        owner.complete(stream: .standardError)
    }

    func testLaunchFailureClearsReservationClosesOwnedHandlesAndEmitsNothing() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.runError = PlatformTestError("launch failed")
        let token = harness.makeToken()

        XCTAssertThrowsError(try harness.start(token: token) { recorder.record($0) })
        harness.drain()
        harness.backend.runError = nil
        XCTAssertNoThrow(try harness.start(token: token) { recorder.record($0) })
        harness.drain()

        XCTAssertEqual(recorder.values.count, 0)
        XCTAssertEqual(harness.backend.collectionChildren.count, 0)
    }

    func testImmediateSuccessfulExitBeforeStartReturnCompletesOnceAfterBookkeeping() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.exitDuringRun = true

        let token = try harness.start { recorder.record($0) }
        harness.drain()
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.replayTermination(child)
        harness.drain()

        XCTAssertEqual(recorder.values.map(\.token), [token])
        XCTAssertEqual(recorder.values.first?.exitStatus, 0)
    }

    @MainActor
    func testExitAfterRunReturnBeforeServiceStartReturnPreservesRegistrationAndCoreStateOrder() async throws {
        let harness = PlatformEngineHarness()
        harness.process.backend.exitDuringProcessIdentifierRead = true
        let receiver = RecordingMainActorCompletionReceiver()
        let delivered = expectation(description: "Post-run completion")
        receiver.onCompletion = { delivered.fulfill() }
        let token = harness.process.makeCoreToken()
        let service = VPNProcessService(
            processManager: harness.process.recordingManager,
            issueObserver: harness.observer,
            completionDelivery: MainActorServiceCompletionDelivery()
        )

        try service.start(host: "vpn.internal", token: token) { completion in
            MainActor.assumeIsolated {
                receiver.receive(completion)
            }
        }
        receiver.startReturned = true
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(receiver.startReturnedFlags, [true])
        XCTAssertEqual(receiver.completions.first?.token, token)
    }

    func testHandlerCollectorAndReaderOrderingPermutationsProduceOneFinalCompletionAndAtMostOneIssue() throws {
        enum Step {
            case collection
            case standardOutput
            case standardError
        }
        let scenarios: [[Step]] = [
            [.collection, .standardOutput, .standardError],
            [.standardOutput, .collection, .standardError],
            [.standardOutput, .standardError, .collection]
        ]
        for steps in scenarios {
            let harness = ProcessHarness(
                outputConfiguration: .capture(retainedByteLimit: 32, readerCloseTimeout: 0.1)
            )
            let recorder = TerminationRecorder()
            let token = try harness.start { recorder.record($0) }
            let child = try XCTUnwrap(harness.backend.latestChild)
            harness.backend.gatedCollectionProcessIDs = [child.processID]
            harness.backend.fireTermination(child)
            harness.drain()
            for step in steps {
                switch step {
                case .collection:
                    harness.backend.finishHeldCollection(child)
                case .standardOutput:
                    child.outputOwner?.complete(stream: .standardOutput)
                case .standardError:
                    child.outputOwner?.complete(stream: .standardError)
                }
                harness.drain()
            }
            harness.backend.replayTermination(child)
            harness.drain()

            XCTAssertEqual(recorder.values.map(\.token), [token])
            XCTAssertLessThanOrEqual(recorder.values.compactMap(\.cleanupIssueReason).count, 1)
        }
    }

    func testCollectorAWhileGatedDoesNotBlockCollectionBOnAnotherJob() {
        let backend = SystemProcessBackend()
        let enteredA = expectation(description: "Collection job A entered")
        let releaseA = expectation(description: "Release collection job A")
        let finishedA = expectation(description: "Collection job A finished")
        let enteredB = expectation(description: "Collection job B entered")
        let finishedB = expectation(description: "Collection job B finished")

        backend.scheduleCollectionJob {
            enteredA.fulfill()
            _ = XCTWaiter.wait(for: [releaseA], timeout: 2)
            finishedA.fulfill()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [enteredA], timeout: 1), .completed)

        backend.scheduleCollectionJob {
            enteredB.fulfill()
            finishedB.fulfill()
        }
        let independentB = XCTWaiter.wait(for: [enteredB, finishedB], timeout: 1)
        XCTAssertEqual(independentB, .completed, "B must finish while A remains gated")

        releaseA.fulfill()
        XCTAssertEqual(XCTWaiter.wait(for: [finishedA], timeout: 2), .completed)
    }

    func testImmediateNonzeroExitAfterStartReturnMapsStatusOnce() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)

        harness.backend.fireTermination(child, status: 9)
        harness.drain()

        XCTAssertEqual(recorder.values.map(\.token), [token])
        XCTAssertEqual(recorder.values.first?.exitStatus, 9)
    }

    func testStopBeforeNaturalExitStartsOneCleanupAndConsumesOneResult() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)

        harness.manager.stop(token: token)
        harness.backend.fireTermination(child)
        harness.manager.stop(token: token)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals, [FakeSignal(signal: SIGTERM, processID: child.processID)])
        XCTAssertEqual(harness.backend.collectionChildren.count, 1)
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testNaturalExitBeforeStopMakesStopInert() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()

        harness.manager.stop(token: token)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals, [])
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testTimeoutBeforeTerminationHandlerStartsFixedCleanup() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        let start = harness.scheduler.uptimeNanoseconds

        harness.scheduler.fire(at: start + applicationTimeout)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals, [FakeSignal(signal: SIGTERM, processID: child.processID)])
        XCTAssertTrue(harness.scheduler.pendingDeadlines.contains(start + applicationTimeout + cleanup))
        XCTAssertEqual(recorder.values.count, 0)
    }

    func testSuccessfulExitBeforeDeadlineWithPendingCallbackDoesNotReportTimeout() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let completed = expectation(description: "Successful exit completion")
        _ = try harness.start { termination in
            recorder.record(termination)
            completed.fulfill()
        }
        let child = try XCTUnwrap(harness.backend.latestChild)
        let start = harness.scheduler.uptimeNanoseconds
        child.running = false
        child.exitStatus = 0

        harness.scheduler.fire(at: start + applicationTimeout)
        child.terminationHandler?()
        harness.drain()
        wait(for: [completed], timeout: 1)

        let termination = try XCTUnwrap(recorder.values.first)
        XCTAssertEqual(termination.exitStatus, 0)
        XCTAssertNil(termination.failureReason)
    }

    func testTerminationHandlerBeforeTimeoutCancelsApplicationDeadline() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()

        harness.scheduler.advance(to: applicationTimeout + 1000)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(harness.signaler.signals, [])
    }

    func testTimeoutBeforeHandlerResultCannotExtendExistingCleanupDeadline() throws {
        let harness = ProcessHarness()
        _ = try harness.start()
        let start = harness.scheduler.uptimeNanoseconds
        harness.manager.stop(token: harness.makeToken())
        harness.drain()
        let original = harness.scheduler.pendingDeadlines

        harness.manager.stop(token: harness.makeToken())
        harness.drain()

        XCTAssertEqual(original, harness.scheduler.pendingDeadlines)
        XCTAssertEqual(original.filter { $0 == start + cleanup }.count, 1)
    }

    func testHandlerBeforeCollectorResultStartsOneCollection() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.neverFinishingCollection = true
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)

        harness.backend.fireTermination(child)
        harness.drain()
        harness.backend.replayTermination(child)
        harness.drain()

        XCTAssertEqual(harness.backend.collectionChildren.count, 1)
        harness.backend.finishHeldCollection(child)
        harness.drain()
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testCollectorResultBeforeDuplicateHandlerIsConsumedOnce() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.neverFinishingCollection = true
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()

        harness.backend.finishHeldCollection(child)
        harness.drain()
        harness.backend.replayTermination(child)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(harness.backend.collectionChildren.count, 1)
    }

    func testRepeatedStopDoesNotExtendAbsoluteDeadlineOrStartCompetingCollection() throws {
        let harness = ProcessHarness()
        _ = try harness.start()
        let start = harness.scheduler.uptimeNanoseconds

        harness.manager.stop(token: harness.makeToken())
        harness.drain()
        let deadlines = harness.scheduler.pendingDeadlines
        harness.manager.stop(token: harness.makeToken())
        harness.manager.stop(token: harness.makeToken())
        harness.drain()

        XCTAssertEqual(harness.scheduler.pendingDeadlines, deadlines)
        XCTAssertEqual(deadlines.filter { $0 == start + cleanup }.count, 1)
        XCTAssertEqual(harness.backend.collectionChildren.count, 0)
    }

    func testAlreadyTerminalStopSendsNoSignalAndEmitsNoSecondCompletion() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        harness.backend.fireTermination(try XCTUnwrap(harness.backend.latestChild))
        harness.drain()

        harness.manager.stop(token: token)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals, [])
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testLateHandlerAfterTerminalConsumptionCannotSignalOrEmit() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()

        harness.backend.replayTermination(child)
        harness.manager.stop(token: harness.makeToken())
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(harness.signaler.signals, [])
    }

    func testProductionTimingUsesTwoSecondTermGraceAndFiveSecondDeadline() throws {
        let production = ProcessCleanupTiming(request: try ProcessRequest.vpnPing(host: "vpn.internal"))
        let shortened = ProcessCleanupTiming(request: harnessRequest())

        XCTAssertEqual(production.termGraceInterval, 2)
        XCTAssertEqual(production.terminationTimeout, 5)
        XCTAssertEqual(shortened.termGraceInterval, 0.2)
        XCTAssertEqual(shortened.terminationTimeout, 0.5)
    }

    private func harnessRequest() -> ProcessRequest {
        ProcessRequest(executablePath: "/bin/sh", arguments: ["-c", "exit 0"], timeout: 1, terminationTimeout: 0.5)
    }

    func testTermGraceSendsKillOnlyToSameStoredPIDAndCollects() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        let start = harness.scheduler.uptimeNanoseconds

        harness.manager.stop(token: token)
        harness.scheduler.fire(at: start + grace)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals, [
            FakeSignal(signal: SIGTERM, processID: child.processID),
            FakeSignal(signal: SIGKILL, processID: child.processID)
        ])
        XCTAssertEqual(harness.backend.collectionChildren.count, 1)
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testKillCollectionEndsAtOriginalThreeSecondBoundary() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        let start = harness.scheduler.uptimeNanoseconds
        harness.backend.gatedCollectionProcessIDs = [child.processID]

        harness.manager.stop(token: token)
        harness.scheduler.fire(at: start + grace)
        harness.drain()
        harness.scheduler.fire(at: start + cleanup)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .unresolved)
        XCTAssertNotNil(recorder.values.first?.cleanupIssueReason)
    }

    func testTermSignalErrorIsReportedWithoutClaimingTermination() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let start = harness.scheduler.uptimeNanoseconds
        harness.signaler.results = [.failure(ProcessSignalError(errno: EPERM)), .success(())]

        harness.manager.stop(token: token)
        harness.drain()
        XCTAssertEqual(recorder.values.count, 0)
        harness.scheduler.fire(at: start + grace)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertTrue(recorder.values[0].failureReason?.contains("1") == true)
        XCTAssertNotNil(recorder.values[0].cleanupIssueReason)
    }

    func testKillSignalErrorIsReportedWithoutClaimingTermination() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let start = harness.scheduler.uptimeNanoseconds
        harness.signaler.results = [.success(()), .failure(ProcessSignalError(errno: EPERM))]

        harness.manager.stop(token: token)
        harness.scheduler.fire(at: start + grace)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertNotNil(recorder.values.first?.cleanupIssueReason)
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .collected)
    }

    func testESRCHLeadsToTerminalCollectionWithoutAnotherSignal() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        harness.signaler.results = [.failure(ProcessSignalError(errno: ESRCH))]

        harness.manager.stop(token: token)
        harness.drain()

        XCTAssertEqual(harness.signaler.signals.count, 1)
        XCTAssertEqual(harness.backend.collectionChildren.count, 1)
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testUnknownCollectorResultProducesUnresolvedOutcomeAndIssue() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.collectionResult = .unresolved("status unknown")
        _ = try harness.start { recorder.record($0) }
        harness.backend.fireTermination(try XCTUnwrap(harness.backend.latestChild))
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .unresolved)
        XCTAssertEqual(recorder.values.first?.cleanupIssueReason, "status unknown")
    }

    func testNeverFinishingCollectorHitsDeadlineAndOwnerRemainsResponsive() throws {
        let harness = ProcessHarness()
        let recorder = TerminationRecorder()
        harness.backend.neverFinishingCollection = true
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()
        let deadline = try XCTUnwrap(harness.scheduler.nextDeadline())

        harness.scheduler.fire(at: deadline)
        harness.drain()
        let other = try harness.start(token: harness.makeToken(2))
        harness.drain()

        XCTAssertEqual(recorder.values.first?.collectionOutcome, .unresolved)
        XCTAssertEqual(other.generation, 2)
        harness.backend.finishHeldCollection(child)
        harness.drain()
        XCTAssertEqual(recorder.values.map(\.collectionOutcome), [.unresolved, .collected])
    }

    func testUnrelatedOperationStartsAndCompletesWhileCollectorNeverFinishes() throws {
        let harness = ProcessHarness()
        let recorderA = TerminationRecorder()
        let recorderB = TerminationRecorder()
        _ = try harness.start(token: harness.makeToken(1)) { recorderA.record($0) }
        let childA = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.gatedCollectionProcessIDs = [childA.processID]
        harness.backend.fireTermination(childA)
        harness.drain()

        let tokenB = try harness.start(token: harness.makeToken(2)) { recorderB.record($0) }
        harness.backend.fireTermination(try XCTUnwrap(harness.backend.latestChild))
        harness.drain()

        XCTAssertEqual(recorderA.values.count, 0)
        XCTAssertEqual(recorderB.values.map(\.token), [tokenB])
        harness.backend.finishHeldCollection(childA)
        harness.drain()
    }
}
