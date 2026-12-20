import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import XCTest
@testable import MouserCore
@testable import MouserPlatform

struct PlatformTestError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

func repositorySource(_ relativePath: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(
        contentsOf: root.appendingPathComponent(relativePath),
        encoding: .utf8
    )
}

func sourceBody(startingAt declaration: String, in source: String) throws -> String {
    guard let declarationRange = source.range(of: declaration) else {
        throw PlatformTestError("Missing source declaration: \(declaration)")
    }
    return try bracedSourceBody(after: declarationRange.upperBound, in: source)
}

func sourceFunctionBody(containing call: String, in source: String) throws -> String {
    guard let callRange = source.range(of: call) else {
        throw PlatformTestError("Missing source call: \(call)")
    }
    let expression = try NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:public |internal |private |fileprivate )?(?:static )?func [^\{]+\{"#
    )
    let callOffset = callRange.lowerBound.utf16Offset(in: source)
    let matches = expression.matches(
        in: source,
        range: NSRange(source.startIndex..., in: source)
    ).filter { NSMaxRange($0.range) <= callOffset }
    guard let declaration = matches.last,
          let declarationRange = Range(declaration.range, in: source),
          let openBrace = source[declarationRange].lastIndex(of: "{") else {
        throw PlatformTestError("Missing function body for source call: \(call)")
    }
    return try bracedSourceBody(from: declarationRange.lowerBound, openBrace: openBrace, in: source)
}

func sourceConcreteTypeBody(conformingTo protocolName: String, in source: String) throws -> String {
    let escapedProtocol = NSRegularExpression.escapedPattern(for: protocolName)
    let expression = try NSRegularExpression(
        pattern: "(?m)^[ \\t]*(?:public |internal |private |fileprivate )?(?:final )?(?:class|struct) "
            + "[A-Za-z_][A-Za-z0-9_]*(?:<[^>]+>)?\\s*:\\s*[^\\{]*\\b"
            + escapedProtocol + "\\b[^\\{]*\\{"
    )
    let matches = expression.matches(in: source, range: NSRange(source.startIndex..., in: source))
    guard matches.count == 1,
          let declarationRange = Range(matches[0].range, in: source),
          let openBrace = source[declarationRange].lastIndex(of: "{") else {
        throw PlatformTestError("Expected one concrete \(protocolName) implementation")
    }
    return try bracedSourceBody(from: declarationRange.lowerBound, openBrace: openBrace, in: source)
}

func occurrenceCount(of value: String, in source: String) -> Int {
    source.components(separatedBy: value).count - 1
}

private func bracedSourceBody(after start: String.Index, in source: String) throws -> String {
    guard let openBrace = source[start...].firstIndex(of: "{") else {
        throw PlatformTestError("Missing opening brace in source declaration")
    }
    return try bracedSourceBody(from: start, openBrace: openBrace, in: source)
}

private func bracedSourceBody(
    from start: String.Index,
    openBrace: String.Index,
    in source: String
) throws -> String {
    var depth = 0
    var index = openBrace
    while index < source.endIndex {
        switch source[index] {
        case "{":
            depth += 1
        case "}":
            depth -= 1
            if depth == 0 {
                return String(source[start...index])
            }
        default:
            break
        }
        index = source.index(after: index)
    }
    throw PlatformTestError("Missing closing brace in source declaration")
}

// Native doubles

struct FakeSource: Equatable {
    let id: Int
}

struct FakeEvent: Equatable {
    let id: Int
    var location: CGPoint = .zero
}

enum NativeEventOperation: Equatable {
    case preflight
    case request
    case makeSource(CGEventSourceStateID)
    case makePointer
    case location(FakeEvent)
    case makeMouse(FakeSource, CGEventType, CGPoint, CGMouseButton)
    case setField(CGEventField, Int64, FakeEvent)
    case post(FakeEvent, CGEventTapLocation)
}

final class FakeNativeEventBackend: NativeEventBackend {
    typealias Source = FakeSource
    typealias Event = FakeEvent

    var preflightResults: [Bool] = [true]
    var requestResult = true
    var sourceResult: FakeSource? = FakeSource(id: 1)
    var pointerResult: FakeEvent? = FakeEvent(id: 2, location: CGPoint(x: 41, y: 73))
    var mouseResult: FakeEvent??
    var operations: [NativeEventOperation] = []

