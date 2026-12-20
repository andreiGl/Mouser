import Foundation

public enum ActivityPauseReason: Hashable, Sendable {
    case dailySlackInterval
    case slackWeekend
    case idleThresholdNotMet
    case screenLocked
    case permissionDenied
    case nativeFailure(String)
}

public struct EngineState: Equatable, Sendable {
    public internal(set) var settings: MouserSettings
    public internal(set) var activityPauseReasons: Set<ActivityPauseReason>
    public internal(set) var nativeActionError: NativeActionError?
    public internal(set) var nativeEvaluationSequence: UInt64
    public internal(set) var userActivityCleanupError: NativeActionError?
    public internal(set) var isShutdown: Bool
    public internal(set) var sleepPreventionError: ServiceError?
    public internal(set) var vpnError: ServiceError?
    public internal(set) var persistenceError: SettingsPersistenceError?
    public internal(set) var lastNativeActionResult: NativeActionResult?
    public internal(set) var lastVPNCompletion: ServiceCompletion?
    public internal(set) var activityTimerOwnerID: UUID?
    public internal(set) var activityTimerGeneration: UInt64?
    public internal(set) var activityTimerOperationID: UInt64?
    public internal(set) var nativeGeneration: UInt64
    public internal(set) var sleepGeneration: UInt64
    public internal(set) var vpnGeneration: UInt64
    public internal(set) var sleepPreventionActive: Bool
    public internal(set) var vpnActive: Bool

    public var activityPauseReason: ActivityPauseReason? {
        if nativeActionError == .permissionDenied {
            return .permissionDenied
        }
        if let nativeActionError {
            return .nativeFailure(String(describing: nativeActionError))
        }
        for reason in [
            ActivityPauseReason.permissionDenied,
            .screenLocked,
            .idleThresholdNotMet,
            .dailySlackInterval,
            .slackWeekend
        ] where activityPauseReasons.contains(reason) {
            return reason
        }
        return nil
    }

    public init(settings: MouserSettings = .initial) {
        self.settings = settings
        activityPauseReasons = []
        nativeActionError = nil
        nativeEvaluationSequence = 0
        userActivityCleanupError = nil
        isShutdown = false
        sleepPreventionError = nil
        vpnError = nil
        persistenceError = nil
        lastNativeActionResult = nil
        lastVPNCompletion = nil
        activityTimerOwnerID = nil
        activityTimerGeneration = nil
        activityTimerOperationID = nil
        nativeGeneration = 0
        sleepGeneration = 0
        vpnGeneration = 0
        sleepPreventionActive = false
        vpnActive = false
    }
}

@MainActor
public protocol EngineCoordinating: AnyObject {
    var state: EngineState { get }

    func restore()
    func setEnabled(_ enabled: Bool)
    func apply(settings: MouserSettings)
    func reconcile()
    func activityTimerFired(token: GenerationToken)
    func vpnTimerFired(token: GenerationToken)
    func sleepCompleted(_ completion: ServiceCompletion)
    func vpnCompleted(_ completion: ServiceCompletion)
    func wake()
    func shutdown()
    func shutdown(completion: @escaping @MainActor @Sendable () -> Void)
}

public extension EngineCoordinating {
    func shutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        shutdown()
        completion()
    }
}
