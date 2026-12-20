import Foundation

public enum OwnedProcessStartError: Error {
    case duplicateToken(OperationToken)
    case invalidProcessIdentifier
}

private enum OwnedProcessState {
    case launching
    case running
    case termGrace
    case postKillCollection
    case collecting
    case awaitingReaders
    case finished
}

private final class OwnedProcessOperation<Child: AnyObject>: @unchecked Sendable {
    let token: OperationToken
    let request: ProcessRequest
    let timing: ProcessCleanupTiming
    let terminationHandler: @Sendable (ProcessTermination) -> Void
    var state = OwnedProcessState.launching
    var child: Child?
    var outputOwner: ProcessOutputOwner?
    var processID: Int32?
    var launchUptimeNanoseconds: UInt64?
    var retainedOutput = Data()
    var drainedByteCount = 0
    var completedReaders: Set<ProcessOutputStream> = []
    var readerErrors: [ProcessOutputStream: String] = [:]
    var outputClosed = false
    var outputCloseReason: String?
    var applicationDeadline: ProcessDeadlineHandle?
    var graceDeadline: ProcessDeadlineHandle?
    var cleanupDeadline: ProcessDeadlineHandle?
    var readerDeadline: ProcessDeadlineHandle?
    var finalDeadline: UInt64?
    var graceInterval: UInt64?
    var collectionStarted = false
    var processResult: ProcessCollectionResult?
    var processResultConsumed = false
    var finalCompletionEmitted = false
    var stopRequested = false
    var applicationTimedOut = false
    var terminationObserved = false
    var signalReasons: [String] = []

    init(
        token: OperationToken,
        request: ProcessRequest,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) {
        self.token = token
        self.request = request
        self.timing = ProcessCleanupTiming(request: request)
        self.terminationHandler = terminationHandler
    }
}

final class OwnedProcessManager<Backend: OwnedProcessBackend>: OwnedProcessManaging, @unchecked Sendable {
    private typealias Operation = OwnedProcessOperation<Backend.Child>

    private let backend: Backend
    private let signaling: ProcessSignaling
    private let deadlineScheduler: ProcessDeadlineScheduling
    private let ownerQueue: DispatchQueue
    private let outputConfiguration: ProcessOutputConfiguration
    private let lock = NSLock()
    private var operations: [OperationToken: Operation] = [:]

    init(
        backend: Backend,
        signaling: ProcessSignaling,
        deadlineScheduler: ProcessDeadlineScheduling,
        ownerQueue: DispatchQueue,
        outputConfiguration: ProcessOutputConfiguration = .nullDevice
    ) {
        self.backend = backend
        self.signaling = signaling
        self.deadlineScheduler = deadlineScheduler
        self.ownerQueue = ownerQueue
        self.outputConfiguration = outputConfiguration
    }

    public func start(
        request: ProcessRequest,
        token: OperationToken,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) throws {
        let operation = Operation(token: token, request: request, terminationHandler: terminationHandler)
        try withLock {
            guard operations[token] == nil else {
                throw OwnedProcessStartError.duplicateToken(token)
            }
            operations[token] = operation
        }
        do {
            let child = try backend.makeChild(request: request, output: outputConfiguration) { [weak self] in
                self?.enqueueTermination(token)
            }
            let output = try backend.makeOutputOwner(
                child: child,
                configuration: outputConfiguration,
                token: token,
                onData: { [weak self] stream, data in
                    self?.enqueueOutputData(data, stream: stream, token: token)
                },
                onCompletion: { [weak self] stream, error in
                    self?.enqueueReaderCompletion(stream: stream, error: error, token: token)
                }
            )
            withLock {
                operation.child = child
                operation.outputOwner = output
            }
            try backend.run(child)
            let processID = backend.processIdentifier(of: child)
            guard processID > 0 else {
                throw OwnedProcessStartError.invalidProcessIdentifier
            }
            let launchTime = deadlineScheduler.uptimeNanoseconds
            withLock {
                operation.processID = processID
                operation.launchUptimeNanoseconds = launchTime
                if let timeout = operation.request.timeout {
                    operation.applicationDeadline = deadlineScheduler.schedule(
                        at: absoluteDeadline(after: timeout, from: launchTime)
                    ) { [weak self] in
                        self?.enqueueApplicationTimeout(token)
                    }
                }
            }
            ownerQueue.async { [weak self] in
                self?.installLaunch(token)
            }
        } catch {
            let childAndOutput = withLock {
                operations.removeValue(forKey: token)
                return (operation.child, operation.outputOwner)
            }
            if let child = childAndOutput.0 {
                backend.detachTerminationHandler(child)
            }
            if let output = childAndOutput.1 {
                output.detach()
                try? output.close()
            }
            throw error
        }
    }

