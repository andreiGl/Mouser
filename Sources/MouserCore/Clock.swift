import Foundation

public protocol TimeProviding: Sendable {
    var now: Date { get }
    var calendar: Calendar { get }
}

public struct SystemTimeProvider: TimeProviding {
    public init() {}

    public var now: Date { Date() }

    public var calendar: Calendar { .current }
}
