import Foundation
import XCTest
@testable import MouserCore

struct TestEffectError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

func testDate(_ value: String) -> Date {
    guard let date = ISO8601DateFormatter().date(from: value) else {
        fatalError("Invalid test date: \(value)")
    }
    return date
}

func testCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

func testSettings(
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

func testPause(_ start: String, _ end: String) throws -> DailyPauseInterval {
    try DailyPauseInterval(start: LocalTime.parse(start), end: LocalTime.parse(end))
}

private final class FakeTimerHandle: TimerHandle {
    let identifier: Int
    let token: GenerationToken
    private weak var scheduler: FakeTimerScheduler?

    init(identifier: Int, token: GenerationToken, scheduler: FakeTimerScheduler) {
        self.identifier = identifier
        self.token = token
        self.scheduler = scheduler
    }

    func cancel() {
        scheduler?.cancel(identifier)
    }
}

@MainActor
// All accesses to this test fake stay on the main actor.
final class FakeTimerScheduler: @preconcurrency TimeProviding, TimerScheduling, @unchecked Sendable {
    private struct Entry {
        let handle: FakeTimerHandle
        let fireDate: Date
        let callback: @MainActor (GenerationToken) -> Void
    }

    var now: Date
    let calendar: Calendar
    private var nextIdentifier = 0
    private var entries: [Int: Entry] = [:]
    private var captures: [(GenerationToken, @MainActor (GenerationToken) -> Void)] = []

    init(now: Date = testDate("2026-12-18T12:00:00Z"), calendar: Calendar = testCalendar()) {
        self.now = now
        self.calendar = calendar
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        nextIdentifier += 1
        let handle = FakeTimerHandle(identifier: nextIdentifier, token: token, scheduler: self)
        entries[nextIdentifier] = Entry(handle: handle, fireDate: fireDate, callback: callback)
        captures.append((token, callback))
        return handle
    }

    @MainActor
    fileprivate func cancel(_ identifier: Int) {
        entries.removeValue(forKey: identifier)
    }

    @MainActor
    func advance(by interval: TimeInterval) {
        let target = now.addingTimeInterval(interval)
        while let next = entries.values
            .filter({ $0.fireDate <= target })
            .sorted(by: { lhs, rhs in
                if lhs.fireDate == rhs.fireDate {
                    return lhs.handle.identifier < rhs.handle.identifier
                }
                return lhs.fireDate < rhs.fireDate
            })
            .first {
            entries.removeValue(forKey: next.handle.identifier)
            now = max(now, next.fireDate)
            next.callback(next.handle.token)
        }
        now = max(now, target)
    }

    @MainActor
    func consume(token: GenerationToken) {
        entries = entries.filter { $0.value.handle.token != token }
    }

    @MainActor
    func moveTime(to date: Date) {
        now = max(now, date)
    }

    @MainActor
    func pendingCount(for resource: ManagedResource) -> Int {
        entries.values.filter { $0.handle.token.resource == resource }.count
    }

    @MainActor
    func pendingToken(for resource: ManagedResource) -> GenerationToken? {
        entries.values.map(\.handle.token).filter { $0.resource == resource }.first
    }

    @MainActor
    func pendingFireDate(for resource: ManagedResource) -> Date? {
        entries.values.filter { $0.handle.token.resource == resource }.map(\.fireDate).first
    }

    @MainActor
    func capturedCallback(for token: GenerationToken) -> (@MainActor (GenerationToken) -> Void)? {
        captures.first { $0.0 == token }?.1
    }
}

final class FakeNativeEffects: NativeGateProviding, UserActivityEffect, NativeActivityEffect {
    var permissionResult = true
    var lockReading: NativeReading<Bool> = .value(false)
    var idleReading: NativeReading<TimeInterval>? = .value(0)
    var declarationError: Error?
    var postError: Error?
    var userActivityStopResults: [Result<Void, Error>] = []

    private(set) var permissionReadCount = 0
    private(set) var lockReadCount = 0
    private(set) var idleReadCount = 0
    private(set) var declarationCount = 0
    private(set) var postCount = 0
    private(set) var userActivityStopCount = 0

    func permissionToPost() -> Bool {
        permissionReadCount += 1
        return permissionResult
    }

    func screenLockReading() -> NativeReading<Bool> {
        lockReadCount += 1
        return lockReading
    }

    func idleTimeReading() -> NativeReading<TimeInterval>? {
        idleReadCount += 1
        return idleReading
    }

    func declareLocalUserActivity() throws {
        declarationCount += 1
        if let declarationError {
            throw declarationError
        }
    }

    func stopLocalUserActivity() throws {
        userActivityStopCount += 1
        if !userActivityStopResults.isEmpty {
            try userActivityStopResults.removeFirst().get()
        }
    }

    func postZeroDeltaMouseMoved() throws {
        postCount += 1
        if let postError {
            throw postError
        }
    }
}

final class FakeSleepService: SleepPreventionService {
    private struct Start {
        let token: GenerationToken
        let completion: @Sendable (ServiceCompletion) -> Void
    }

    var startError: Error?
    private(set) var startTokens: [GenerationToken] = []
    private(set) var stopTokens: [GenerationToken] = []
    private var starts: [Start] = []

    func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        startTokens.append(token)
        starts.append(Start(token: token, completion: completion))
        if let startError {
            throw startError
        }
    }

    func stop(token: GenerationToken) {
        stopTokens.append(token)
    }

    @MainActor
    func complete(_ token: GenerationToken, exitStatus: Int32?, failureReason: String?) throws {
        let start = try XCTUnwrap(starts.last { $0.token == token })
        start.completion(
            ServiceCompletion(token: token, exitStatus: exitStatus, failureReason: failureReason)
        )
    }
}

