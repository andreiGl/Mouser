import CoreFoundation
import CoreGraphics
import Foundation
import IOKit
import MouserCore

public struct NativePropertyResponse {
    public let status: kern_return_t
    public let properties: [String: Any]?

    public init(status: kern_return_t, properties: [String: Any]?) {
        self.status = status
        self.properties = properties
    }
}

public protocol NativeIdleBackend {
    associatedtype Service

    func matchingService(named name: String) -> Service?
    func copyProperties(of service: Service) -> NativePropertyResponse
    @discardableResult func releaseService(_ service: Service) -> kern_return_t
}

public protocol NativeSessionBackend {
    func copyCurrentSessionDictionary() -> [String: Any]?
}

public final class NativeSessionAdapter<
    IdleBackend: NativeIdleBackend,
    SessionBackend: NativeSessionBackend
>: NativeSessionReading {
    private let idleBackend: IdleBackend
    private let sessionBackend: SessionBackend

    public init(idleBackend: IdleBackend, sessionBackend: SessionBackend) {
        self.idleBackend = idleBackend
        self.sessionBackend = sessionBackend
    }

    public func idleTimeReading() -> NativeReading<TimeInterval> {
        guard let service = idleBackend.matchingService(named: NativeAPISemantics.idleServiceName) else {
            return .unavailable("IOHIDSystem is unavailable")
        }
        let response = idleBackend.copyProperties(of: service)
        let releaseStatus = idleBackend.releaseService(service)
        guard releaseStatus == KERN_SUCCESS else {
            return .unavailable("IOHIDSystem release failed with status \(releaseStatus)")
        }
        guard response.status == KERN_SUCCESS else {
            return .unavailable("HIDIdleTime property read failed with status \(response.status)")
        }
        guard let properties = response.properties else {
            return .unavailable("IOHIDSystem properties are unavailable")
        }
        return HIDIdleTimeConverter.seconds(from: properties)
    }

    public func screenLockReading() -> NativeReading<Bool> {
        guard let session = sessionBackend.copyCurrentSessionDictionary() else {
            return .unavailable("The current session dictionary is unavailable")
        }
        return .value(session[NativeAPISemantics.screenLockedSessionKey] != nil)
    }
}

public final class SystemIdleBackend: NativeIdleBackend {
    public init() {}

    public func matchingService(named name: String) -> io_service_t? {
        let matching = IOServiceMatching(name)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        return service == 0 ? nil : service
    }

    public func copyProperties(of service: io_service_t) -> NativePropertyResponse {
        var properties: Unmanaged<CFMutableDictionary>?
        let status = IORegistryEntryCreateCFProperties(
            service,
            &properties,
            kCFAllocatorDefault,
            0
        )
        let dictionary = properties?.takeRetainedValue() as? [String: Any]
        return NativePropertyResponse(status: status, properties: dictionary)
    }

    @discardableResult
    public func releaseService(_ service: io_service_t) -> kern_return_t {
        IOObjectRelease(service)
    }
}

public final class SystemSessionBackend: NativeSessionBackend {
    public init() {}

    public func copyCurrentSessionDictionary() -> [String: Any]? {
        guard let session = CGSessionCopyCurrentDictionary() else {
            return nil
        }
        return session as? [String: Any]
    }
}

private enum HIDIdleTimeConverter {
    static func seconds(from properties: [String: Any]) -> NativeReading<TimeInterval> {
        guard let value = properties[NativeAPISemantics.idleTimeProperty] else {
            return .unavailable("HIDIdleTime is missing")
        }
        let cfValue = value as CFTypeRef
        guard CFGetTypeID(cfValue) == CFNumberGetTypeID() else {
            return .unavailable("HIDIdleTime is not a CFNumber")
        }
        let number = unsafeDowncast(cfValue, to: CFNumber.self)
        var nanoseconds: Int64 = 0
        guard CFNumberGetValue(number, .sInt64Type, &nanoseconds) else {
            return .unavailable("HIDIdleTime requires a lossless Int64 conversion")
        }
        guard nanoseconds >= 0 else {
            return .unavailable("HIDIdleTime is negative")
        }
        let seconds = Double(nanoseconds) / 1_000_000_000
        guard seconds.isFinite else {
            return .unavailable("HIDIdleTime is not finite")
        }
        return .value(seconds)
    }
}
