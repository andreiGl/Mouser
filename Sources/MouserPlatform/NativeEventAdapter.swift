import CoreGraphics
import Foundation
import MouserCore

public protocol NativeEventBackend {
    associatedtype Source
    associatedtype Event

    func preflightPostEventAccess() -> Bool
    func requestPostEventAccess() -> Bool
    func makeEventSource(stateID: CGEventSourceStateID) -> Source?
    func makePointerEvent() -> Event?
    func location(of event: Event) -> CGPoint
    func makeMouseEvent(
        source: Source,
        type: CGEventType,
        position: CGPoint,
        button: CGMouseButton
    ) -> Event?
    func setIntegerField(_ field: CGEventField, value: Int64, event: Event)
    func post(event: Event, tap: CGEventTapLocation)
}

public final class NativeEventAdapter<Backend: NativeEventBackend>:
    NativeEventAccessProviding, NativeActivityEffect {
    private let backend: Backend

    public init(backend: Backend) {
        self.backend = backend
    }

    public func preflightPostEventAccess() -> Bool {
        backend.preflightPostEventAccess()
    }

    public func requestPostEventAccess() -> Bool {
        backend.requestPostEventAccess()
    }

    public func postZeroDeltaMouseMoved() throws {
        guard backend.preflightPostEventAccess() else {
            throw NativeActionError.permissionDenied
        }
        guard let source = backend.makeEventSource(stateID: .hidSystemState) else {
            throw NativeActionError.nativeFailure("Event source creation failed")
        }
        guard let pointerEvent = backend.makePointerEvent() else {
            throw NativeActionError.nativeFailure("Pointer event creation failed")
        }
        let point = backend.location(of: pointerEvent)
        guard let event = backend.makeMouseEvent(
            source: source,
            type: .mouseMoved,
            position: point,
            button: .left
        ) else {
            throw NativeActionError.nativeFailure("Mouse event creation failed")
        }
        backend.setIntegerField(.mouseEventDeltaX, value: 0, event: event)
        backend.setIntegerField(.mouseEventDeltaY, value: 0, event: event)
        backend.post(event: event, tap: .cghidEventTap)
    }
}

public final class NativeGateAdapter: NativeGateProviding {
    private let access: NativeEventAccessProviding
    private let readings: NativeSessionReading

    public init(access: NativeEventAccessProviding, readings: NativeSessionReading) {
        self.access = access
        self.readings = readings
    }

    public func permissionToPost() -> Bool {
        access.preflightPostEventAccess()
    }

    public func screenLockReading() -> NativeReading<Bool> {
        readings.screenLockReading()
    }

    public func idleTimeReading() -> NativeReading<TimeInterval>? {
        readings.idleTimeReading()
    }
}

public final class CoreGraphicsEventBackend: NativeEventBackend {
    public init() {}

    public func preflightPostEventAccess() -> Bool {
        CGPreflightPostEventAccess()
    }

    public func requestPostEventAccess() -> Bool {
        CGRequestPostEventAccess()
    }

    public func makeEventSource(stateID: CGEventSourceStateID) -> CGEventSource? {
        CGEventSource(stateID: .hidSystemState)
    }

    public func makePointerEvent() -> CGEvent? {
        CGEvent(source: nil)
    }

    public func location(of event: CGEvent) -> CGPoint {
        event.location
    }

    public func makeMouseEvent(
        source: CGEventSource,
        type: CGEventType,
        position: CGPoint,
        button: CGMouseButton
    ) -> CGEvent? {
        CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: position,
            mouseButton: button
        )
    }

    public func setIntegerField(_ field: CGEventField, value: Int64, event: CGEvent) {
        event.setIntegerValueField(field, value: value)
    }

    public func post(event: CGEvent, tap: CGEventTapLocation) {
        // CGEventPost(tap, event) is imported as event.post(tap:).
        event.post(tap: tap)
    }
}
