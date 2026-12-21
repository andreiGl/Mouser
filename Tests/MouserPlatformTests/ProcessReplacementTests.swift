import Darwin
import Foundation
import XCTest
@testable import MouserCore
@testable import MouserPlatform

@MainActor
final class ProcessReplacementTests: XCTestCase {
    private enum CleanupStage {
        case termGrace
        case postKill
        case unresolved
    }

    private struct ABC {
        let harness: PlatformEngineHarness
        let childA: FakeChild
        let tokenA: OperationToken
        let timerB: GenerationToken
        let timerC: GenerationToken
    }

    private func pingStarts(_ harness: PlatformEngineHarness, host: String) -> [RecordingProcessManager.Start] {
        harness.process.recordingManager.starts.filter {
            $0.request.executablePath == "/sbin/ping" && $0.request.arguments.last == host
        }
    }

    private func vpnChild(_ harness: PlatformEngineHarness) throws -> FakeChild {
        try XCTUnwrap(
            harness.process.backend.children.last { $0.request?.executablePath == "/sbin/ping" }
        )
    }

    private func retireSleep(_ harness: PlatformEngineHarness) async throws {
        let child = try XCTUnwrap(
            harness.process.backend.children.last { $0.request?.executablePath == "/usr/bin/caffeinate" }
        )
        harness.process.backend.fireTermination(child)
        await harness.process.drainAsync()
        XCTAssertFalse(harness.engine.state.sleepPreventionActive)
        XCTAssertEqual(
            harness.process.recordingManager.starts.filter {
                $0.request.executablePath == "/usr/bin/caffeinate"
            }.count,
            1
        )
    }

    private func prepareABC(
        stage: CleanupStage,
        retireSleepFirst: Bool = false
    ) async throws -> ABC {
        let harness = PlatformEngineHarness()
        harness.engine.apply(settings: try harness.settings(host: "vpn.internal.example"))
        if retireSleepFirst {
            try await retireSleep(harness)
        }
        let childA = try vpnChild(harness)
        let tokenA = try XCTUnwrap(
            harness.process.recordingManager.starts.last {
                $0.request.executablePath == "/sbin/ping"
            }?.token
        )
        if stage != .termGrace {
            harness.process.backend.gatedCollectionProcessIDs = [childA.processID]
        }

        harness.engine.apply(settings: try harness.settings(host: "b.internal"))
        let timerB = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertEqual(pingStarts(harness, host: "b.internal").count, 0)
        harness.engine.apply(settings: try harness.settings(host: "c.internal"))
        let timerC = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        XCTAssertNotEqual(timerB, timerC)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 1)
        XCTAssertEqual(pingStarts(harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(harness, host: "c.internal").count, 0)

        if stage == .postKill || stage == .unresolved {
            harness.process.scheduler.fire(at: 100 + 2_000_000_000)
            await harness.process.drainAsync()
            XCTAssertEqual(
                harness.process.signaler.signals.filter { $0.processID == childA.processID }.map(\.signal),
                [SIGTERM, SIGKILL]
            )
        }
        if stage == .unresolved {
            harness.process.scheduler.fire(at: 100 + 5_000_000_000)
            await harness.process.drainAsync()
            XCTAssertEqual(harness.observer.issue(for: .vpn)?.outcome, .unresolved)
        }
        return ABC(
            harness: harness,
            childA: childA,
            tokenA: tokenA,
            timerB: timerB,
            timerC: timerC
        )
    }

    private func finishA(_ abc: ABC, status: Int32 = 0) async {
        if abc.harness.process.backend.gatedCollectionProcessIDs.contains(abc.childA.processID) {
            abc.harness.process.backend.finishHeldCollection(
                abc.childA,
                result: .collected(exitStatus: status, failureReason: nil)
            )
        } else {
            abc.harness.process.backend.fireTermination(abc.childA, status: status)
        }
        await abc.harness.process.drainAsync()
    }

    func testABCReplacementDuringTermGraceStartsOnlyCurrentCRightAfterCollection() async throws {
        let abc = try await prepareABC(stage: .termGrace)

        await finishA(abc)
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
        await abc.harness.advance(60)

        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
    }

    func testABCReplacementDuringPostKillCollectionStartsOnlyCurrentCAfterCollection() async throws {
        let abc = try await prepareABC(stage: .postKill)

        await finishA(abc)
        await abc.harness.advance(60)

        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
        XCTAssertEqual(abc.harness.process.backend.gatedCollectionProcessIDs, [abc.childA.processID])
    }

