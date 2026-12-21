import Foundation
import MouserCore

public enum ProcessRequestError: Error, Equatable {
    case invalidVPNHost
}

public struct ProcessRequest: Equatable, Sendable {
    public let executablePath: String
    public let arguments: [String]
    public let timeout: TimeInterval?
    public let terminationTimeout: TimeInterval

    init(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval?,
        terminationTimeout: TimeInterval
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.timeout = timeout
        self.terminationTimeout = terminationTimeout
    }

    public static func caffeinate(appProcessID: Int32) -> ProcessRequest {
        ProcessRequest(
            executablePath: "/usr/bin/caffeinate",
            arguments: ["-dims", "-w", String(appProcessID)],
            timeout: nil,
            terminationTimeout: 5
        )
    }

    public static func vpnPing(host: String) throws -> ProcessRequest {
        guard VPNHostValidator.isValid(host) else {
            throw ProcessRequestError.invalidVPNHost
        }
        // /sbin/ping supports only IPv4. A valid host that contains a colon is an IPv6 address.
        // ping6 has no overall timeout option, so the request timeout bounds it.
        if host.contains(":") {
            return ProcessRequest(
                executablePath: "/sbin/ping6",
                arguments: ["-c", "1", host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))],
                timeout: 5,
                terminationTimeout: 5
            )
        }
        return ProcessRequest(
            executablePath: "/sbin/ping",
            arguments: ["-c", "1", "-t", "3", host],
            timeout: 5,
            terminationTimeout: 5
        )
    }
}

public struct OperationToken: Hashable, Sendable {
    public let ownerID: UUID
    public let generation: UInt64

    public init(ownerID: UUID, generation: UInt64) {
        self.ownerID = ownerID
        self.generation = generation
    }
}

public enum ProcessCollectionOutcome: Equatable, Sendable {
    case collected
    case unresolved
}

public struct ProcessTermination: Equatable, Sendable {
    public let token: OperationToken
    public let exitStatus: Int32?
    public let failureReason: String?
    public let collectionOutcome: ProcessCollectionOutcome
    public let cleanupIssueReason: String?

    public init(
        token: OperationToken,
        exitStatus: Int32?,
        failureReason: String?,
        collectionOutcome: ProcessCollectionOutcome = .collected,
        cleanupIssueReason: String? = nil
    ) {
        self.token = token
        self.exitStatus = exitStatus
        self.failureReason = failureReason
        self.collectionOutcome = collectionOutcome
        self.cleanupIssueReason = cleanupIssueReason
    }
}

public enum ProcessCollectionResult: Equatable, Sendable {
    case collected(exitStatus: Int32?, failureReason: String?)
    case unresolved(String)
}

public enum ProcessServiceStartError: Error, Equatable {
    case cleanupPending(resource: ManagedResource, pendingToken: GenerationToken)
    case resourceBusy(resource: ManagedResource, activeToken: GenerationToken)
}

public protocol OwnedProcessManaging {
    /// Registers termination handling before launch and performs waits off the main thread.
    func start(
        request: ProcessRequest,
        token: OperationToken,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) throws

    /// Uses SIGTERM, a bounded wait, then SIGKILL before serialized terminal-state collection.
    func stop(token: OperationToken)
}