    public func stop(token: OperationToken) {
        let requestedAt = deadlineScheduler.uptimeNanoseconds
        withLock {
            guard let operation = operations[token] else {
                return
            }
            prepareTerminationDeadlinesLocked(operation, startedAt: requestedAt)
        }
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token] else {
                    return
                }
                beginTerminationCleanup(operation, applicationTimeout: false, startedAt: requestedAt)
            }
        }
    }

    func outputSnapshot(for token: OperationToken) -> (retained: Data, drainedByteCount: Int)? {
        withLock {
            guard let operation = operations[token] else {
                return nil
            }
            return (operation.retainedOutput, operation.drainedByteCount)
        }
    }

    private func installLaunch(_ token: OperationToken) {
        withLock {
            guard let operation = operations[token] else {
                return
            }
            operation.state = .running
            if operation.terminationObserved {
                beginCollectionIfPossible(operation)
            }
        }
    }

    private func enqueueTermination(_ token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted,
                      !operation.terminationObserved else {
                    return
                }
                operation.terminationObserved = true
                operation.applicationDeadline?.cancel()
                beginCollectionIfPossible(operation)
            }
        }
    }

    private func enqueueApplicationTimeout(_ token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted else {
                    return
                }
                if let child = operation.child, !backend.isRunning(child) {
                    operation.applicationDeadline?.cancel()
                    beginCollectionIfPossible(operation)
                    return
                }
                operation.applicationTimedOut = true
                beginTerminationCleanup(operation, applicationTimeout: true)
            }
        }
    }

    private func enqueueOutputData(_ data: Data, stream: ProcessOutputStream, token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted,
                      !operation.completedReaders.contains(stream) else {
                    return
                }
                operation.drainedByteCount += data.count
                if case .capture(let retainedByteLimit, _) = outputConfiguration {
                    let remaining = max(0, retainedByteLimit - operation.retainedOutput.count)
                    if remaining > 0 {
                        operation.retainedOutput.append(data.prefix(remaining))
                    }
                }
            }
        }
    }

    private func enqueueReaderCompletion(stream: ProcessOutputStream, error: String?, token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted,
                      !operation.completedReaders.contains(stream) else {
                    return
                }
                operation.completedReaders.insert(stream)
                if let error {
                    operation.readerErrors[stream] = error
                }
                finishOutputAndCompletionIfPossible(operation)
            }
        }
    }

    private func beginTerminationCleanup(
        _ operation: Operation,
        applicationTimeout: Bool,
        startedAt: UInt64? = nil
    ) {
        guard !operation.finalCompletionEmitted, !operation.processResultConsumed else {
            return
        }
        operation.stopRequested = true
        operation.applicationDeadline?.cancel()
        let cleanupStart = startedAt ?? deadlineScheduler.uptimeNanoseconds
        prepareTerminationDeadlinesLocked(operation, startedAt: cleanupStart)
        guard let child = operation.child else {
            return
        }
        if !backend.isRunning(child) {
            beginCollectionIfPossible(operation)
            return
        }
        guard !operation.collectionStarted, operation.state != .termGrace else {
            return
        }
        operation.state = .termGrace
        if sendSignal(SIGTERM, to: operation) {
            beginCollectionIfPossible(operation)
        }
    }

    private func prepareTerminationDeadlinesLocked(_ operation: Operation, startedAt: UInt64) {
        guard operation.finalDeadline == nil, !operation.processResultConsumed,
              !operation.finalCompletionEmitted else {
            return
        }
        let final = absoluteDeadline(after: operation.timing.terminationTimeout, from: startedAt)
        operation.finalDeadline = final
        operation.cleanupDeadline = deadlineScheduler.schedule(at: final) { [weak self] in
            self?.enqueueCleanupDeadline(operation.token)
        }
        let grace = absoluteDeadline(after: operation.timing.termGraceInterval, from: startedAt)
        operation.graceInterval = grace
        operation.graceDeadline = deadlineScheduler.schedule(at: grace) { [weak self] in
            self?.enqueueGraceDeadline(operation.token)
        }
    }

    private func enqueueGraceDeadline(_ token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted,
                      !operation.processResultConsumed, !operation.collectionStarted else {
                    return
                }
                operation.state = .postKillCollection
                if let child = operation.child, !backend.isRunning(child) {
                    beginCollectionIfPossible(operation)
                    return
                }
                _ = sendSignal(SIGKILL, to: operation)
                beginCollectionIfPossible(operation)
            }
        }
    }

    private func sendSignal(_ signal: Int32, to operation: Operation) -> Bool {
        guard !operation.finalCompletionEmitted, !operation.processResultConsumed,
              let processID = operation.processID, processID > 0 else {
            return false
        }
        switch signaling.send(signal, to: processID) {
        case .success:
            return false
        case .failure(let error):
            if error.errno == ESRCH {
                return true
            }
            operation.signalReasons.append("signal \(signal) failed with errno \(error.errno)")
            return false
        }
    }

    private func beginCollectionIfPossible(_ operation: Operation) {
        guard let child = operation.child, !operation.collectionStarted,
              !operation.processResultConsumed, !operation.finalCompletionEmitted else {
            return
        }
        if operation.finalDeadline == nil {
            let final = deadline(after: operation.timing.terminationTimeout)
            operation.finalDeadline = final
            operation.cleanupDeadline = deadlineScheduler.schedule(at: final) { [weak self] in
                self?.enqueueCleanupDeadline(operation.token)
            }
        }
        operation.collectionStarted = true
        operation.applicationDeadline?.cancel()
        if operation.state != .termGrace && operation.state != .postKillCollection {
            operation.state = .collecting
        }
        operation.terminationObserved = true
        backend.collect(child: child) { [weak self] result in
            self?.enqueueProcessResult(result, token: operation.token)
        }
    }

    private func enqueueProcessResult(_ result: ProcessCollectionResult, token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], operation.collectionStarted else {
                    return
                }
                if operation.finalCompletionEmitted {
                    guard operation.processResult?.outcome == .unresolved,
                          case let .collected(exitStatus, failureReason) = result else {
                        return
                    }
                    completeLateCollection(operation, exitStatus: exitStatus, failureReason: failureReason)
                    return
                }
                guard !operation.processResultConsumed else {
                    return
                }
                operation.processResult = result
                operation.processResultConsumed = true
                operation.state = .awaitingReaders
                scheduleReaderDeadlineIfNeeded(operation)
                finishOutputAndCompletionIfPossible(operation)
            }
        }
    }

    private func enqueueCleanupDeadline(_ token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted else {
                    return
                }
                if !operation.processResultConsumed {
                    operation.processResult = .unresolved("Process collection did not finish by its deadline")
                    operation.processResultConsumed = true
                    operation.state = .awaitingReaders
                }
                for stream in readerStreams where !operation.completedReaders.contains(stream) {
                    operation.completedReaders.insert(stream)
                    operation.readerErrors[stream] = "\(name(for: stream)) reader close deadline expired"
                }
                scheduleReaderDeadlineIfNeeded(operation)
                finishOutputAndCompletionIfPossible(operation)
            }
        }
    }

    private func scheduleReaderDeadlineIfNeeded(_ operation: Operation) {
        guard let configuration = captureConfiguration, !readerStreams.isEmpty,
              operation.completedReaders != readerStreams, operation.readerDeadline == nil else {
            return
        }
        let proposed = deadline(after: configuration.readerCloseTimeout)
        let readerDeadline = min(proposed, operation.finalDeadline ?? proposed)
        operation.readerDeadline = deadlineScheduler.schedule(at: readerDeadline) { [weak self] in
            self?.enqueueReaderDeadline(operation.token)
        }
    }

    private func enqueueReaderDeadline(_ token: OperationToken) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard let operation = operations[token], !operation.finalCompletionEmitted,
                      operation.processResultConsumed else {
                    return
                }
                for stream in readerStreams where !operation.completedReaders.contains(stream) {
                    operation.completedReaders.insert(stream)
                    operation.readerErrors[stream] = "\(name(for: stream)) reader close deadline expired"
                }
                finishOutputAndCompletionIfPossible(operation)
            }
        }
    }

    private func finishOutputAndCompletionIfPossible(_ operation: Operation) {
        guard operation.processResultConsumed, operation.completedReaders == readerStreams,
              !operation.outputClosed, !operation.finalCompletionEmitted else {
            return
        }
        operation.outputClosed = true
        operation.readerDeadline?.cancel()
        if let output = operation.outputOwner {
            output.detach()
            do {
                try output.close()
            } catch {
                operation.outputCloseReason = "output close failed: \(error)"
            }
        }
        completeFinalCompletion(operation)
    }

    private func completeFinalCompletion(_ operation: Operation) {
        guard let result = operation.processResult, !operation.finalCompletionEmitted else {
            return
        }
        operation.finalCompletionEmitted = true
        operation.state = .finished
        operation.applicationDeadline?.cancel()
        operation.graceDeadline?.cancel()
        operation.cleanupDeadline?.cancel()
        operation.readerDeadline?.cancel()
        if let child = operation.child {
            backend.detachTerminationHandler(child)
        }
        if result.outcome == .collected {
            operations.removeValue(forKey: operation.token)
        }

        var failureReasons = operation.signalReasons
        var cleanupReasons = operation.signalReasons
        switch result {
        case .collected(_, let failureReason):
            if let failureReason {
                failureReasons.append(failureReason)
                cleanupReasons.append(failureReason)
            }
        case .unresolved(let reason):
            failureReasons.append(reason)
            cleanupReasons.append(reason)
        }
        if operation.applicationTimedOut {
            failureReasons.append("Application timeout")
        }
        for stream in [ProcessOutputStream.standardOutput, .standardError] {
            if let reason = operation.readerErrors[stream] {
                failureReasons.append(reason)
                cleanupReasons.append(reason)
            }
        }
        if let reason = operation.outputCloseReason {
            failureReasons.append(reason)
            cleanupReasons.append(reason)
        }
        let termination = ProcessTermination(
            token: operation.token,
            exitStatus: result.exitStatus,
            failureReason: failureReasons.isEmpty ? nil : failureReasons.joined(separator: "; "),
            collectionOutcome: result.outcome,
            cleanupIssueReason: cleanupReasons.isEmpty ? nil : cleanupReasons.joined(separator: "; ")
        )
        let handler = operation.terminationHandler
        ownerQueue.async {
            handler(termination)
        }
    }

    private func completeLateCollection(
        _ operation: Operation,
        exitStatus: Int32?,
        failureReason: String?
    ) {
        if let child = operation.child {
            backend.detachTerminationHandler(child)
        }
        operations.removeValue(forKey: operation.token)
        let termination = ProcessTermination(
            token: operation.token,
            exitStatus: exitStatus,
            failureReason: failureReason,
            collectionOutcome: .collected,
            cleanupIssueReason: failureReason
        )
        let handler = operation.terminationHandler
        ownerQueue.async {
            handler(termination)
        }
    }

    private var readerStreams: Set<ProcessOutputStream> {
        switch outputConfiguration {
        case .nullDevice:
            return []
        case .capture:
            return [.standardOutput, .standardError]
        }
    }

    private var captureConfiguration: (retainedByteLimit: Int, readerCloseTimeout: TimeInterval)? {
        if case .capture(let limit, let timeout) = outputConfiguration {
            return (limit, timeout)
        }
        return nil
    }

    private func deadline(after interval: TimeInterval) -> UInt64 {
        absoluteDeadline(after: interval, from: deadlineScheduler.uptimeNanoseconds)
    }

    private func absoluteDeadline(after interval: TimeInterval, from start: UInt64) -> UInt64 {
        start + UInt64(max(0, interval) * 1_000_000_000)
    }

    private func name(for stream: ProcessOutputStream) -> String {
        switch stream {
        case .standardOutput:
            return "stdout"
        case .standardError:
            return "stderr"
        }
    }

    private func withLock<Value>(_ body: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

private extension ProcessCollectionResult {
    var exitStatus: Int32? {
        if case .collected(let status, _) = self {
            return status
        }
        return nil
    }

    var outcome: ProcessCollectionOutcome {
        switch self {
        case .collected:
            return .collected
        case .unresolved:
            return .unresolved
        }
    }
}
