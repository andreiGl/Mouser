import Darwin
import Foundation

struct ProcessSignalError: Error, Equatable, Sendable {
    let errno: Int32
}

struct ProcessCleanupTiming: Equatable, Sendable {
    let termGraceInterval: TimeInterval
    let terminationTimeout: TimeInterval

    init(request: ProcessRequest) {
        terminationTimeout = request.terminationTimeout
        termGraceInterval = request.terminationTimeout * 2 / 5
    }
}

enum ProcessOutputConfiguration: Equatable, Sendable {
    case nullDevice
    case capture(retainedByteLimit: Int, readerCloseTimeout: TimeInterval)
}

enum ProcessOutputStream: Hashable, Sendable {
    case standardOutput
    case standardError
}

enum ProcessSupportError: Error {
    case outputUnavailable
}

protocol OwnedProcessBackend: Sendable {
    associatedtype Child: AnyObject

    func makeChild(
        request: ProcessRequest,
        output: ProcessOutputConfiguration,
        terminationHandler: @escaping @Sendable () -> Void
    ) throws -> Child
    func run(_ child: Child) throws
    func processIdentifier(of child: Child) -> Int32
    func isRunning(_ child: Child) -> Bool
    func detachTerminationHandler(_ child: Child)
    func collect(
        child: Child,
        completion: @escaping @Sendable (ProcessCollectionResult) -> Void
    )
    func makeOutputOwner(
        child: Child,
        configuration: ProcessOutputConfiguration,
        token: OperationToken,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) throws -> ProcessOutputOwner?
}

protocol ProcessOutputOwner: AnyObject {
    func detach()
    func close() throws
}

protocol ProcessSignaling {
    func send(_ signal: Int32, to processID: Int32) -> Result<Void, ProcessSignalError>
}

struct DarwinProcessSignaling: ProcessSignaling {
    func send(_ signal: Int32, to processID: Int32) -> Result<Void, ProcessSignalError> {
        guard processID > 0 else {
            return .failure(ProcessSignalError(errno: ESRCH))
        }
        if Darwin.kill(processID, signal) == 0 {
            return .success(())
        }
        return .failure(ProcessSignalError(errno: errno))
    }
}

protocol ProcessDeadlineHandle: AnyObject {
    func cancel()
}

protocol ProcessDeadlineScheduling {
    var uptimeNanoseconds: UInt64 { get }
    func schedule(
        at uptimeNanoseconds: UInt64,
        action: @escaping @Sendable () -> Void
    ) -> ProcessDeadlineHandle
}

final class DispatchProcessDeadlineScheduler: ProcessDeadlineScheduling {
    private final class Handle: ProcessDeadlineHandle {
        private let item: DispatchWorkItem

        init(item: DispatchWorkItem) {
            self.item = item
        }

        func cancel() {
            item.cancel()
        }
    }

    private let ownerQueue: DispatchQueue

    var uptimeNanoseconds: UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    init(ownerQueue: DispatchQueue) {
        self.ownerQueue = ownerQueue
    }

    func schedule(
        at uptimeNanoseconds: UInt64,
        action: @escaping @Sendable () -> Void
    ) -> ProcessDeadlineHandle {
        let item = DispatchWorkItem(block: action)
        ownerQueue.asyncAfter(
            deadline: DispatchTime(uptimeNanoseconds: uptimeNanoseconds),
            execute: item
        )
        return Handle(item: item)
    }
}

private let nullDevicePath = "/dev/null"

final class SystemProcessBackend: OwnedProcessBackend, @unchecked Sendable {
    private let collectionQueue = DispatchQueue(
        label: "ca.glotov.mouser.process-collection",
        attributes: .concurrent
    )

    func scheduleCollectionJob(_ job: @escaping @Sendable () -> Void) {
        collectionQueue.async(execute: job)
    }

    func makeChild(
        request: ProcessRequest,
        output: ProcessOutputConfiguration,
        terminationHandler: @escaping @Sendable () -> Void
    ) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executablePath)
        process.arguments = request.arguments
        process.terminationHandler = { _ in
            terminationHandler()
        }
        switch output {
        case .nullDevice:
            guard let handle = FileHandle(forWritingAtPath: nullDevicePath) else {
                throw ProcessSupportError.outputUnavailable
            }
            process.standardOutput = handle
            process.standardError = handle
        case .capture:
            process.standardOutput = Pipe()
            process.standardError = Pipe()
        }
        return process
    }

    func run(_ child: Process) throws {
        try child.run()
    }

    func processIdentifier(of child: Process) -> Int32 {
        child.processIdentifier
    }

    func isRunning(_ child: Process) -> Bool {
        child.isRunning
    }

    func detachTerminationHandler(_ child: Process) {
        child.terminationHandler = nil
    }

    func collect(
        child: Process,
        completion: @escaping @Sendable (ProcessCollectionResult) -> Void
    ) {
        scheduleCollectionJob {
            child.waitUntilExit()
            completion(.collected(exitStatus: child.terminationStatus, failureReason: nil))
        }
    }

    func makeOutputOwner(
        child: Process,
        configuration: ProcessOutputConfiguration,
        token: OperationToken,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) throws -> ProcessOutputOwner? {
        switch configuration {
        case .nullDevice:
            let handles = [child.standardOutput as? FileHandle, child.standardError as? FileHandle]
                .compactMap { $0 }
            return SystemProcessOutputOwner(readers: [:], nullHandles: handles)
        case .capture:
            guard let output = child.standardOutput as? Pipe,
                  let error = child.standardError as? Pipe else {
                throw ProcessSupportError.outputUnavailable
            }
            let readers = [
                ProcessOutputStream.standardOutput: output.fileHandleForReading,
                .standardError: error.fileHandleForReading
            ]
            let owner = SystemProcessOutputOwner(readers: readers, nullHandles: [])
            for (stream, handle) in readers {
                handle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        onCompletion(stream, nil)
                    } else {
                        onData(stream, data)
                    }
                }
            }
            return owner
        }
    }
}

private final class SystemProcessOutputOwner: ProcessOutputOwner {
    private let readers: [ProcessOutputStream: FileHandle]
    private let nullHandles: [FileHandle]

    init(
        readers: [ProcessOutputStream: FileHandle],
        nullHandles: [FileHandle]
    ) {
        self.readers = readers
        self.nullHandles = nullHandles
    }

    func detach() {
        for handle in readers.values {
            handle.readabilityHandler = nil
        }
    }

    func close() throws {
        var firstError: Error?
        let allHandles = Array(readers.values) + nullHandles
        var closed = Set<ObjectIdentifier>()
        for handle in allHandles where !closed.contains(ObjectIdentifier(handle)) {
            closed.insert(ObjectIdentifier(handle))
            do {
                try handle.close()
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw firstError
        }
    }
}
