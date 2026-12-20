import Foundation

public enum NativeReading<Value: Equatable & Sendable>: Equatable, Sendable {
    case value(Value)
    case unavailable(String)
}

public enum NativeActionError: Error, Equatable, Sendable {
    case permissionDenied
    case idleUnavailable(String)
    case lockStateUnavailable(String)
    case nativeFailure(String)
    case userActivityReleaseFailed(String)
}

/// A posted event confirms neither receipt by another application nor third-party presence.
public enum NativeActionResult: Equatable, Sendable {
    case suppressed(reason: String)
    case posted(at: Date)
}

public protocol NativeGateProviding {
    func permissionToPost() -> Bool
    func screenLockReading() -> NativeReading<Bool>
    func idleTimeReading() -> NativeReading<TimeInterval>?
}

public protocol UserActivityEffect {
    func declareLocalUserActivity() throws
    func stopLocalUserActivity() throws
}

public protocol NativeActivityEffect {
    func postZeroDeltaMouseMoved() throws
}
