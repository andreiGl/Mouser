import Darwin
import Foundation
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

final class LifecycleFakeChild: @unchecked Sendable {
    let processID: Int32
    var request: ProcessRequest?
    var running = false
    var exitStatus: Int32 = 0
    var terminationHandler: (@Sendable () -> Void)?

    init(processID: Int32) {
        self.processID = processID
    }
}

final class LifecycleFakeProcessBackend: OwnedProcessBackend, @unchecked Sendable {
    typealias Child = LifecycleFakeChild

    private(set) var children: [LifecycleFakeChild] = []
    private(set) var collectionChildren: [LifecycleFakeChild] = []
    var gatedCollectionProcessIDs: Set<Int32> = []
    private var nextProcessID: Int32 = 6100
    private var heldCollections: [ObjectIdentifier: @Sendable (ProcessCollectionResult) -> Void] = [:]
    private let ownerQueue: DispatchQueue

    init(ownerQueue: DispatchQueue) {
        self.ownerQueue = ownerQueue
    }

    var latestChild: LifecycleFakeChild? {
        children.last
    }

    func makeChild(
        request: ProcessRequest,
        output: ProcessOutputConfiguration,
        terminationHandler: @escaping @Sendable () -> Void
    ) throws -> LifecycleFakeChild {
        nextProcessID += 1
        let child = LifecycleFakeChild(processID: nextProcessID)
        child.request = request
        child.terminationHandler = terminationHandler
        children.append(child)
        return child
    }

    func run(_ child: LifecycleFakeChild) throws {
        child.running = true
    }

    func processIdentifier(of child: LifecycleFakeChild) -> Int32 {
        child.processID
    }

    func isRunning(_ child: LifecycleFakeChild) -> Bool {
        child.running
    }

    func detachTerminationHandler(_ child: LifecycleFakeChild) {
        child.terminationHandler = nil
    }

    func collect(
        child: LifecycleFakeChild,
        completion: @escaping @Sendable (ProcessCollectionResult) -> Void
    ) {
        collectionChildren.append(child)
        if gatedCollectionProcessIDs.contains(child.processID) {
            heldCollections[ObjectIdentifier(child)] = completion
            return
        }
        child.running = false
        completion(.collected(exitStatus: child.exitStatus, failureReason: nil))
    }

    func makeOutputOwner(
        child: LifecycleFakeChild,
        configuration: ProcessOutputConfiguration,
        token: OperationToken,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) throws -> ProcessOutputOwner? {
        nil
    }

    func finishHeldCollection(
        _ child: LifecycleFakeChild,
        result: ProcessCollectionResult = .collected(exitStatus: 0, failureReason: nil)
    ) {
        ownerQueue.async {
            let completion = self.heldCollections.removeValue(forKey: ObjectIdentifier(child))
            child.running = false
            completion?(result)
        }
    }
}

struct LifecycleFakeSignal: Equatable {
    let signal: Int32
    let processID: Int32
}

final class LifecycleFakeProcessSignaling: ProcessSignaling {
    private(set) var signals: [LifecycleFakeSignal] = []

    func send(_ signal: Int32, to processID: Int32) -> Result<Void, ProcessSignalError> {
        signals.append(LifecycleFakeSignal(signal: signal, processID: processID))
        return .failure(ProcessSignalError(errno: ESRCH))
    }
}

final class LifecycleDeadlineHandle: ProcessDeadlineHandle {
    let identifier: Int
    let deadline: UInt64
    let action: @Sendable () -> Void
    private(set) var cancelled = false
    private(set) var fired = false

    init(identifier: Int, deadline: UInt64, action: @escaping @Sendable () -> Void) {
        self.identifier = identifier
        self.deadline = deadline
        self.action = action
    }

    func cancel() {
        cancelled = true
    }

    func markFired() {
        fired = true
    }
}

final class LifecycleProcessDeadlineScheduler: ProcessDeadlineScheduling {
    var uptimeNanoseconds: UInt64 = 100
    private(set) var handles: [LifecycleDeadlineHandle] = []
    private var nextIdentifier = 0
    private let ownerQueue: DispatchQueue

