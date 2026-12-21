import AppKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

struct AppSupportTestError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

func appTestDate(_ value: String = "2026-12-19T12:00:00Z") -> Date {
    guard let date = ISO8601DateFormatter().date(from: value) else {
        fatalError("Invalid test date")
    }
    return date
}

func appTestCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

func appTestSettings(
    isEnabled: Bool = true,
    idleThreshold: TimeInterval? = nil,
    dailyPause: DailyPauseInterval? = nil,
    weekends: Bool = false,
    host: String? = nil
) throws -> MouserSettings {
    try MouserSettings(
        isEnabled: isEnabled,
        nativeIdleThreshold: idleThreshold,
        dailySlackPause: dailyPause,
        slackOffWeekends: weekends,
        vpnHost: host
    )
}

func appTestPause(_ start: String = "22:00", _ end: String = "02:00") throws -> DailyPauseInterval {
    try DailyPauseInterval(start: LocalTime.parse(start), end: LocalTime.parse(end))
}

func appTestToken(
    resource: ManagedResource = .vpn,
    generation: UInt64 = 4,
    operationID: UInt64 = 9
) -> GenerationToken {
    GenerationToken(
        ownerID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
        resource: resource,
        generation: generation,
        operationID: operationID
    )
}

final class AppEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ value: String) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}

final class AppEventCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

@MainActor
final class FakeEngineCoordinating: EngineCoordinating {
    var state: EngineState
    let log: AppEventLog
    var applyPersistenceError: SettingsPersistenceError?
    var onActivityTimer: (() -> Void)?
    var onVPNTimer: (() -> Void)?
    private(set) var restoreCount = 0
    private(set) var enabledValues: [Bool] = []
    private(set) var appliedSettings: [MouserSettings] = []
    private(set) var reconcileCount = 0
    private(set) var activityTokens: [GenerationToken] = []
    private(set) var sleepCompletions: [ServiceCompletion] = []
    private(set) var vpnCompletions: [ServiceCompletion] = []
    private(set) var vpnTimerTokens: [GenerationToken] = []
    private(set) var wakeCount = 0
    private(set) var shutdownCount = 0

    init(settings: MouserSettings = .initial, log: AppEventLog = AppEventLog()) {
        state = EngineState(settings: settings)
        self.log = log
    }

    func restore() {
        restoreCount += 1
        log.append("restore")
    }

    func setEnabled(_ enabled: Bool) {
        enabledValues.append(enabled)
        log.append("setEnabled(\(enabled))")
        guard let settings = try? MouserSettings(
            isEnabled: enabled,
            nativeIdleThreshold: state.settings.nativeIdleThreshold,
            dailySlackPause: state.settings.dailySlackPause,
            slackOffWeekends: state.settings.slackOffWeekends,
            vpnHost: state.settings.vpnHost
        ) else {
            return
        }
        if enabled, let error = applyPersistenceError {
            state.persistenceError = error
            return
        }
        state.settings = settings
        state.persistenceError = enabled ? nil : applyPersistenceError
    }

    func apply(settings: MouserSettings) {
        appliedSettings.append(settings)
        log.append("apply")
        if let error = applyPersistenceError {
            state.persistenceError = error
            return
        }
        state.settings = settings
        state.persistenceError = nil
    }

    func reconcile() {
        reconcileCount += 1
        log.append("reconcile")
    }

    func activityTimerFired(token: GenerationToken) {
        activityTokens.append(token)
        log.append("activity")
        onActivityTimer?()
    }

    func sleepCompleted(_ completion: ServiceCompletion) {
        sleepCompletions.append(completion)
        log.append("sleepCompletion")
    }

    func vpnCompleted(_ completion: ServiceCompletion) {
        vpnCompletions.append(completion)
        log.append("vpnCompletion")
    }

    func vpnTimerFired(token: GenerationToken) {
        vpnTimerTokens.append(token)
        log.append("vpn")
        onVPNTimer?()
    }

    func wake() {
        wakeCount += 1
        log.append("wake")
    }

    func shutdown() {
        shutdownCount += 1
        log.append("shutdown")
        state.isShutdown = true
    }
}

final class FakeEventAccess: NativeEventAccessProviding {
    let log: AppEventLog
    var preflightResults: [Bool]
    var requestResult: Bool

    init(log: AppEventLog = AppEventLog(), preflightResults: [Bool] = [true], requestResult: Bool = true) {
        self.log = log
        self.preflightResults = preflightResults
        self.requestResult = requestResult
    }

