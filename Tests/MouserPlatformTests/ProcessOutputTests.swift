import Darwin
import Dispatch
import Foundation
import XCTest
@testable import MouserPlatform

final class ProcessOutputTests: XCTestCase {
    private func captureHarness(limit: Int = 16) -> ProcessHarness {
        ProcessHarness(
            outputConfiguration: .capture(retainedByteLimit: limit, readerCloseTimeout: 0.1)
        )
    }

    private func finishReaders(_ child: FakeChild) {
        child.outputOwner?.complete(stream: .standardOutput)
        child.outputOwner?.complete(stream: .standardError)
    }

    func testProductionOutputUsesNullDeviceAndInstallsNoReadabilityHandler() throws {
        let harness = ProcessHarness()
        _ = try harness.start()
        let child = try XCTUnwrap(harness.backend.latestChild)

        XCTAssertEqual(child.outputConfiguration, .nullDevice)
        XCTAssertNil(child.outputOwner)
        XCTAssertEqual(harness.backend.outputOwners.count, 0)
        let backend = try repositorySource("Sources/MouserPlatform/ProcessSupport.swift")
        XCTAssertTrue(backend.contains("/dev/null"))
    }

    func testCaptureRetainsOnlyCombinedLimitAcrossBothStreams() throws {
        let harness = captureHarness(limit: 16)
        let token = try harness.start()
        let owner = try XCTUnwrap(harness.backend.latestChild?.outputOwner)

        owner.emit(Data(repeating: 1, count: 12), stream: .standardOutput)
        owner.emit(Data(repeating: 2, count: 12), stream: .standardError)
        harness.drain()

        let snapshot = try XCTUnwrap(harness.manager.outputSnapshot(for: token))
        XCTAssertEqual(snapshot.retained.count, 16)
        XCTAssertEqual(snapshot.drainedByteCount, 24)
        XCTAssertEqual(snapshot.retained.prefix(12), Data(repeating: 1, count: 12))
    }

    func testCaptureContinuesDrainingAfterLimitAndReportsTotalBytes() throws {
        let harness = captureHarness(limit: 8)
        let token = try harness.start()
        let owner = try XCTUnwrap(harness.backend.latestChild?.outputOwner)

        for index in 0..<5 {
            owner.emit(Data(repeating: UInt8(index), count: 7))
            harness.drain()
        }

        let snapshot = try XCTUnwrap(harness.manager.outputSnapshot(for: token))
        XCTAssertEqual(snapshot.retained.count, 8)
        XCTAssertEqual(snapshot.drainedByteCount, 35)
    }

    func testConcurrentOutputCallbacksHaveSerializedTokenScopedAccounting() throws {
        let harness = captureHarness(limit: 32)
        let token = try harness.start()
        let owner = try XCTUnwrap(harness.backend.latestChild?.outputOwner)
        let writes = expectation(description: "Concurrent fake writes")
        writes.expectedFulfillmentCount = 2

        for stream in [ProcessOutputStream.standardOutput, .standardError] {
            DispatchQueue.global().async {
                owner.emit(Data(repeating: 3, count: 20), stream: stream)
                writes.fulfill()
            }
        }
        wait(for: [writes], timeout: 1)
        harness.drain()

        let snapshot = try XCTUnwrap(harness.manager.outputSnapshot(for: token))
        XCTAssertEqual(snapshot.retained.count, 32)
        XCTAssertEqual(snapshot.drainedByteCount, 40)
    }

    func testLateOutputFromConsumedTokenCannotEnterReplacementBuffer() throws {
        let harness = captureHarness()
        let tokenA = try harness.start(token: harness.makeToken(1))
        let childA = try XCTUnwrap(harness.backend.latestChild)
        let recorderA = TerminationRecorder()
        let tokenB = harness.makeToken(2)

        harness.manager.stop(token: tokenA)
        harness.backend.fireTermination(childA)
        finishReaders(childA)
        harness.drain()
        try harness.manager.start(request: harness.makeRequest(), token: tokenB) { recorderA.record($0) }
        let childB = try XCTUnwrap(harness.backend.latestChild)
        childB.outputOwner?.emit(Data(repeating: 8, count: 3))
        childA.outputOwner?.emit(Data(repeating: 9, count: 100))
        harness.drain()

        let snapshot = try XCTUnwrap(harness.manager.outputSnapshot(for: tokenB))
        XCTAssertEqual(snapshot.retained, Data(repeating: 8, count: 3))
        XCTAssertEqual(snapshot.drainedByteCount, 3)
    }

    func testEOFClosesOnlyHandlesOwnedByThatOperation() throws {
        let harness = captureHarness()
        _ = try harness.start(token: harness.makeToken(1))
        let first = try XCTUnwrap(harness.backend.latestChild)
        _ = try harness.start(token: harness.makeToken(2))
        let second = try XCTUnwrap(harness.backend.latestChild)

        harness.backend.fireTermination(first)
        finishReaders(first)
        harness.drain()

        let firstOwner = try XCTUnwrap(first.outputOwner)
        let secondOwner = try XCTUnwrap(second.outputOwner)
        XCTAssertEqual(firstOwner.detachedCount, 1)
        XCTAssertEqual(firstOwner.closedCount, 1)
        XCTAssertEqual(secondOwner.detachedCount, 0)
        XCTAssertEqual(secondOwner.closedCount, 0)
    }

    func testLaunchFailureClosesOnlyItsOwnedOutputHandles() {
        let harness = captureHarness()
        harness.backend.runError = PlatformTestError("launch failed")

        XCTAssertThrowsError(try harness.start())
        let owner = harness.backend.outputOwners.last
        XCTAssertEqual(owner?.detachedCount, 1)
        XCTAssertEqual(owner?.closedCount, 1)
    }

