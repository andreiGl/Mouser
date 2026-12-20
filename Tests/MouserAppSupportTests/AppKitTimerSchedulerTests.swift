import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class AppKitTimerSchedulerTests: XCTestCase {
    private func noCallback(_ token: GenerationToken) {}

    func testActivityAndVPNRoutesPreserveTokenAndNotifyOnceAfterEngine() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let driver = ManualTimerDriver()
        let scheduler = AppKitTimerScheduler(driver: driver, onChange: { log.append("render") })
        scheduler.bind(engine: engine)
        let activity = appTestToken(resource: .nativeActivity, operationID: 1)
        let vpn = appTestToken(resource: .vpn, operationID: 2)
        _ = scheduler.schedule(token: activity, at: appTestDate(), callback: noCallback)
        _ = scheduler.schedule(token: vpn, at: appTestDate(), callback: noCallback)

        driver.fire(activity)
        driver.fire(vpn)

        XCTAssertEqual(log.values, ["activity", "render", "vpn", "render"])
        XCTAssertEqual(engine.activityTokens, [activity])
        XCTAssertEqual(engine.vpnTimerTokens, [vpn])
        XCTAssertEqual(driver.pendingTokens, [])
    }

    func testCancellationInvalidatesOnlyCancelledHandle() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let driver = ManualTimerDriver()
        let scheduler = AppKitTimerScheduler(driver: driver, onChange: { log.append("render") })
        scheduler.bind(engine: engine)
        let first = appTestToken(resource: .nativeActivity, operationID: 1)
        let second = appTestToken(resource: .nativeActivity, operationID: 2)
        let firstHandle = scheduler.schedule(token: first, at: appTestDate(), callback: noCallback)
        _ = scheduler.schedule(token: second, at: appTestDate(), callback: noCallback)

        firstHandle.cancel()
        driver.fire(first)
        XCTAssertEqual(engine.activityTokens, [])
        XCTAssertEqual(driver.cancelledTokens, [first])

        XCTAssertFalse(driver.cancelledTokens.contains(second))
        driver.fire(second)
        XCTAssertEqual(engine.activityTokens, [second])
        XCTAssertTrue(driver.cancelledTokens.contains(second))
    }

    func testCancellingReplacedSameTokenHandleDoesNotSuppressReplacement() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let driver = ManualTimerDriver(log: log)
        let scheduler = AppKitTimerScheduler(driver: driver, onChange: { log.append("render") })
        scheduler.bind(engine: engine)
        let token = appTestToken(resource: .nativeActivity, operationID: 1)
        let replacedHandle = scheduler.schedule(token: token, at: appTestDate(), callback: noCallback)
        let replacementHandle = scheduler.schedule(token: token, at: appTestDate(), callback: noCallback)

        replacedHandle.cancel()
        driver.fire(token)

        XCTAssertEqual(replacementHandle.token, token)
        XCTAssertEqual(engine.activityTokens, [token])
        XCTAssertEqual(log.values, ["schedule:1", "cancel:1", "schedule:1", "cancel:1", "activity", "render"])
        XCTAssertEqual(driver.pendingTokens, [])
    }

    func testFiredHandleIsRemovedBeforeReentrantSuccessorScheduling() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let driver = ManualTimerDriver(log: log)
        let scheduler = AppKitTimerScheduler(driver: driver, onChange: { log.append("render") })
        scheduler.bind(engine: engine)
        let original = appTestToken(resource: .nativeActivity, operationID: 1)
        let successor = appTestToken(resource: .nativeActivity, operationID: 2)
        engine.onActivityTimer = {
            _ = scheduler.schedule(token: successor, at: appTestDate(), callback: self.noCallback)
        }
        _ = scheduler.schedule(token: original, at: appTestDate(), callback: noCallback)

        driver.fire(original)

        XCTAssertEqual(log.values, ["schedule:1", "cancel:1", "activity", "schedule:2", "render"])
        XCTAssertEqual(driver.pendingTokens, [successor])
        XCTAssertEqual(driver.cancelledTokens, [original])
        XCTAssertFalse(driver.cancelledTokens.contains(successor))
    }

    func testUnknownTimerResourceIsIgnoredWithoutEngineOrRefresh() {
        let log = AppEventLog()
        let engine = FakeEngineCoordinating(log: log)
        let driver = ManualTimerDriver()
        let scheduler = AppKitTimerScheduler(driver: driver, onChange: { log.append("render") })
        scheduler.bind(engine: engine)
        let unknown = appTestToken(resource: .sleepPrevention, operationID: 3)
        _ = scheduler.schedule(token: unknown, at: appTestDate(), callback: noCallback)

        driver.fire(unknown)

        XCTAssertEqual(engine.activityTokens, [])
        XCTAssertEqual(engine.vpnTimerTokens, [])
        XCTAssertEqual(log.values, [])
        XCTAssertEqual(driver.cancelledTokens, [unknown])
        XCTAssertEqual(driver.pendingTokens, [])
    }
}
