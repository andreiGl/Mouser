import Darwin
import Foundation
import XCTest
@testable import MouserCore
@testable import MouserPlatform

private final class FixtureEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var eventStorage: [String] = []

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return eventStorage
    }

    func append(_ event: String) {
        lock.lock()
        eventStorage.append(event)
        lock.unlock()
    }
}

private final class RecordingDarwinSignaling: ProcessSignaling {
    private let inner = DarwinProcessSignaling()
    private let log: FixtureEventLog

    init(log: FixtureEventLog) {
        self.log = log
    }

    func send(_ signal: Int32, to processID: Int32) -> Result<Void, ProcessSignalError> {
        let result = inner.send(signal, to: processID)
        log.append("signal \(signal) pid \(processID) success \(result)")
        return result
    }
}

private final class RecordingSystemBackend: OwnedProcessBackend, @unchecked Sendable {
    typealias Child = Process

    private let inner: SystemProcessBackend
    private let log: FixtureEventLog
    private let readyExpectation: XCTestExpectation
    private let collectionCompleted: XCTestExpectation
    private let readyLock = NSLock()
    private var readyData = Data()
    private(set) var children: [Process] = []

    init(
        log: FixtureEventLog,
        readyExpectation: XCTestExpectation,
        collectionCompleted: XCTestExpectation
    ) {
        self.log = log
        self.readyExpectation = readyExpectation
        self.collectionCompleted = collectionCompleted
        inner = SystemProcessBackend()
    }

    func makeChild(
        request: ProcessRequest,
        output: ProcessOutputConfiguration,
        terminationHandler: @escaping @Sendable () -> Void
    ) throws -> Process {
        log.append("make \(request.executablePath) \(request.arguments)")
        let child = try inner.makeChild(
            request: request,
            output: output,
            terminationHandler: terminationHandler
        )
        children.append(child)
        return child
    }

    func run(_ child: Process) throws {
        try inner.run(child)
        log.append("run returned")
    }

    func processIdentifier(of child: Process) -> Int32 {
        let processID = inner.processIdentifier(of: child)
        log.append("captured pid \(processID)")
        return processID
    }

    func isRunning(_ child: Process) -> Bool {
        inner.isRunning(child)
    }

    func detachTerminationHandler(_ child: Process) {
        inner.detachTerminationHandler(child)
    }

    func collect(
        child: Process,
        completion: @escaping @Sendable (ProcessCollectionResult) -> Void
    ) {
        let processID = child.processIdentifier
        log.append("collector entry pid \(processID)")
        inner.collect(child: child) { result in
            self.log.append("collector completion pid \(processID) result \(result)")
            self.collectionCompleted.fulfill()
            completion(result)
        }
    }

    func makeOutputOwner(
        child: Process,
        configuration: ProcessOutputConfiguration,
        token: OperationToken,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) throws -> ProcessOutputOwner? {
        try inner.makeOutputOwner(
            child: child,
            configuration: configuration,
            token: token,
            onData: { stream, data in
                self.recordOutput(data)
                onData(stream, data)
            },
            onCompletion: onCompletion
        )
    }

    private func recordOutput(_ data: Data) {
        readyLock.lock()
        readyData.append(data)
        let foundReady = String(data: readyData, encoding: .utf8)?.contains("READY\n") == true
        readyLock.unlock()
        if foundReady {
            log.append("ready")
            readyExpectation.fulfill()
        }
    }
}

final class OwnedProcessFixtureTests: XCTestCase {
    private let fixtureScript = "trap '' TERM; printf 'READY\\n'; exec /bin/sleep 5"

    func testTermIgnoringOwnedFixtureReceivesTermThenKillOnSamePIDAndCollects() throws {
        let ownerQueue = DispatchQueue(label: "ca.glotov.mouser.tests.real-fixture-owner")
        let log = FixtureEventLog()
        let ready = expectation(description: "Owned fixture is ready")
        let collectionCompleted = expectation(description: "Owned fixture collector completed")
        let terminal = expectation(description: "Owned fixture manager emitted termination")
        let backend = RecordingSystemBackend(
            log: log,
            readyExpectation: ready,
            collectionCompleted: collectionCompleted
        )
        let signaler = RecordingDarwinSignaling(log: log)
        let scheduler = DispatchProcessDeadlineScheduler(ownerQueue: ownerQueue)
        let manager = OwnedProcessManager(
            backend: backend,
            signaling: signaler,
            deadlineScheduler: scheduler,
            ownerQueue: ownerQueue,
            outputConfiguration: .capture(retainedByteLimit: 64, readerCloseTimeout: 0.5)
        )
        let token = OperationToken(ownerID: UUID(), generation: 73)
        let request = ProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", fixtureScript],
            timeout: nil,
            terminationTimeout: 0.5
        )
        let recorder = TerminationRecorder()
        var ownedProcess: Process?
        var stopRequested = false
        var startReturned = false