    func preflightPostEventAccess() -> Bool {
        log.append("preflight")
        if preflightResults.count > 1 {
            return preflightResults.removeFirst()
        }
        return preflightResults.first ?? true
    }

    func requestPostEventAccess() -> Bool {
        log.append("request")
        return requestResult
    }
}

struct FixedTimeProvider: TimeProviding {
    var now: Date = appTestDate()
    var calendar: Calendar = appTestCalendar()
}

@MainActor
final class FakeTermination: ApplicationTerminating {
    let log: AppEventLog

    init(log: AppEventLog = AppEventLog()) {
        self.log = log
    }

    func terminate() {
        log.append("terminate")
    }

    func replyToTerminationRequest() {
        log.append("terminationReply")
    }
}

@MainActor
final class FakeURLOpener: URLOpening {
    let log: AppEventLog
    var result: Bool
    private(set) var openedURLs: [URL] = []

    init(log: AppEventLog = AppEventLog(), result: Bool = true) {
        self.log = log
        self.result = result
    }

    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        log.append("open")
        return result
    }
}

@MainActor
final class FakeWakeObserving: WakeObserving {
    let log: AppEventLog
    private(set) var startCount = 0
    private(set) var teardownCount = 0

    init(log: AppEventLog = AppEventLog()) {
        self.log = log
    }

    func start() {
        startCount += 1
        log.append("wakeStart")
    }

    func teardown() {
        teardownCount += 1
        log.append("wakeTeardown")
    }
}

@MainActor
final class FakeAlertPresenter: ValidationAlertPresenting {
    private(set) var messages: [String] = []
    private(set) var accessibilityMessages: [String] = []

    func present(message: String) {
        messages.append(message)
    }

    func notifyAccessibility(message: String) {
        accessibilityMessages.append(message)
    }
}

@MainActor
final class ControllerHarness {
    let log: AppEventLog
    let engine: FakeEngineCoordinating
    let access: FakeEventAccess
    let termination: FakeTermination
    let urlOpener: FakeURLOpener
    let wake: FakeWakeObserving
    let menuBarView = MenuBarView()
    let cleanupIssues = ProcessCleanupIssueObserver()
    let controller: MouserAppController

    init(settings: MouserSettings = .initial, preflightResults: [Bool] = [true], requestResult: Bool = true) {
        let engine = FakeEngineCoordinating(settings: settings)
        log = engine.log
        access = FakeEventAccess(log: log, preflightResults: preflightResults, requestResult: requestResult)
        termination = FakeTermination(log: log)
        urlOpener = FakeURLOpener(log: log)
        wake = FakeWakeObserving(log: log)
        self.engine = engine
        controller = MouserAppController(
            engine: engine,
            access: access,
            timeProvider: FixedTimeProvider(),
            termination: termination,
            urlOpener: urlOpener,
            wakeAdapter: wake,
            menuBarView: menuBarView,
            cleanupIssues: cleanupIssues,
            onRender: { [log] in log.append("render") }
        )
    }
}

@MainActor
final class PopoverHarness {
    let controllerHarness: ControllerHarness
    let alert = FakeAlertPresenter()
    let controller: MenuPopoverViewController

    var engine: FakeEngineCoordinating { controllerHarness.engine }
    var log: AppEventLog { controllerHarness.log }
    var access: FakeEventAccess { controllerHarness.access }
    var urlOpener: FakeURLOpener { controllerHarness.urlOpener }

    init(
        settings: MouserSettings = .initial,
        preflightResults: [Bool] = [true],
        requestResult: Bool = true
    ) {
        controllerHarness = ControllerHarness(
            settings: settings,
            preflightResults: preflightResults,
            requestResult: requestResult
        )
        controller = MenuPopoverViewController(
            appController: controllerHarness.controller,
            engine: controllerHarness.engine,
            alertPresenter: alert,
            onRender: { [log = controllerHarness.log] in log.append("render") }
        )
    }
}

typealias SettingsHarness = PopoverHarness

@MainActor
private final class ManualTimerHandle: TimerHandle {
    let identifier: Int
    let token: GenerationToken
    private(set) var isCancelled = false
    private weak var driver: ManualTimerDriver?

    init(identifier: Int, token: GenerationToken, driver: ManualTimerDriver) {
        self.identifier = identifier
        self.token = token
        self.driver = driver
    }

    func cancel() {
        isCancelled = true
        driver?.cancel(identifier)
    }
}

@MainActor
final class ManualTimerDriver: TimerScheduling {
    private struct Entry {
        let handle: ManualTimerHandle
        let callback: @MainActor (GenerationToken) -> Void
    }

