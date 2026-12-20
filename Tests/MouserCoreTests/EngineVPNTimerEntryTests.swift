import XCTest
@testable import MouserCore

final class EngineVPNTimerEntryTests: XCTestCase {
    @MainActor
    func testProtocolVPNTimerEntryStartsOnlyTheNextCurrentAttempt() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(harness.vpn.startTokens.first)
        try harness.completeVPN(first)
        let wait = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        let nativeTimer = harness.scheduler.pendingToken(for: .nativeActivity)
        let sleepStarts = harness.sleep.startTokens
        let coordinator: EngineCoordinating = harness.engine

        harness.scheduler.consume(token: wait)
        coordinator.vpnTimerFired(token: wait)

        let second = try XCTUnwrap(harness.vpn.startTokens.last)
        XCTAssertEqual(harness.vpn.startedHosts, ["vpn.internal.example", "vpn.internal.example"])
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        XCTAssertEqual(second.generation, first.generation)
        XCTAssertNotEqual(second.operationID, first.operationID)
        XCTAssertEqual(harness.scheduler.pendingCount(for: .vpn), 0)
        XCTAssertTrue(harness.engine.state.vpnActive)
        XCTAssertEqual(harness.scheduler.pendingToken(for: .nativeActivity), nativeTimer)
        XCTAssertEqual(harness.sleep.startTokens, sleepStarts)
    }

    @MainActor
    func testProtocolVPNTimerEntryIgnoresStaleUnknownWrongResourceAndShutdownTokens() throws {
        let harness = EngineHarness()
        harness.engine.apply(settings: try testSettings(host: "vpn.internal.example"))
        let first = try XCTUnwrap(harness.vpn.startTokens.first)
        try harness.completeVPN(first)
        let wait = try XCTUnwrap(harness.scheduler.pendingToken(for: .vpn))
        let nativeTimer = try XCTUnwrap(harness.scheduler.pendingToken(for: .nativeActivity))
        let unknown = GenerationToken(
            ownerID: UUID(),
            resource: .vpn,
            generation: 99,
            operationID: 999
        )
        let coordinator: EngineCoordinating = harness.engine
        let initialState = harness.engine.state

        coordinator.vpnTimerFired(token: unknown)
        coordinator.vpnTimerFired(token: nativeTimer)
        XCTAssertEqual(harness.engine.state, initialState)

        harness.scheduler.consume(token: wait)
        coordinator.vpnTimerFired(token: wait)
        let next = try XCTUnwrap(harness.vpn.startTokens.last)
        XCTAssertEqual(harness.vpn.startTokens.count, 2)
        let stateAfterValidTimer = harness.engine.state
        coordinator.vpnTimerFired(token: wait)
        XCTAssertEqual(harness.engine.state, stateAfterValidTimer)
        XCTAssertEqual(harness.vpn.startTokens, [first, next])

        harness.engine.shutdown()
        let stoppedState = harness.engine.state
        coordinator.vpnTimerFired(token: wait)
        XCTAssertEqual(harness.engine.state, stoppedState)
        XCTAssertEqual(harness.vpn.startTokens, [first, next])
    }
}