    func preflightPostEventAccess() -> Bool {
        operations.append(.preflight)
        if preflightResults.count > 1 {
            return preflightResults.removeFirst()
        }
        return preflightResults.first ?? true
    }

    func requestPostEventAccess() -> Bool {
        operations.append(.request)
        return requestResult
    }

    func makeEventSource(stateID: CGEventSourceStateID) -> FakeSource? {
        operations.append(.makeSource(stateID))
        return sourceResult
    }

    func makePointerEvent() -> FakeEvent? {
        operations.append(.makePointer)
        return pointerResult
    }

    func location(of event: FakeEvent) -> CGPoint {
        operations.append(.location(event))
        return event.location
    }

    func makeMouseEvent(
        source: FakeSource,
        type: CGEventType,
        position: CGPoint,
        button: CGMouseButton
    ) -> FakeEvent? {
        operations.append(.makeMouse(source, type, position, button))
        if let mouseResult {
            return mouseResult
        }
        return FakeEvent(id: 3, location: position)
    }

    func setIntegerField(_ field: CGEventField, value: Int64, event: FakeEvent) {
        operations.append(.setField(field, value, event))
    }

    func post(event: FakeEvent, tap: CGEventTapLocation) {
        operations.append(.post(event, tap))
    }
}

final class FakeIdleBackend: NativeIdleBackend {
    typealias Service = Int

    var service: Int? = 17
    var propertyStatus: kern_return_t = KERN_SUCCESS
    var properties: [String: Any]? = ["HIDIdleTime": NSNumber(value: 0)]
    var releaseStatus: kern_return_t = KERN_SUCCESS
    private(set) var matchingNames: [String] = []
    private(set) var copiedServices: [Int] = []
    private(set) var releasedServices: [Int] = []

    func matchingService(named name: String) -> Int? {
        matchingNames.append(name)
        return service
    }

    func copyProperties(of service: Int) -> NativePropertyResponse {
        copiedServices.append(service)
        return NativePropertyResponse(status: propertyStatus, properties: properties)
    }

    func releaseService(_ service: Int) -> kern_return_t {
        releasedServices.append(service)
        return releaseStatus
    }
}

final class FakeSessionBackend: NativeSessionBackend {
    var sessionDictionary: [String: Any]?
    private(set) var readCount = 0

    func copyCurrentSessionDictionary() -> [String: Any]? {
        readCount += 1
        return sessionDictionary
    }
}

struct FakeDeclaration: Equatable {
    let name: String
    let userType: IOPMUserActiveType
    let previousID: IOPMAssertionID
}

final class FakeIOPMBackend: IOPMUserActivityBackend {
    var declarationResults: [(status: IOReturn, assertionID: IOPMAssertionID)] = []
    var releaseResults: [IOReturn] = []
    var onDeclaration: (() -> Void)?
    var onRelease: (() -> Void)?
    private let lock = NSLock()
    private var declarationStorage: [FakeDeclaration] = []
    private var releaseIDStorage: [IOPMAssertionID] = []
    private var activeCalls = 0
    private var activeCallMaximum = 0

    var declarations: [FakeDeclaration] {
        locked { declarationStorage }
    }

    var releaseIDs: [IOPMAssertionID] {
        locked { releaseIDStorage }
    }

    var maximumActiveCalls: Int {
        locked { activeCallMaximum }
    }

    func declareUserActivity(
        name: String,
        userType: IOPMUserActiveType,
        previousID: IOPMAssertionID
    ) -> (status: IOReturn, assertionID: IOPMAssertionID) {
        enterCall()
        lock.lock()
        declarationStorage.append(FakeDeclaration(name: name, userType: userType, previousID: previousID))
        let callback = onDeclaration
        let result: (status: IOReturn, assertionID: IOPMAssertionID)
        if declarationResults.isEmpty {
            result = (kIOReturnSuccess, previousID)
        } else {
            result = declarationResults.removeFirst()
        }
        lock.unlock()
        callback?()
        leaveCall()
        return result
    }

    func releaseUserActivityAssertion(id: IOPMAssertionID) -> IOReturn {
        enterCall()
        lock.lock()
        releaseIDStorage.append(id)
        let callback = onRelease
        let result = releaseResults.isEmpty ? kIOReturnSuccess : releaseResults.removeFirst()
        lock.unlock()
        callback?()
        leaveCall()
        return result
    }