        defer {
            if let process = ownedProcess ?? backend.children.last {
                let ownedPID = process.processIdentifier
                let wasRunning = process.isRunning
                let deadline = Date().addingTimeInterval(6)
                if wasRunning {
                    XCTAssertGreaterThan(ownedPID, 0)
                    if !stopRequested {
                        manager.stop(token: token)
                        stopRequested = true
                    }
                    _ = XCTWaiter.wait(
                        for: [terminal],
                        timeout: min(1, max(0, deadline.timeIntervalSinceNow))
                    )
                    if process.isRunning && ownedPID > 0 {
                        _ = signaler.send(SIGKILL, to: ownedPID)
                    }
                }
                if startReturned || wasRunning || !recorder.values.isEmpty {
                    if recorder.values.filter({ $0.token == token }).isEmpty {
                        let result = XCTWaiter.wait(
                            for: [collectionCompleted, terminal],
                            timeout: max(0, deadline.timeIntervalSinceNow)
                        )
                        XCTAssertEqual(result, .completed, "Fixture cleanup must collect the owned child")
                    }
                    let records = recorder.values.filter { $0.token == token }
                    XCTAssertEqual(records.count, 1)
                    XCTAssertEqual(records.first?.collectionOutcome, .collected)
                }
                XCTAssertFalse(process.isRunning, "The owned fixture must not survive test teardown")
            }
            print("fixture_events=\(log.events)")
        }

        try manager.start(request: request, token: token) { termination in
            recorder.record(termination)
            terminal.fulfill()
        }
        startReturned = true
        ownedProcess = backend.children.last
        let process = try XCTUnwrap(ownedProcess)
        let ownedPID = process.processIdentifier
        XCTAssertEqual(backend.children.count, 1)
        XCTAssertTrue(backend.children.last === process)
        XCTAssertGreaterThan(ownedPID, 0)
        XCTAssertEqual(
            request.arguments,
            ["-c", "trap '' TERM; printf 'READY\\n'; exec /bin/sleep 5"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 1), .completed)

        manager.stop(token: token)
        stopRequested = true
        XCTAssertEqual(
            XCTWaiter.wait(for: [collectionCompleted, terminal], timeout: 2),
            .completed
        )

        let events = log.events
        let pidIndex = try XCTUnwrap(events.firstIndex(of: "captured pid \(ownedPID)"))
        let termIndex = try XCTUnwrap(events.firstIndex { $0.hasPrefix("signal \(SIGTERM) pid \(ownedPID) ") })
        let killIndex = try XCTUnwrap(events.firstIndex { $0.hasPrefix("signal \(SIGKILL) pid \(ownedPID) ") })
        let collectorEntryIndex = try XCTUnwrap(
            events.firstIndex(of: "collector entry pid \(ownedPID)")
        )
        let collectorCompletionIndex = try XCTUnwrap(
            events.firstIndex { $0.hasPrefix("collector completion pid \(ownedPID) result ") }
        )
        let termination = try XCTUnwrap(recorder.values.first)
        XCTAssertLessThan(pidIndex, termIndex)
        XCTAssertLessThan(termIndex, killIndex)
        XCTAssertLessThan(pidIndex, collectorEntryIndex)
        XCTAssertLessThan(killIndex, collectorCompletionIndex)
        XCTAssertLessThan(collectorEntryIndex, collectorCompletionIndex)
        XCTAssertEqual(termination.token, token)
        XCTAssertEqual(termination.collectionOutcome, .collected)
        XCTAssertEqual(recorder.values.filter { $0.token == token }.count, 1)
        XCTAssertFalse(process.isRunning)
        print("fixture_command=/bin/sh -c \(fixtureScript)")
        print("fixture_token=\(token) pid=\(ownedPID) termination=\(termination)")
    }
}
