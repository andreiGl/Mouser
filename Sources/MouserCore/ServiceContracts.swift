import Foundation

public enum ManagedResource: Hashable, Sendable {
    case nativeActivity
    case sleepPrevention
    case vpn
}

public struct GenerationToken: Hashable, Sendable {
    public let ownerID: UUID
    public let resource: ManagedResource
    public let generation: UInt64
    public let operationID: UInt64

    public init(ownerID: UUID, resource: ManagedResource, generation: UInt64, operationID: UInt64) {
        self.ownerID = ownerID
        self.resource = resource
        self.generation = generation
        self.operationID = operationID
    }
}

public struct ServiceCompletion: Hashable, Sendable {
    public let token: GenerationToken
    public let exitStatus: Int32?
    public let failureReason: String?

    public init(token: GenerationToken, exitStatus: Int32?, failureReason: String?) {
        self.token = token
        self.exitStatus = exitStatus
        self.failureReason = failureReason
    }
}

public enum ServiceError: Error, Equatable, Sendable {
    case startFailed(String)
    case exited(status: Int32?, reason: String?)
}

public protocol SleepPreventionService {
    /// Completion must return on the main actor after start returns.
    func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws
    func stop(token: GenerationToken)
    @MainActor func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void)
}

public extension SleepPreventionService {
    @MainActor
    func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        completion()
    }
}

public protocol VPNService {
    /// Completion must return on the main actor after start returns.
    func start(
        host: String,
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws
    func stop(token: GenerationToken)
    @MainActor func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void)
}

public extension VPNService {
    @MainActor
    func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        completion()
    }
}