    let log: AppEventLog
    private(set) var cancelledTokens: [GenerationToken] = []
    private var nextIdentifier = 0
    private var entries: [Int: Entry] = [:]

    init(log: AppEventLog = AppEventLog()) {
        self.log = log
    }

    var pendingTokens: [GenerationToken] {
        entries.values.map(\.handle.token)
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        nextIdentifier += 1
        let handle = ManualTimerHandle(identifier: nextIdentifier, token: token, driver: self)
        entries[nextIdentifier] = Entry(handle: handle, callback: callback)
        log.append("schedule:\(token.operationID)")
        return handle
    }

    fileprivate func cancel(_ identifier: Int) {
        if let removed = entries.removeValue(forKey: identifier) {
            cancelledTokens.append(removed.handle.token)
            log.append("cancel:\(removed.handle.token.operationID)")
        }
    }

    func fire(_ token: GenerationToken) {
        let entry = entries.values.first { $0.handle.token == token }
        entry?.callback(token)
    }
}

final class FakeUnderlyingSleepService: SleepPreventionService, @unchecked Sendable {
    private struct StoredStart {
        let token: GenerationToken
        let completion: @Sendable (ServiceCompletion) -> Void
    }

    private let lock = NSLock()
    private var starts: [StoredStart] = []
    private var stopStorage: [GenerationToken] = []
    var startError: Error?
    var emitDuringStart = false

    var startTokens: [GenerationToken] {
        lock.lock()
        defer { lock.unlock() }
        return starts.map(\.token)
    }

    var stopTokens: [GenerationToken] {
        lock.lock()
        defer { lock.unlock() }
        return stopStorage
    }

    func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        lock.lock()
        starts.append(StoredStart(token: token, completion: completion))
        lock.unlock()
        if let startError {
            throw startError
        }
        if emitDuringStart {
            completion(ServiceCompletion(token: token, exitStatus: 0, failureReason: nil))
        }
    }

    func stop(token: GenerationToken) {
        lock.lock()
        stopStorage.append(token)
        lock.unlock()
    }

    func emit(token: GenerationToken, exitStatus: Int32? = 0, failureReason: String? = nil) {
        lock.lock()
        let completion = starts.last?.completion
        lock.unlock()
        completion?(ServiceCompletion(token: token, exitStatus: exitStatus, failureReason: failureReason))
    }
}

final class FakeUnderlyingVPNService: VPNService, @unchecked Sendable {
    private struct StoredStart {
        let host: String
        let token: GenerationToken
        let completion: @Sendable (ServiceCompletion) -> Void
    }

    private let lock = NSLock()
    private var starts: [StoredStart] = []
    private var stopStorage: [GenerationToken] = []
    var startError: Error?

    var startedHosts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return starts.map(\.host)
    }

    var startTokens: [GenerationToken] {
        lock.lock()
        defer { lock.unlock() }
        return starts.map(\.token)
    }

    var stopTokens: [GenerationToken] {
        lock.lock()
        defer { lock.unlock() }
        return stopStorage
    }

    func start(
        host: String,
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        lock.lock()
        starts.append(StoredStart(host: host, token: token, completion: completion))
        lock.unlock()
        if let startError {
            throw startError
        }
    }

    func stop(token: GenerationToken) {
        lock.lock()
        stopStorage.append(token)
        lock.unlock()
    }

    func emit(token: GenerationToken, exitStatus: Int32? = 0, failureReason: String? = nil) {
        lock.lock()
        let completion = starts.last?.completion
        lock.unlock()
        completion?(ServiceCompletion(token: token, exitStatus: exitStatus, failureReason: failureReason))
    }
}

final class FakeOwnedProcessManager: OwnedProcessManaging, @unchecked Sendable {
    private var handler: (@Sendable (ProcessTermination) -> Void)?
    private(set) var startCount = 0

    func start(
        request: ProcessRequest,
        token: OperationToken,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) throws {
        startCount += 1
        handler = terminationHandler
    }

    func stop(token: OperationToken) {}

    func emit(_ termination: ProcessTermination) {
        handler?(termination)
    }
}

@MainActor
final class ServiceCompletionProbe {
    let log: AppEventLog
    var startReturned = false
    private(set) var completions: [ServiceCompletion] = []
    private(set) var mainThreadFlags: [Bool] = []
    private(set) var startReturnedFlags: [Bool] = []

    init(log: AppEventLog = AppEventLog()) {
        self.log = log
    }

    func receive(_ completion: ServiceCompletion) {
        completions.append(completion)
        mainThreadFlags.append(Thread.isMainThread)
        startReturnedFlags.append(startReturned)
        log.append("completion")
    }
}
