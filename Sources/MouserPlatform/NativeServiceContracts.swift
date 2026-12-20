import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import MouserCore

public enum NativeAPISemantics {
    public static let eventSourceStateID: CGEventSourceStateID = .hidSystemState
    public static let eventTapLocation: CGEventTapLocation = .cghidEventTap
    public static let mouseMovedEventType: CGEventType = .mouseMoved
    public static let idleServiceName = "IOHIDSystem"
    public static let idleTimeProperty = "HIDIdleTime"
    public static let screenLockedSessionKey = "CGSSessionScreenIsLocked"
}

public protocol NativeEventAccessProviding {
    /// Uses CGPreflightPostEventAccess without changing permission state.
    func preflightPostEventAccess() -> Bool

    /// Uses CGRequestPostEventAccess only after an explicit user action.
    func requestPostEventAccess() -> Bool
}

public protocol NativeSessionReading {
    /// Uses CGSessionCopyCurrentDictionary and exposes unreadable lock state.
    func screenLockReading() -> NativeReading<Bool>

    /// Uses IOHIDSystem HIDIdleTime and exposes unreadable data.
    func idleTimeReading() -> NativeReading<TimeInterval>
}

public protocol NativeUserActivityAsserting {
    /// Tracks the ID returned by IOPMAssertionDeclareUserActivity with kIOPMUserActiveLocal.
    var userActivityAssertionID: IOPMAssertionID? { get }

    func releaseUserActivityAssertion() throws
}