    func testABCReplacementDuringUnknownCollectionNeverStartsBOrC() async throws {
        let abc = try await prepareABC(stage: .unresolved)
        let starts = abc.harness.process.recordingManager.starts.count

        await abc.harness.advance(60)
        await abc.harness.advance(60)

        XCTAssertEqual(abc.harness.process.recordingManager.starts.count, starts)
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 0)
        XCTAssertEqual(abc.harness.observer.issue(for: .vpn)?.token.operationID, abc.tokenA.generation)
    }

    func testResolvedOldCleanupFailureRemainsVisibleAfterCStarts() async throws {
        let abc = try await prepareABC(stage: .termGrace)
        abc.harness.process.backend.collectionResult = .collected(
            exitStatus: nil,
            failureReason: "old collection failed"
        )

        await finishA(abc)
        await abc.harness.advance(60)

        let issue = try XCTUnwrap(abc.harness.observer.issue(for: .vpn))
        XCTAssertEqual(issue.token.operationID, abc.tokenA.generation)
        XCTAssertEqual(issue.outcome, .collected)
        XCTAssertTrue(issue.reason.contains("old collection failed"))
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)

        let childC = try vpnChild(abc.harness)
        abc.harness.process.backend.collectionResult = .collected(exitStatus: 0, failureReason: nil)
        abc.harness.process.backend.fireTermination(childC, status: 0)
        await abc.harness.process.drainAsync()

        XCTAssertNil(abc.harness.observer.issue(for: .vpn), "A later clean ping must clear the old issue.")
    }

    func testOldCleanupFailureReplayDoesNotChangeReplacementOrDuplicateIssue() async throws {
        let abc = try await prepareABC(stage: .termGrace)
        var issueCount = 0
        abc.harness.observer.issuesDidChange = { issueCount += 1 }
        abc.harness.process.backend.collectionResult = .collected(
            exitStatus: nil,
            failureReason: "old collection failed"
        )
        await finishA(abc)
        await abc.harness.advance(60)
        let replacementState = abc.harness.engine.state

        abc.harness.process.backend.replayTermination(abc.childA)
        abc.harness.process.recordingManager.emit(
            ProcessTermination(
                token: abc.tokenA,
                exitStatus: nil,
                failureReason: "different replay text",
                collectionOutcome: .collected,
                cleanupIssueReason: "different replay text"
            )
        )
        await abc.harness.process.drainAsync()

        XCTAssertEqual(issueCount, 1)
        XCTAssertEqual(abc.harness.engine.state, replacementState)
        XCTAssertEqual(abc.harness.observer.issue(for: .vpn)?.token.operationID, abc.tokenA.generation)
    }

    func testDisableDuringTermGraceLeavesNoQueuedReplacement() async throws {
        let abc = try await prepareABC(stage: .termGrace)
        let retry = try XCTUnwrap(abc.harness.scheduler.capturedCallback(for: abc.timerC))

        abc.harness.engine.setEnabled(false)
        retry(abc.timerC)
        await abc.harness.process.drainAsync()
        await finishA(abc)

        XCTAssertFalse(abc.harness.engine.state.settings.isEnabled)
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 0)
        XCTAssertEqual(abc.harness.scheduler.pendingCount(for: .vpn), 0)
    }

    func testDisableDuringPostKillCollectionDoesNotExtendDeadline() async throws {
        let abc = try await prepareABC(stage: .postKill, retireSleepFirst: true)
        let originalDeadline: UInt64 = 100 + 5_000_000_000
        XCTAssertTrue(abc.harness.process.scheduler.pendingDeadlines.contains(originalDeadline))

        abc.harness.engine.setEnabled(false)
        await abc.harness.process.drainAsync()

        XCTAssertTrue(abc.harness.process.scheduler.pendingDeadlines.contains(originalDeadline))
        XCTAssertFalse(abc.harness.process.scheduler.pendingDeadlines.contains { $0 > originalDeadline })
        XCTAssertEqual(
            abc.harness.process.signaler.signals.filter { $0.processID == abc.childA.processID }.count,
            2
        )
    }

    func testDisableDuringUnknownCollectionPreventsLaterActivityAndStart() async throws {
        let abc = try await prepareABC(stage: .unresolved)
        abc.harness.engine.setEnabled(false)
        abc.harness.engine.setEnabled(true)
        await abc.harness.process.drainAsync()
        let starts = abc.harness.process.recordingManager.starts.count

        await abc.harness.advance(60)

        XCTAssertEqual(abc.harness.process.recordingManager.starts.count, starts)
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 0)
        XCTAssertEqual(abc.harness.observer.issue(for: .vpn)?.outcome, .unresolved)
    }

    func testOldSuccessStartsOnlyCurrentCOnceAndNoSleepRetry() async throws {
        let abc = try await prepareABC(stage: .termGrace)
        try await retireSleep(abc.harness)

        await finishA(abc, status: 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
        await abc.harness.advance(29)
        XCTAssertEqual(
            abc.harness.process.recordingManager.starts.filter {
                $0.request.executablePath == "/usr/bin/caffeinate"
            }.count,
            1
        )
        await abc.harness.advance(1)
        XCTAssertEqual(
            abc.harness.process.recordingManager.starts.filter {
                $0.request.executablePath == "/usr/bin/caffeinate"
            }.count,
            2
        )
        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
    }

    func testOldNonzeroExitStartsOnlyCurrentCAndReplacesItsTimer() async throws {
        let abc = try await prepareABC(stage: .termGrace)

        await finishA(abc, status: 2)

        XCTAssertEqual(pingStarts(abc.harness, host: "b.internal").count, 0)
        XCTAssertEqual(pingStarts(abc.harness, host: "c.internal").count, 1)
        XCTAssertEqual(abc.harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertNil(abc.harness.observer.issue(for: .vpn))
        XCTAssertNil(abc.harness.engine.state.vpnError)
    }

    func testOldUnresolvedOutcomeRetainsAdmissionBlockAndVisibleIssue() async throws {
        let abc = try await prepareABC(stage: .unresolved)
        let starts = abc.harness.process.recordingManager.starts.count

        abc.harness.process.backend.replayTermination(abc.childA)
        await abc.harness.advance(60)

        XCTAssertEqual(abc.harness.process.recordingManager.starts.count, starts)
        XCTAssertEqual(abc.harness.observer.issue(for: .vpn)?.token.operationID, abc.tokenA.generation)
        XCTAssertEqual(abc.harness.observer.issue(for: .vpn)?.outcome, .unresolved)
        XCTAssertEqual(abc.harness.scheduler.pendingCount(for: .vpn), 1)
    }
}