    init(ownerQueue: DispatchQueue) {
        self.ownerQueue = ownerQueue
    }

    func schedule(
        at uptimeNanoseconds: UInt64,
        action: @escaping @Sendable () -> Void
    ) -> ProcessDeadlineHandle {
        nextIdentifier += 1
        let handle = LifecycleDeadlineHandle(
            identifier: nextIdentifier,
            deadline: uptimeNanoseconds,
            action: action
        )
        handles.append(handle)
        return handle
    }

    func fire(at deadline: UInt64) {
        let selected = handles
            .filter { !$0.cancelled && !$0.fired && $0.deadline == deadline }
            .sorted { $0.identifier < $1.identifier }
        for handle in selected {
            handle.markFired()
            uptimeNanoseconds = max(uptimeNanoseconds, deadline)
            ownerQueue.async(execute: handle.action)
        }
    }
}

final class LifecycleProcessHarness: @unchecked Sendable {
    let ownerQueue: DispatchQueue
    let backend: LifecycleFakeProcessBackend
    let signaler = LifecycleFakeProcessSignaling()
    let scheduler: LifecycleProcessDeadlineScheduler
    let manager: OwnedProcessManager<LifecycleFakeProcessBackend>

    init() {
        let ownerQueue = DispatchQueue(label: "ca.glotov.mouser.tests.lifecycle-process-owner")
        self.ownerQueue = ownerQueue
        backend = LifecycleFakeProcessBackend(ownerQueue: ownerQueue)
        scheduler = LifecycleProcessDeadlineScheduler(ownerQueue: ownerQueue)
        manager = OwnedProcessManager(
            backend: backend,
            signaling: signaler,
            deadlineScheduler: scheduler,
            ownerQueue: ownerQueue
        )
    }

    func drainAsync() async {
        for _ in 0..<3 {
            let expectation = XCTestExpectation(description: "Drain lifecycle process owner")
            ownerQueue.async {
                expectation.fulfill()
            }
            let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 2)
            XCTAssertEqual(result, .completed)
        }
    }
}

@MainActor
private final class LifecycleCoreTimerHandle: TimerHandle {
    let identifier: Int
    let token: GenerationToken
    private weak var scheduler: LifecycleCoreScheduler?

    init(identifier: Int, token: GenerationToken, scheduler: LifecycleCoreScheduler) {
        self.identifier = identifier
        self.token = token
        self.scheduler = scheduler
    }

    func cancel() {
        scheduler?.cancel(identifier)
    }
}

@MainActor
final class LifecycleCoreScheduler: @preconcurrency TimeProviding, TimerScheduling, @unchecked Sendable {
    private struct Entry {
        let handle: LifecycleCoreTimerHandle
        let fireDate: Date
        let callback: @MainActor (GenerationToken) -> Void
    }

    var now: Date
    let calendar: Calendar
    private var nextIdentifier = 0
    private var entries: [Int: Entry] = [:]

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.calendar = calendar
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        nextIdentifier += 1
        let handle = LifecycleCoreTimerHandle(identifier: nextIdentifier, token: token, scheduler: self)
        entries[nextIdentifier] = Entry(handle: handle, fireDate: fireDate, callback: callback)
        return handle
    }

    fileprivate func cancel(_ identifier: Int) {
        entries.removeValue(forKey: identifier)
    }

    func advance(by interval: TimeInterval) {
        let target = now.addingTimeInterval(interval)
        while let next = entries.values.filter({ $0.fireDate <= target }).sorted(by: {
            if $0.fireDate == $1.fireDate {
                return $0.handle.identifier < $1.handle.identifier
            }
            return $0.fireDate < $1.fireDate
        }).first {
            entries.removeValue(forKey: next.handle.identifier)
            now = max(now, next.fireDate)
            next.callback(next.handle.token)
        }
        now = max(now, target)
    }

    func pendingCount(for resource: ManagedResource) -> Int {
        entries.values.filter { $0.handle.token.resource == resource }.count
    }

    func pendingToken(for resource: ManagedResource) -> GenerationToken? {
        entries.values.map(\.handle.token).filter { $0.resource == resource }.sorted {
            $0.operationID < $1.operationID
        }.first
    }
}