    func testNeverEOFReaderHitsSeparateDeadlineWithoutBlockingOwner() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child)
        harness.drain()
        let deadline = try XCTUnwrap(harness.scheduler.nextDeadline())

        harness.scheduler.fire(at: deadline)
        harness.drain()
        let other = try harness.start(token: harness.makeToken(2))
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .collected)
        XCTAssertNotNil(recorder.values.first?.cleanupIssueReason)
        XCTAssertEqual(other.generation, 2)
    }

    func testReaderDeadlineRecordsIssueAndPreservesKnownCollectedChildOutcome() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.fireTermination(child, status: 7)
        harness.drain()
        harness.scheduler.fire(at: try XCTUnwrap(harness.scheduler.nextDeadline()))
        harness.drain()

        XCTAssertEqual(recorder.values.first?.collectionOutcome, .collected)
        XCTAssertEqual(recorder.values.first?.exitStatus, 7)
        XCTAssertNotNil(recorder.values.first?.failureReason)
        XCTAssertNotNil(recorder.values.first?.cleanupIssueReason)
    }

    func testReaderDeadlineDoesNotExtendFixedProcessCleanupDeadline() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let start = harness.scheduler.uptimeNanoseconds
        harness.manager.stop(token: token)
        harness.scheduler.fire(at: start + 200_000_000)
        harness.drain()

        XCTAssertFalse(harness.scheduler.pendingDeadlines.contains { $0 > start + 500_000_000 })
        harness.scheduler.fire(at: start + 500_000_000)
        harness.drain()
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testSignalAndReaderFaultsProduceOneComposedIssueAndPreserveCollectedChildState() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        let start = harness.scheduler.uptimeNanoseconds
        harness.signaler.results = [.failure(ProcessSignalError(errno: EPERM)), .success(())]

        harness.manager.stop(token: token)
        harness.scheduler.fire(at: start + 200_000_000)
        harness.drain()
        child.outputOwner?.complete(stream: .standardOutput, error: "stdout read failed")
        child.outputOwner?.complete(stream: .standardError)
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .collected)
        XCTAssertEqual(recorder.values.first?.exitStatus, 0)
        XCTAssertTrue(recorder.values.first?.cleanupIssueReason?.contains("signal") == true)
        XCTAssertTrue(recorder.values.first?.cleanupIssueReason?.contains("stdout") == true)
    }

    func testCloseErrorAfterCollectionProducesOneIssueAndPreservesCollectedChildState() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        let token = try harness.start(token: harness.makeToken(1)) { recorder.record($0) }
        let child = try XCTUnwrap(harness.backend.latestChild)
        _ = try harness.start(token: harness.makeToken(2))
        let otherChild = try XCTUnwrap(harness.backend.latestChild)
        harness.backend.gatedCollectionProcessIDs = [child.processID]
        harness.backend.fireTermination(child, status: 7)
        harness.drain()
        harness.backend.finishHeldCollection(child)
        harness.drain()
        let owner = try XCTUnwrap(child.outputOwner)
        let otherOwner = try XCTUnwrap(otherChild.outputOwner)
        XCTAssertTrue(recorder.values.isEmpty)

        owner.closeError = PlatformTestError("output close failed")
        owner.complete(stream: .standardOutput)
        owner.complete(stream: .standardError)
        harness.drain()

        XCTAssertEqual(recorder.values.map(\.token), [token])
        XCTAssertEqual(recorder.values.first?.collectionOutcome, .collected)
        XCTAssertEqual(recorder.values.first?.exitStatus, 7)
        XCTAssertEqual(recorder.values.compactMap(\.cleanupIssueReason).count, 1)
        XCTAssertTrue(recorder.values.first?.cleanupIssueReason?.contains("close") == true)
        XCTAssertTrue(recorder.values.first?.cleanupIssueReason?.contains("output close failed") == true)
        XCTAssertEqual(owner.detachedCount, 1)
        XCTAssertEqual(owner.closedCount, 1)
        XCTAssertEqual(otherOwner.detachedCount, 0)
        XCTAssertEqual(otherOwner.closedCount, 0)

        harness.backend.replayTermination(child)
        harness.drain()
        XCTAssertEqual(recorder.values.count, 1)
    }

    func testDescendantHeldReaderCannotBlockOwnerOrTestTeardown() throws {
        let harness = captureHarness()
        let recorder = TerminationRecorder()
        _ = try harness.start { recorder.record($0) }
        harness.backend.fireTermination(try XCTUnwrap(harness.backend.latestChild))
        harness.drain()
        harness.scheduler.fire(at: try XCTUnwrap(harness.scheduler.nextDeadline()))
        harness.drain()

        XCTAssertEqual(recorder.values.count, 1)
        XCTAssertNotNil(recorder.values.first?.cleanupIssueReason)
        let owner = try XCTUnwrap(harness.backend.latestChild?.outputOwner)
        XCTAssertEqual(owner.detachedCount, 1)
        XCTAssertEqual(owner.closedCount, 1)
    }

    func testNoBlockingWaitOrConvenienceSignalExistsOnOwner() throws {
        let source = try repositorySource("Sources/MouserPlatform/OwnedProcessManager.swift")
        for forbidden in ["waitUntilExit()", "Thread.sleep", "DispatchSemaphore", ".terminate()", ".interrupt()"] {
            XCTAssertFalse(source.contains(forbidden))
        }
    }
}
