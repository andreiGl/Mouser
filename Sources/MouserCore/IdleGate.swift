import Foundation

public enum IdleGate {
    public static func permitsActivity(
        settings: MouserSettings,
        idleSeconds provider: () -> NativeReading<TimeInterval>?
    ) throws -> Bool {
        guard let threshold = settings.nativeIdleThreshold else {
            return true
        }
        guard let reading = provider() else {
            throw NativeActionError.idleUnavailable("Idle time is unavailable")
        }

        switch reading {
        case .unavailable(let reason):
            throw NativeActionError.idleUnavailable(reason)
        case .value(let idleSeconds):
            guard idleSeconds.isFinite, idleSeconds >= 0 else {
                throw NativeActionError.idleUnavailable("Idle time must be a non-negative finite value")
            }
            return idleSeconds >= threshold
        }
    }
}
