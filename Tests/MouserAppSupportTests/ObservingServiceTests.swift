import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class ObservingServiceTests: XCTestCase {
    func testSleepCompletionPreservesIdentityAndRunsBeforeRefreshAfterStartReturns() async throws {
        let log = AppEventLog()
        let underlying = FakeUnderlyingSleepService()
        underlying.emitDuringStart = true
        let probe = ServiceCompletionProbe(log: log)
        let delivered = expectation(description: "Sleep completion delivered")
        let service = ObservingSleepService(
            underlying: underlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { log.append("render") }
        )
        let token = appTestToken(resource: .sleepPrevention)

        try service.start(token: token) { completion in
            MainActor.assumeIsolated {
                probe.receive(completion)
                delivered.fulfill()
            }
        }
        probe.startReturned = true
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(underlying.startTokens, [token])
        XCTAssertEqual(probe.completions.map(\.token), [token])
        XCTAssertEqual(probe.mainThreadFlags, [true])
        XCTAssertEqual(probe.startReturnedFlags, [true])
        XCTAssertEqual(log.values, ["completion", "render"])
    }

    func testVPNCompletionPreservesHostTokenAndOrderAndStopForwardsToken() async throws {
        let log = AppEventLog()
        let underlying = FakeUnderlyingVPNService()
        let probe = ServiceCompletionProbe(log: log)
        let delivered = expectation(description: "VPN completion delivered")
        let service = ObservingVPNService(
            underlying: underlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { log.append("render") }
        )
        let token = appTestToken(resource: .vpn)

        try service.start(host: "vpn.internal.example", token: token) { completion in
            MainActor.assumeIsolated {
                probe.receive(completion)
                delivered.fulfill()
            }
        }
        DispatchQueue.global().async {
            underlying.emit(token: token, exitStatus: 0, failureReason: nil)
        }
        await fulfillment(of: [delivered], timeout: 1)
        service.stop(token: token)

        XCTAssertEqual(underlying.startedHosts, ["vpn.internal.example"])
        XCTAssertEqual(probe.completions.map(\.token), [token])
        XCTAssertEqual(probe.mainThreadFlags, [true])
        XCTAssertEqual(underlying.stopTokens, [token])
        XCTAssertEqual(log.values, ["completion", "render"])
    }

    func testStaleCompletionForwardsUnchangedForEngineDecision() async throws {
        let log = AppEventLog()
        let underlying = FakeUnderlyingSleepService()
        let probe = ServiceCompletionProbe(log: log)
        let delivered = expectation(description: "Stale completion delivered")
        let service = ObservingSleepService(
            underlying: underlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { log.append("render") }
        )
        let current = appTestToken(resource: .sleepPrevention, operationID: 10)
        let stale = appTestToken(resource: .sleepPrevention, operationID: 11)

        try service.start(token: current) { completion in
            MainActor.assumeIsolated {
                probe.receive(completion)
                delivered.fulfill()
            }
        }
        underlying.emit(token: stale, exitStatus: 7, failureReason: "stale")
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(probe.completions.count, 1)
        XCTAssertEqual(probe.completions.first?.token, stale)
        XCTAssertEqual(probe.completions.first?.exitStatus, 7)
        XCTAssertEqual(probe.completions.first?.failureReason, "stale")
        XCTAssertEqual(underlying.stopTokens, [])
        XCTAssertEqual(log.values, ["completion", "render"])
    }

    func testDuplicateUnderlyingCallbacksAreForwardedExactlyOnceByEitherWrapper() async throws {
        let sleepLog = AppEventLog()
        let sleepUnderlying = FakeUnderlyingSleepService()
        let sleepProbe = ServiceCompletionProbe(log: sleepLog)
        let sleepDelivered = expectation(description: "Two sleep completions")
        sleepDelivered.expectedFulfillmentCount = 2
        let sleep = ObservingSleepService(
            underlying: sleepUnderlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { sleepLog.append("render") }
        )
        let sleepToken = appTestToken(resource: .sleepPrevention)
        try sleep.start(token: sleepToken) { completion in
            MainActor.assumeIsolated {
                sleepProbe.receive(completion)
                sleepDelivered.fulfill()
            }
        }
        sleepUnderlying.emit(token: sleepToken, exitStatus: 0, failureReason: nil)
        sleepUnderlying.emit(token: sleepToken, exitStatus: 7, failureReason: "second sleep callback")
        await fulfillment(of: [sleepDelivered], timeout: 1)

        XCTAssertEqual(sleepProbe.completions.count, 2)
        XCTAssertEqual(sleepProbe.completions.map(\.exitStatus), [0, 7])
        XCTAssertEqual(sleepLog.values, ["completion", "render", "completion", "render"])

        let vpnLog = AppEventLog()
        let vpnUnderlying = FakeUnderlyingVPNService()
        let vpnProbe = ServiceCompletionProbe(log: vpnLog)
        let vpnDelivered = expectation(description: "Two VPN completions")
        vpnDelivered.expectedFulfillmentCount = 2
        let vpn = ObservingVPNService(
            underlying: vpnUnderlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { vpnLog.append("render") }
        )
        let vpnToken = appTestToken(resource: .vpn)
        try vpn.start(host: "vpn.internal.example", token: vpnToken) { completion in
            MainActor.assumeIsolated {
                vpnProbe.receive(completion)
                vpnDelivered.fulfill()
            }
        }
        vpnUnderlying.emit(token: vpnToken, exitStatus: 0, failureReason: nil)
        vpnUnderlying.emit(token: vpnToken, exitStatus: 9, failureReason: "second VPN callback")
        await fulfillment(of: [vpnDelivered], timeout: 1)

        XCTAssertEqual(vpnProbe.completions.count, 2)
        XCTAssertEqual(vpnProbe.completions.map(\.exitStatus), [0, 9])
        XCTAssertEqual(vpnLog.values, ["completion", "render", "completion", "render"])
    }

    func testStartFailureReturnsOriginalErrorWithoutCompletionOrRefresh() {
        let sleepUnderlying = FakeUnderlyingSleepService()
        sleepUnderlying.startError = AppSupportTestError("sleep start")
        let sleepCompletionCount = AppEventCounter()
        let sleepRefreshCount = AppEventCounter()
        let sleep = ObservingSleepService(
            underlying: sleepUnderlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { sleepRefreshCount.increment() }
        )
        let sleepToken = appTestToken(resource: .sleepPrevention)
        XCTAssertThrowsError(
            try sleep.start(token: sleepToken, completion: { _ in sleepCompletionCount.increment() })
        ) { error in
            XCTAssertEqual(String(describing: error), "sleep start")
        }

        let vpnUnderlying = FakeUnderlyingVPNService()
        vpnUnderlying.startError = AppSupportTestError("VPN start")
        let vpnCompletionCount = AppEventCounter()
        let vpnRefreshCount = AppEventCounter()
        let vpn = ObservingVPNService(
            underlying: vpnUnderlying,
            delivery: MainActorServiceCompletionDelivery(),
            onChange: { vpnRefreshCount.increment() }
        )
        XCTAssertThrowsError(
            try vpn.start(
                host: "vpn.internal.example",
                token: appTestToken(),
                completion: { _ in vpnCompletionCount.increment() }
            )
        ) { error in
            XCTAssertEqual(String(describing: error), "VPN start")
        }
        XCTAssertEqual(sleepCompletionCount.value, 0)
        XCTAssertEqual(sleepRefreshCount.value, 0)
        XCTAssertEqual(vpnCompletionCount.value, 0)
        XCTAssertEqual(vpnRefreshCount.value, 0)
        XCTAssertEqual(sleepUnderlying.stopTokens, [])
        XCTAssertEqual(vpnUnderlying.stopTokens, [])
    }

    func testCleanupIssueNotificationPrecedesCompletionWhileWrapperRefreshFollowsIt() async throws {
        let log = AppEventLog()
        let process = FakeOwnedProcessManager()
        let observer = ProcessCleanupIssueObserver()
        let delivery = MainActorServiceCompletionDelivery()
        observer.issuesDidChange = {
            log.append("issue")
            log.append("issueRender")
        }
        let inner = SleepProcessService(
            appProcessID: 5150,
            processManager: process,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let rendered = expectation(description: "Wrapper refresh")
        let service = ObservingSleepService(
            underlying: inner,
            delivery: delivery,
            onChange: {
                log.append("wrapperRender")
                rendered.fulfill()
            }
        )
        let probe = ServiceCompletionProbe(log: log)
        let token = appTestToken(resource: .sleepPrevention, generation: 23, operationID: 91)

        try service.start(token: token) { completion in
            MainActor.assumeIsolated {
                probe.receive(completion)
            }
        }
        let processToken = OperationToken(ownerID: token.ownerID, generation: token.operationID)
        process.emit(
            ProcessTermination(
                token: processToken,
                exitStatus: 9,
                failureReason: "signal failed",
                collectionOutcome: .collected,
                cleanupIssueReason: "signal failed"
            )
        )
        await fulfillment(of: [rendered], timeout: 1)

        XCTAssertEqual(log.values, ["issue", "issueRender", "completion", "wrapperRender"])
        XCTAssertEqual(probe.completions.map(\.token), [token])
        XCTAssertEqual(observer.issue(for: .sleepPrevention)?.reason, "signal failed")
    }
}
