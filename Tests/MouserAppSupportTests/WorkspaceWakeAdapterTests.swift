import AppKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class WorkspaceWakeAdapterTests: XCTestCase {
    func testDuplicateStartPostsOneWakeBeforeOneRefreshWithoutAccessOrTimer() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let access = FakeEventAccess(log: log)
        let center = NotificationCenter()
        let timer = ManualTimerDriver()
        let adapter = WorkspaceWakeAdapter(
            notificationCenter: center,
            engine: engine,
            onChange: { log.append("render") }
        )

        adapter.start()
        adapter.start()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)

        XCTAssertEqual(engine.wakeCount, 1)
        XCTAssertEqual(log.values, ["wake", "render"])
        XCTAssertEqual(timer.pendingTokens, [])
        _ = access
    }

    func testDuplicateTeardownRemovesObserverAndLaterWakeIsInert() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let center = NotificationCenter()
        let adapter = WorkspaceWakeAdapter(
            notificationCenter: center,
            engine: engine,
            onChange: { log.append("render") }
        )
        adapter.start()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(log.values, ["wake", "render"])

        adapter.teardown()
        adapter.teardown()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)

        XCTAssertEqual(engine.wakeCount, 1)
        XCTAssertEqual(log.values, ["wake", "render"])
    }
}