    private func enterCall() {
        lock.lock()
        activeCalls += 1
        activeCallMaximum = max(activeCallMaximum, activeCalls)
        lock.unlock()
    }

    private func leaveCall() {
        lock.lock()
        activeCalls -= 1
        lock.unlock()
    }

    private func locked<Value>(_ read: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return read()
    }
}

// Process doubles

final class FakeChild: @unchecked Sendable {
    let id = UUID()
    let processID: Int32
    var request: ProcessRequest?
    var outputConfiguration: ProcessOutputConfiguration?
    var running = false
    var exitStatus: Int32 = 0
    var didRun = false
    var detachCount = 0
    var terminationHandler: (@Sendable () -> Void)?
    var registeredTerminationHandler: (@Sendable () -> Void)?
    weak var outputOwner: FakeProcessOutputOwner?

    init(processID: Int32) {
        self.processID = processID
    }
}

final class FakeProcessOutputOwner: ProcessOutputOwner, @unchecked Sendable {
    let token: OperationToken
    let configuration: ProcessOutputConfiguration
    private let onData: @Sendable (ProcessOutputStream, Data) -> Void
    private let onCompletion: @Sendable (ProcessOutputStream, String?) -> Void
    private(set) var detachedCount = 0
    private(set) var closedCount = 0
    var closeError: Error?

    init(
        token: OperationToken,
        configuration: ProcessOutputConfiguration,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) {
        self.token = token
        self.configuration = configuration
        self.onData = onData
        self.onCompletion = onCompletion
    }

    func detach() {
        detachedCount += 1
    }

    func close() throws {
        closedCount += 1
        if let closeError {
            throw closeError
        }
    }

    func emit(_ data: Data, stream: ProcessOutputStream = .standardOutput) {
        onData(stream, data)
    }

    func complete(stream: ProcessOutputStream = .standardOutput, error: String? = nil) {
        onCompletion(stream, error)
    }
}

final class FakeProcessBackend: OwnedProcessBackend, @unchecked Sendable {
    typealias Child = FakeChild

    var nextProcessID: Int32 = 4100
    var makeError: Error?
    var runError: Error?
    var exitDuringRun = false
    var exitDuringProcessIdentifierRead = false
    var exitStatusDuringRun: Int32 = 0
    var neverFinishingCollection = false
    var gatedCollectionProcessIDs: Set<Int32> = []
    var collectionResult: ProcessCollectionResult?
    private(set) var children: [FakeChild] = []
    private(set) var collectionChildren: [FakeChild] = []
    private(set) var runOrder: [String] = []
    private var heldCollections: [ObjectIdentifier: @Sendable (ProcessCollectionResult) -> Void] = [:]
    private(set) var outputOwners: [FakeProcessOutputOwner] = []
    private let ownerQueue: DispatchQueue

    init(ownerQueue: DispatchQueue) {
        self.ownerQueue = ownerQueue
    }

    var latestChild: FakeChild? {
        children.last
    }

    func makeChild(
        request: ProcessRequest,
        output: ProcessOutputConfiguration,
        terminationHandler: @escaping @Sendable () -> Void
    ) throws -> FakeChild {
        runOrder.append("make")
        if let makeError {
            throw makeError
        }
        nextProcessID += 1
        let child = FakeChild(processID: nextProcessID)
        child.request = request
        child.outputConfiguration = output
        child.terminationHandler = terminationHandler
        child.registeredTerminationHandler = terminationHandler
        children.append(child)
        return child
    }

    func run(_ child: FakeChild) throws {
        runOrder.append("run")
        if let runError {
            throw runError
        }
        child.didRun = true
        child.running = true
        if exitDuringRun {
            child.running = false
            child.exitStatus = exitStatusDuringRun
            runOrder.append("terminate")
            child.terminationHandler?()
        }
    }

    func processIdentifier(of child: FakeChild) -> Int32 {
        runOrder.append("pid")
        if exitDuringProcessIdentifierRead {
            child.running = false
            child.registeredTerminationHandler?()
        }
        return child.processID
    }

    func isRunning(_ child: FakeChild) -> Bool {
        child.running
    }

    func detachTerminationHandler(_ child: FakeChild) {
        child.detachCount += 1
        child.terminationHandler = nil
    }