final class FakeVPNService: VPNService {
    private struct Start {
        let token: GenerationToken
        let completion: @Sendable (ServiceCompletion) -> Void
    }

    var startError: Error?
    private(set) var startedHosts: [String] = []
    private(set) var startTokens: [GenerationToken] = []
    private(set) var stopTokens: [GenerationToken] = []
    private var starts: [Start] = []

    func start(
        host: String,
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        startedHosts.append(host)
        startTokens.append(token)
        starts.append(Start(token: token, completion: completion))
        if let startError {
            throw startError
        }
    }

    func stop(token: GenerationToken) {
        stopTokens.append(token)
    }

    @MainActor
    func complete(_ token: GenerationToken, exitStatus: Int32?, failureReason: String?) throws {
        let start = try XCTUnwrap(starts.last { $0.token == token })
        start.completion(
            ServiceCompletion(token: token, exitStatus: exitStatus, failureReason: failureReason)
        )
    }
}

final class SpySettingsStore: SettingsStoring {
    var loadResult: Result<MouserSettings?, Error> = .success(nil)
    var saveError: Error?
    var saveObserver: (() -> Void)?
    private(set) var loadCallCount = 0
    private(set) var savedSettings: [MouserSettings] = []

    func loadSettings() throws -> MouserSettings? {
        loadCallCount += 1
        return try loadResult.get()
    }

    func saveSettings(_ settings: MouserSettings) throws {
        savedSettings.append(settings)
        saveObserver?()
        if let saveError {
            throw saveError
        }
    }
}

@MainActor
final class EngineHarness<Store: SettingsStoring> {
    let scheduler: FakeTimerScheduler
    let native: FakeNativeEffects
    let sleep: FakeSleepService
    let vpn: FakeVPNService
    let store: Store
    let engine: MouserEngine

    init(store: Store, now: Date = testDate("2026-12-18T12:00:00Z")) {
        let scheduler = FakeTimerScheduler(now: now)
        let native = FakeNativeEffects()
        let sleep = FakeSleepService()
        let vpn = FakeVPNService()
        self.scheduler = scheduler
        self.native = native
        self.sleep = sleep
        self.vpn = vpn
        self.store = store
        self.engine = MouserEngine(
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
    }

    func completeVPN(
        _ token: GenerationToken,
        exitStatus: Int32? = 0,
        failureReason: String? = nil
    ) throws {
        try vpn.complete(token, exitStatus: exitStatus, failureReason: failureReason)
    }

    func completeSleep(
        _ token: GenerationToken,
        exitStatus: Int32? = 0,
        failureReason: String? = nil
    ) throws {
        try sleep.complete(token, exitStatus: exitStatus, failureReason: failureReason)
    }
}

extension EngineHarness where Store == SpySettingsStore {
    convenience init(now: Date = testDate("2026-12-18T12:00:00Z")) {
        self.init(store: SpySettingsStore(), now: now)
    }
}
