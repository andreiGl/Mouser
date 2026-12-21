import Foundation
import MouserCore

public struct ProcessCleanupIssue: Equatable, Sendable {
    public let token: GenerationToken
    public let resource: ManagedResource
    public let outcome: ProcessCollectionOutcome
    public let exitStatus: Int32?
    public let reason: String

    public init(
        token: GenerationToken,
        resource: ManagedResource,
        outcome: ProcessCollectionOutcome,
        exitStatus: Int32?,
        reason: String
    ) {
        self.token = token
        self.resource = resource
        self.outcome = outcome
        self.exitStatus = exitStatus
        self.reason = reason
    }
}

@MainActor
public final class ProcessCleanupIssueObserver {
    public private(set) var issuesByResource: [ManagedResource: ProcessCleanupIssue] = [:]
    public var issuesDidChange: (@MainActor () -> Void)?

    public init() {}

    public func issue(for resource: ManagedResource) -> ProcessCleanupIssue? {
        issuesByResource[resource]
    }

    func record(_ issue: ProcessCleanupIssue) {
        if let existing = issuesByResource[issue.resource], existing.token == issue.token {
            return
        }
        issuesByResource[issue.resource] = issue
        issuesDidChange?()
    }

    /// Clears the issue after a later process, or a late collection, finishes cleanly.
    func resolve(_ resource: ManagedResource) {
        guard issuesByResource.removeValue(forKey: resource) != nil else {
            return
        }
        issuesDidChange?()
    }
}