    func collect(
        child: FakeChild,
        completion: @escaping @Sendable (ProcessCollectionResult) -> Void
    ) {
        runOrder.append("collect")
        collectionChildren.append(child)
        if neverFinishingCollection || gatedCollectionProcessIDs.contains(child.processID) {
            heldCollections[ObjectIdentifier(child)] = completion
            return
        }
        if let collectionResult {
            if case .collected = collectionResult {
                child.running = false
            }
            completion(collectionResult)
        } else {
            child.running = false
            completion(.collected(exitStatus: child.exitStatus, failureReason: nil))
        }
    }

    func makeOutputOwner(
        child: FakeChild,
        configuration: ProcessOutputConfiguration,
        token: OperationToken,
        onData: @escaping @Sendable (ProcessOutputStream, Data) -> Void,
        onCompletion: @escaping @Sendable (ProcessOutputStream, String?) -> Void
    ) throws -> ProcessOutputOwner? {
        guard case .capture = configuration else {
            return nil
        }
        let owner = FakeProcessOutputOwner(
            token: token,
            configuration: configuration,
            onData: onData,
            onCompletion: onCompletion
        )
        child.outputOwner = owner
        outputOwners.append(owner)
        return owner
    }

    func fireTermination(_ child: FakeChild, status: Int32 = 0) {
        ownerQueue.async {
            child.running = false
            child.exitStatus = status
            self.runOrder.append("terminate")
            child.terminationHandler?()
        }
    }

    func replayTermination(_ child: FakeChild, status: Int32 = 0) {
        ownerQueue.async {
            child.running = false
            child.exitStatus = status
            self.runOrder.append("replayTermination")
            child.registeredTerminationHandler?()
        }
    }

    func finishHeldCollection(
        _ child: FakeChild,
        result: ProcessCollectionResult? = nil
    ) {
        ownerQueue.async {
            let key = ObjectIdentifier(child)
            let completion = self.heldCollections.removeValue(forKey: key)
            child.running = false
            completion?(result ?? .collected(exitStatus: child.exitStatus, failureReason: nil))
        }
    }
}

struct FakeSignal: Equatable {
    let signal: Int32
    let processID: Int32
}

final class FakeProcessSignaling: ProcessSignaling {
    var results: [Result<Void, ProcessSignalError>] = []
    private(set) var signals: [FakeSignal] = []

    func send(_ signal: Int32, to processID: Int32) -> Result<Void, ProcessSignalError> {
        signals.append(FakeSignal(signal: signal, processID: processID))
        if results.isEmpty {
            return .success(())
        }
        return results.removeFirst()
    }
}

final class FakeDeadlineHandle: ProcessDeadlineHandle {
    let identifier: Int
    let deadline: UInt64
    let action: @Sendable () -> Void
    private(set) var cancelled = false
    private(set) var fired = false

    init(identifier: Int, deadline: UInt64, action: @escaping @Sendable () -> Void) {
        self.identifier = identifier
        self.deadline = deadline
        self.action = action
    }

    func cancel() {
        cancelled = true
    }

    func markFired() {
        fired = true
    }
}

final class FakeProcessDeadlineScheduler: ProcessDeadlineScheduling {
    var uptimeNanoseconds: UInt64 = 100
    private let ownerQueue: DispatchQueue
    private var nextIdentifier = 0
    private(set) var handles: [FakeDeadlineHandle] = []

    init(ownerQueue: DispatchQueue) {
        self.ownerQueue = ownerQueue
    }

    func schedule(
        at uptimeNanoseconds: UInt64,
        action: @escaping @Sendable () -> Void
    ) -> ProcessDeadlineHandle {
        nextIdentifier += 1
        let handle = FakeDeadlineHandle(
            identifier: nextIdentifier,
            deadline: uptimeNanoseconds,
            action: action
        )
        handles.append(handle)
        return handle
    }

    var pendingDeadlines: [UInt64] {
        handles.filter { !$0.cancelled && !$0.fired }.map(\.deadline).sorted()
    }

    func nextDeadline() -> UInt64? {
        pendingDeadlines.min()
    }

    func fire(at deadline: UInt64) {
        let selected = handles
            .filter { !$0.cancelled && !$0.fired && $0.deadline == deadline }
            .sorted { $0.identifier < $1.identifier }
        for handle in selected {
            handle.markFired()
            uptimeNanoseconds = max(uptimeNanoseconds, deadline)
            ownerQueue.async(execute: handle.action)
        }
    }

    func advance(to deadline: UInt64) {
        while let next = pendingDeadlines.filter({ $0 <= deadline }).min() {
            fire(at: next)
        }
        uptimeNanoseconds = max(uptimeNanoseconds, deadline)
    }
}

