import Foundation
import MouserCore

public struct MainActorServiceCompletionDelivery {
    public init() {}

    public func deliver(_ callback: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated(callback)
        }
    }
}

private final class ProcessRegistration: @unchecked Sendable {
    let coreToken: GenerationToken
    let completion: @Sendable (ServiceCompletion) -> Void
    var stopping = false
    var consumed = false

    init(coreToken: GenerationToken, completion: @escaping @Sendable (ServiceCompletion) -> Void) {
        self.coreToken = coreToken
        self.completion = completion
    }
}

private final class ProcessServiceAdapter: @unchecked Sendable {
    private let resource: ManagedResource
    private let processManager: OwnedProcessManaging
    private let issueObserver: ProcessCleanupIssueObserver
    private let completionDelivery: MainActorServiceCompletionDelivery
    private let lock = NSLock()
    private var active: ProcessRegistration?
    private var registrations: [OperationToken: ProcessRegistration] = [:]
    private var shutdownWaiters: [@MainActor @Sendable () -> Void] = []

    init(
        resource: ManagedResource,
        processManager: OwnedProcessManaging,
        issueObserver: ProcessCleanupIssueObserver,
        completionDelivery: MainActorServiceCompletionDelivery
    ) {
        self.resource = resource
        self.processManager = processManager
        self.issueObserver = issueObserver
        self.completionDelivery = completionDelivery
    }

    func start(
        request: ProcessRequest,
        coreToken: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        lock.lock()
        if let active {
            let error: ProcessServiceStartError
            if active.consumed || active.stopping {
                error = .cleanupPending(resource: resource, pendingToken: active.coreToken)
            } else {
                error = .resourceBusy(resource: resource, activeToken: active.coreToken)
            }
            lock.unlock()
            throw error
        }
        let token = OperationToken(ownerID: coreToken.ownerID, generation: coreToken.operationID)
        let registration = ProcessRegistration(coreToken: coreToken, completion: completion)
        registrations[token] = registration
        active = registration
        do {
            try processManager.start(request: request, token: token) { [weak self] termination in
                self?.receive(termination)
            }
            lock.unlock()
        } catch {
            registrations.removeValue(forKey: token)
            active = nil
            lock.unlock()
            throw error
        }
    }

    func stop(coreToken: GenerationToken) {
        lock.lock()
        guard let active, active.coreToken == coreToken, !active.consumed else {
            lock.unlock()
            return
        }
        active.stopping = true
        let token = OperationToken(ownerID: coreToken.ownerID, generation: coreToken.operationID)
        lock.unlock()
        processManager.stop(token: token)
    }

    @MainActor
    func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        lock.lock()
        if registrations.values.contains(where: { !$0.consumed }) {
            shutdownWaiters.append(completion)
            lock.unlock()
            return
        }
        lock.unlock()
        completion()
    }

    private func receive(_ termination: ProcessTermination) {
        lock.lock()
        guard let registration = registrations[termination.token] else {
            lock.unlock()
            return
        }
        if registration.consumed {
            guard termination.collectionOutcome == .collected else {
                lock.unlock()
                return
            }
            registrations.removeValue(forKey: termination.token)
            if active === registration {
                active = nil
            }
            let observer = issueObserver
            let resource = resource
            let isClean = termination.cleanupIssueReason == nil
            lock.unlock()
            if isClean {
                completionDelivery.deliver { observer.resolve(resource) }
            }
            return
        }
        registration.consumed = true
        if termination.collectionOutcome == .collected {
            registrations.removeValue(forKey: termination.token)
            if active === registration {
                active = nil
            }
        }
        let coreToken = registration.coreToken
        let completion = registration.completion
        let observer = issueObserver
        let serviceCompletion = ServiceCompletion(
            token: coreToken,
            exitStatus: termination.exitStatus,
            failureReason: termination.failureReason
        )
        let issue = termination.cleanupIssueReason.map { reason in
            ProcessCleanupIssue(
                token: coreToken,
                resource: resource,
                outcome: termination.collectionOutcome,
                exitStatus: termination.exitStatus,
                reason: reason
            )
        }
        let resource = resource
        let waiters = readyShutdownWaitersLocked()
        lock.unlock()

        completionDelivery.deliver {
            if let issue {
                observer.record(issue)
            } else {
                observer.resolve(resource)
            }
            completion(serviceCompletion)
        }
        for waiter in waiters {
            completionDelivery.deliver(waiter)
        }
    }

    private func readyShutdownWaitersLocked() -> [@MainActor @Sendable () -> Void] {
        guard !registrations.values.contains(where: { !$0.consumed }) else {
            return []
        }
        let waiters = shutdownWaiters
        shutdownWaiters.removeAll()
        return waiters
    }
}

public final class SleepProcessService: SleepPreventionService {
    private let adapter: ProcessServiceAdapter

    public init(
        appProcessID: Int32,
        processManager: OwnedProcessManaging,
        issueObserver: ProcessCleanupIssueObserver,
        completionDelivery: MainActorServiceCompletionDelivery
    ) {
        self.appProcessID = appProcessID
        adapter = ProcessServiceAdapter(
            resource: .sleepPrevention,
            processManager: processManager,
            issueObserver: issueObserver,
            completionDelivery: completionDelivery
        )
    }

    private let appProcessID: Int32

    public func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        try adapter.start(
            request: .caffeinate(appProcessID: appProcessID),
            coreToken: token,
            completion: completion
        )
    }

    public func stop(token: GenerationToken) {
        adapter.stop(coreToken: token)
    }

    @MainActor
    public func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        adapter.waitForShutdown(completion: completion)
    }
}

public final class VPNProcessService: VPNService {
    private let adapter: ProcessServiceAdapter

    public init(
        processManager: OwnedProcessManaging,
        issueObserver: ProcessCleanupIssueObserver,
        completionDelivery: MainActorServiceCompletionDelivery
    ) {
        adapter = ProcessServiceAdapter(
            resource: .vpn,
            processManager: processManager,
            issueObserver: issueObserver,
            completionDelivery: completionDelivery
        )
    }

    public func start(
        host: String,
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        try adapter.start(
            request: ProcessRequest.vpnPing(host: host),
            coreToken: token,
            completion: completion
        )
    }

    public func stop(token: GenerationToken) {
        adapter.stop(coreToken: token)
    }

    @MainActor
    public func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        adapter.waitForShutdown(completion: completion)
    }
}