final class LifecycleNativeEffects: NativeGateProviding, UserActivityEffect, NativeActivityEffect {
    func permissionToPost() -> Bool {
        false
    }

    func screenLockReading() -> NativeReading<Bool> {
        .value(false)
    }

    func idleTimeReading() -> NativeReading<TimeInterval>? {
        .value(0)
    }

    func declareLocalUserActivity() throws {}

    func stopLocalUserActivity() throws {}

    func postZeroDeltaMouseMoved() throws {}
}

final class LifecycleSettingsStore: SettingsStoring {
    private(set) var savedSettings: [MouserSettings] = []

    func loadSettings() throws -> MouserSettings? {
        nil
    }

    func saveSettings(_ settings: MouserSettings) throws {
        savedSettings.append(settings)
    }
}

@MainActor
final class LifecycleIntegrationHarness {
    let process: LifecycleProcessHarness
    let scheduler: LifecycleCoreScheduler
    let native: LifecycleNativeEffects
    let store: LifecycleSettingsStore
    let observer: ProcessCleanupIssueObserver
    let engine: MouserEngine
    let log: AppEventLog
    let termination: FakeTermination
    let wake: FakeWakeObserving
    let cleanupIssues: ProcessCleanupIssueObserver
    let controller: MouserAppController
    let alert: FakeAlertPresenter
    let popover: MenuPopoverViewController

    init() {
        let process = LifecycleProcessHarness()
        let scheduler = LifecycleCoreScheduler()
        let native = LifecycleNativeEffects()
        let store = LifecycleSettingsStore()
        let observer = ProcessCleanupIssueObserver()
        let delivery = MainActorServiceCompletionDelivery()
        let sleep = SleepProcessService(
            appProcessID: 5150,
            processManager: process.manager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let vpn = VPNProcessService(
            processManager: process.manager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        let engine = MouserEngine(
            settingsStore: store,
            timeProvider: scheduler,
            timerScheduler: scheduler,
            pauseEvaluator: SlackPauseEvaluator(),
            nativeGate: native,
            userActivity: native,
            nativeActivity: native,
            sleepService: sleep,
            vpnService: vpn
        )
        let log = AppEventLog()
        let termination = FakeTermination(log: log)
        let wake = FakeWakeObserving(log: log)
        self.process = process
        self.scheduler = scheduler
        self.native = native
        self.store = store
        self.observer = observer
        self.engine = engine
        self.log = log
        self.termination = termination
        self.wake = wake
        cleanupIssues = observer
        let appController = MouserAppController(
            engine: engine,
            access: FakeEventAccess(log: log, preflightResults: [false]),
            timeProvider: scheduler,
            termination: termination,
            urlOpener: FakeURLOpener(log: log),
            wakeAdapter: wake,
            menuBarView: MenuBarView(),
            cleanupIssues: observer,
            onRender: {}
        )
        controller = appController
        let alert = FakeAlertPresenter()
        self.alert = alert
        popover = MenuPopoverViewController(
            appController: appController,
            engine: engine,
            alertPresenter: alert,
            onRender: {}
        )
    }

    func settings(host: String?, enabled: Bool = true) throws -> MouserSettings {
        try MouserSettings(isEnabled: enabled, vpnHost: host)
    }

    func advance(_ interval: TimeInterval) async {
        scheduler.advance(by: interval)
        await process.drainAsync()
    }

    func pingStarts(host: String) -> Int {
        process.backend.children.filter {
            $0.request?.executablePath == "/sbin/ping" && $0.request?.arguments.last == host
        }.count
    }

    func vpnChild() throws -> LifecycleFakeChild {
        try XCTUnwrap(process.backend.children.last { $0.request?.executablePath == "/sbin/ping" })
    }

    var terminationCount: Int {
        log.values.filter { $0 == "terminate" }.count
    }

    var terminationReplyCount: Int {
        log.values.filter { $0 == "terminationReply" }.count
    }
}