final class GatedStartProcessManager: OwnedProcessManaging, @unchecked Sendable {
    enum Phase: Equatable {
        case idle
        case afterRunReturnBeforeServiceReturn
        case startReturned
    }

    private struct Callback {
        let token: OperationToken
        let handler: @Sendable (ProcessTermination) -> Void
    }

    let startEntered = XCTestExpectation(description: "Gated runner start entered")
    let terminationInvoked = XCTestExpectation(description: "Termination invoked during gated start")
    let terminationReturned = XCTestExpectation(description: "Termination callback returned")
    private let allowStartReturn = XCTestExpectation(description: "Allow gated runner start to return")
    private let lock = NSLock()
    private var phaseValue = Phase.idle
    private var observedPhase: Phase?
    private var callback: Callback?

    var terminationPhase: Phase? {
        lock.lock()
        defer { lock.unlock() }
        return observedPhase
    }

    var registeredToken: OperationToken? {
        lock.lock()
        defer { lock.unlock() }
        return callback?.token
    }

    func start(
        request: ProcessRequest,
        token: OperationToken,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) throws {
        lock.lock()
        callback = Callback(token: token, handler: terminationHandler)
        phaseValue = .afterRunReturnBeforeServiceReturn
        lock.unlock()
        startEntered.fulfill()
        let result = XCTWaiter.wait(for: [allowStartReturn], timeout: 2)
        lock.lock()
        phaseValue = .startReturned
        lock.unlock()
        if result != .completed {
            throw PlatformTestError("Gated runner start was not released")
        }
    }

    func stop(token: OperationToken) { /* No owned work exists in this registration fake. */ }

    func emitTerminationDuringStart() {
        DispatchQueue.global().async {
            let entered = XCTWaiter.wait(for: [self.startEntered], timeout: 1)
            guard entered == .completed else {
                self.allowStartReturn.fulfill()
                return
            }
            self.lock.lock()
            let callback = self.callback
            self.lock.unlock()
            DispatchQueue.global().async {
                self.lock.lock()
                self.observedPhase = self.phaseValue
                self.lock.unlock()
                self.terminationInvoked.fulfill()
                if let callback {
                    callback.handler(
                        ProcessTermination(token: callback.token, exitStatus: 0, failureReason: nil)
                    )
                }
                self.terminationReturned.fulfill()
            }
            _ = XCTWaiter.wait(for: [self.terminationInvoked], timeout: 1)
            self.allowStartReturn.fulfill()
        }
    }

    func replayTermination() {
        lock.lock()
        let callback = self.callback
        lock.unlock()
        if let callback {
            callback.handler(ProcessTermination(token: callback.token, exitStatus: 0, failureReason: nil))
        }
    }
}

final class RecordingProcessManager: OwnedProcessManaging {
    struct Start: Equatable {
        let request: ProcessRequest
        let token: OperationToken
    }

    let inner: OwnedProcessManager<FakeProcessBackend>
    private struct Callback {
        let token: OperationToken
        let callback: @Sendable (ProcessTermination) -> Void
    }

    private(set) var starts: [Start] = []
    private(set) var stopTokens: [OperationToken] = []
    private var callbacks: [Callback] = []

    init(inner: OwnedProcessManager<FakeProcessBackend>) {
        self.inner = inner
    }

    func start(
        request: ProcessRequest,
        token: OperationToken,
        terminationHandler: @escaping @Sendable (ProcessTermination) -> Void
    ) throws {
        starts.append(Start(request: request, token: token))
        callbacks.append(Callback(token: token, callback: terminationHandler))
        try inner.start(request: request, token: token, terminationHandler: terminationHandler)
    }

    func stop(token: OperationToken) {
        stopTokens.append(token)
        inner.stop(token: token)
    }

    func emit(_ termination: ProcessTermination) {
        for callback in callbacks where callback.token == termination.token {
            callback.callback(termination)
        }
    }
}

final class TerminationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ProcessTermination] = []

    var values: [ProcessTermination] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ termination: ProcessTermination) {
        lock.lock()
        storage.append(termination)
        lock.unlock()
    }
}

final class ProcessHarness: @unchecked Sendable {
    let ownerQueue: DispatchQueue
    let backend: FakeProcessBackend
    let signaler = FakeProcessSignaling()
    let scheduler: FakeProcessDeadlineScheduler
    let manager: OwnedProcessManager<FakeProcessBackend>
    let recordingManager: RecordingProcessManager

    init(outputConfiguration: ProcessOutputConfiguration = .nullDevice) {
        let ownerQueue = DispatchQueue(label: "ca.glotov.mouser.tests.process-owner")
        self.ownerQueue = ownerQueue
        backend = FakeProcessBackend(ownerQueue: ownerQueue)
        let scheduler = FakeProcessDeadlineScheduler(ownerQueue: ownerQueue)
        self.scheduler = scheduler
        manager = OwnedProcessManager(
            backend: backend,
            signaling: signaler,
            deadlineScheduler: scheduler,
            ownerQueue: ownerQueue,
            outputConfiguration: outputConfiguration
        )
        recordingManager = RecordingProcessManager(inner: manager)
    }

    func makeRequest(timeout: TimeInterval? = 1, terminationTimeout: TimeInterval = 0.5) -> ProcessRequest {
        ProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "exit 0"],
            timeout: timeout,
            terminationTimeout: terminationTimeout
        )
    }

    func makeToken(_ operationID: UInt64 = 1) -> OperationToken {
        OperationToken(
            ownerID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            generation: operationID
        )
    }

    func makeCoreToken(
        resource: ManagedResource = .vpn,
        generation: UInt64 = 4,
        operationID: UInt64 = 9
    ) -> GenerationToken {
        GenerationToken(
            ownerID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            resource: resource,
            generation: generation,
            operationID: operationID
        )
    }

    func start(
        token: OperationToken? = nil,
        request: ProcessRequest? = nil,
        handler: @escaping @Sendable (ProcessTermination) -> Void = { _ in }
    ) throws -> OperationToken {
        let token = token ?? makeToken()
        try manager.start(request: request ?? makeRequest(), token: token, terminationHandler: handler)
        return token
    }

    func drain(file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 {
            let expectation = XCTestExpectation(description: "Drain process owner")
            ownerQueue.async {
                expectation.fulfill()
            }
            let result = XCTWaiter.wait(for: [expectation], timeout: 2)
            XCTAssertEqual(result, .completed, file: file, line: line)
        }
    }

    func drainAsync() async {
        for _ in 0..<3 {
            let expectation = XCTestExpectation(description: "Drain process owner")
            ownerQueue.async {
                expectation.fulfill()
            }
            let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 2)
            XCTAssertEqual(result, .completed)
        }
    }
}

@MainActor
final class RecordingMainActorCompletionReceiver {
    var startReturned = false
    var onCompletion: (() -> Void)?
    private(set) var completions: [ServiceCompletion] = []
    private(set) var mainThreadFlags: [Bool] = []
    private(set) var startReturnedFlags: [Bool] = []

    func receive(_ completion: ServiceCompletion) {
        completions.append(completion)
        mainThreadFlags.append(Thread.isMainThread)
        startReturnedFlags.append(startReturned)
        onCompletion?()
    }
}

// Real Core harness with platform fakes

@MainActor
private final class PlatformTimerHandle: TimerHandle {
    let identifier: Int
    let token: GenerationToken
    private weak var scheduler: PlatformFakeTimerScheduler?

    init(identifier: Int, token: GenerationToken, scheduler: PlatformFakeTimerScheduler) {
        self.identifier = identifier
        self.token = token
        self.scheduler = scheduler
    }

    func cancel() {
        scheduler?.cancel(identifier)
    }
}

@MainActor
final class PlatformFakeTimerScheduler: @preconcurrency TimeProviding, TimerScheduling, @unchecked Sendable {
    private struct Entry {
        let handle: PlatformTimerHandle
        let fireDate: Date
        let callback: @MainActor (GenerationToken) -> Void
    }

    var now: Date
    let calendar: Calendar
    private var nextIdentifier = 0
    private var entries: [Int: Entry] = [:]
    private var captures: [(GenerationToken, @MainActor (GenerationToken) -> Void)] = []

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.calendar = calendar
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        nextIdentifier += 1
        let handle = PlatformTimerHandle(identifier: nextIdentifier, token: token, scheduler: self)
        entries[nextIdentifier] = Entry(handle: handle, fireDate: fireDate, callback: callback)
        captures.append((token, callback))
        return handle
    }

    fileprivate func cancel(_ identifier: Int) {
        entries.removeValue(forKey: identifier)
    }

    func advance(by interval: TimeInterval) {
        let target = now.addingTimeInterval(interval)
        while let next = entries.values.filter({ $0.fireDate <= target }).sorted(by: {
            if $0.fireDate == $1.fireDate {
                return $0.handle.identifier < $1.handle.identifier
            }
            return $0.fireDate < $1.fireDate
        }).first {
            entries.removeValue(forKey: next.handle.identifier)
            now = max(now, next.fireDate)
            next.callback(next.handle.token)
        }
        now = max(now, target)
    }

    func pendingCount(for resource: ManagedResource) -> Int {
        entries.values.filter { $0.handle.token.resource == resource }.count
    }

    func pendingToken(for resource: ManagedResource) -> GenerationToken? {
        entries.values.map(\.handle.token).filter { $0.resource == resource }.sorted {
            $0.operationID < $1.operationID
        }.first
    }

    func pendingFireDate(for resource: ManagedResource) -> Date? {
        entries.values.map(\.fireDate).sorted().first
    }

    func capturedCallback(for token: GenerationToken) -> (@MainActor (GenerationToken) -> Void)? {
        captures.first { $0.0 == token }?.1
    }
}

final class PlatformFakeNativeEffects: NativeGateProviding, UserActivityEffect, NativeActivityEffect {
    var permissionResult = true
    var lockReading: NativeReading<Bool> = .value(false)
    var idleReading: NativeReading<TimeInterval>? = .value(0)
    var stopResults: [Result<Void, Error>] = []
    private(set) var declarationCount = 0
    private(set) var postCount = 0
    private(set) var stopCount = 0

    func permissionToPost() -> Bool {
        permissionResult
    }

    func screenLockReading() -> NativeReading<Bool> {
        lockReading
    }

    func idleTimeReading() -> NativeReading<TimeInterval>? {
        idleReading
    }

    func declareLocalUserActivity() throws {
        declarationCount += 1
    }

    func stopLocalUserActivity() throws {
        stopCount += 1
        if !stopResults.isEmpty {
            try stopResults.removeFirst().get()
        }
    }

    func postZeroDeltaMouseMoved() throws {
        postCount += 1
    }
}

final class ReplacementSettingsStore: SettingsStoring {
    var loadResult: Result<MouserSettings?, Error> = .success(nil)
    private(set) var savedSettings: [MouserSettings] = []

    func loadSettings() throws -> MouserSettings? {
        try loadResult.get()
    }

    func saveSettings(_ settings: MouserSettings) throws {
        savedSettings.append(settings)
    }
}

@MainActor
final class PlatformEngineHarness {
    let process: ProcessHarness
    let scheduler: PlatformFakeTimerScheduler
    let native: PlatformFakeNativeEffects
    let store: ReplacementSettingsStore
    let observer: ProcessCleanupIssueObserver
    let sleep: SleepProcessService
    let vpn: VPNProcessService
    let engine: MouserEngine

    init(outputConfiguration: ProcessOutputConfiguration = .nullDevice) {
        let process = ProcessHarness(outputConfiguration: outputConfiguration)
        let scheduler = PlatformFakeTimerScheduler()
        let native = PlatformFakeNativeEffects()
        let store = ReplacementSettingsStore()
        let observer = ProcessCleanupIssueObserver()
        let delivery = MainActorServiceCompletionDelivery()
        self.process = process
        self.scheduler = scheduler
        self.native = native
        self.store = store
        self.observer = observer
        sleep = SleepProcessService(
            appProcessID: 5150,
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        vpn = VPNProcessService(
            processManager: process.recordingManager,
            issueObserver: observer,
            completionDelivery: delivery
        )
        engine = MouserEngine(
            settingsStore: store,
            timeProvider: scheduler,
            timerScheduler: scheduler,
            pauseEvaluator: SlackPauseEvaluator(),
            nativeGate: native,
            userActivity: native,
            nativeActivity: native,
            sleepService: sleep,
            vpnService: vpn
        )
    }

    func settings(host: String? = "vpn.internal.example", enabled: Bool = true) throws -> MouserSettings {
        try MouserSettings(isEnabled: enabled, vpnHost: host)
    }

    func advance(_ interval: TimeInterval) async {
        scheduler.advance(by: interval)
        await process.drainAsync()
    }
}

func assertMainActor(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(Thread.isMainThread, file: file, line: line)
}
