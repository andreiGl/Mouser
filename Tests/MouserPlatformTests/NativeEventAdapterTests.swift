import CoreGraphics
import XCTest
import MouserCore
@testable import MouserPlatform

final class NativeEventAdapterTests: XCTestCase {
    private func makeAdapter() -> (NativeEventAdapter<FakeNativeEventBackend>, FakeNativeEventBackend) {
        let backend = FakeNativeEventBackend()
        return (NativeEventAdapter(backend: backend), backend)
    }

    private func assertNativeFailure(
        from operation: () throws -> Void,
        creationStep: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            guard case .nativeFailure(let reason) = error as? NativeActionError else {
                return XCTFail("Expected a native creation failure, got \(error)", file: file, line: line)
            }
            XCTAssertFalse(reason.isEmpty, file: file, line: line)
            XCTAssertTrue(
                reason.range(of: creationStep, options: .caseInsensitive) != nil,
                "Expected the reason to name \(creationStep), got \(reason)",
                file: file,
                line: line
            )
        }
    }

    func testPreflightTrueAndFalseForwardWithoutRequestingAccess() {
        let (adapter, backend) = makeAdapter()
        backend.preflightResults = [false, true]

        XCTAssertFalse(adapter.preflightPostEventAccess())
        XCTAssertTrue(adapter.preflightPostEventAccess())
        XCTAssertEqual(backend.operations, [.preflight, .preflight])
    }

    func testExplicitRequestIsTheOnlyPathThatCallsRequestAccess() {
        let (adapter, backend) = makeAdapter()
        backend.requestResult = false

        XCTAssertFalse(adapter.requestPostEventAccess())
        XCTAssertEqual(backend.operations, [.request])
    }

    func testDeniedPostDoesNotCreateOrPostAnEvent() {
        let (adapter, backend) = makeAdapter()
        backend.preflightResults = [false]

        XCTAssertThrowsError(try adapter.postZeroDeltaMouseMoved()) { error in
            XCTAssertEqual(error as? NativeActionError, .permissionDenied)
        }
        XCTAssertEqual(backend.operations, [.preflight])
    }

    func testNilEventSourceFailsWithoutDefaultSourceOrPost() {
        let (adapter, backend) = makeAdapter()
        backend.sourceResult = nil

        assertNativeFailure(from: adapter.postZeroDeltaMouseMoved, creationStep: "source")
        XCTAssertEqual(backend.operations, [.preflight, .makeSource(.hidSystemState)])
    }

    func testNilPointerEventFailsWithoutMouseCreationOrPost() {
        let (adapter, backend) = makeAdapter()
        backend.pointerResult = nil

        assertNativeFailure(from: adapter.postZeroDeltaMouseMoved, creationStep: "pointer")
        XCTAssertEqual(
            backend.operations,
            [.preflight, .makeSource(.hidSystemState), .makePointer]
        )
    }

    func testNilCreatedMouseEventFailsWithoutSettingFieldsOrPosting() throws {
        let (adapter, backend) = makeAdapter()
        backend.mouseResult = .some(nil)

        assertNativeFailure(from: adapter.postZeroDeltaMouseMoved, creationStep: "mouse")
        let point = CGPoint(x: 41, y: 73)
        let source = try XCTUnwrap(backend.sourceResult)
        XCTAssertEqual(
            backend.operations,
            [
                .preflight,
                .makeSource(.hidSystemState),
                .makePointer,
                .location(FakeEvent(id: 2, location: point)),
                .makeMouse(source, .mouseMoved, point, .left)
            ]
        )
    }

    func testPostUsesExactCoordinatesZeroDeltasSelectedSourceTypeAndTap() throws {
        let (adapter, backend) = makeAdapter()
        let point = CGPoint(x: 713.25, y: -92.5)
        let source = try XCTUnwrap(backend.sourceResult)
        backend.pointerResult = FakeEvent(id: 8, location: point)

        try adapter.postZeroDeltaMouseMoved()

        let event = FakeEvent(id: 3, location: point)
        XCTAssertEqual(
            backend.operations,
            [
                .preflight,
                .makeSource(.hidSystemState),
                .makePointer,
                .location(FakeEvent(id: 8, location: point)),
                .makeMouse(source, .mouseMoved, point, .left),
                .setField(.mouseEventDeltaX, 0, event),
                .setField(.mouseEventDeltaY, 0, event),
                .post(event, .cghidEventTap)
            ]
        )
    }

    func testPostReturnHasNoDeliveryOrSlackPresenceResult() throws {
        let (adapter, backend) = makeAdapter()

        let result: Void = try adapter.postZeroDeltaMouseMoved()
        let postOperations = backend.operations.compactMap { operation -> NativeEventOperation? in
            guard case .post = operation else {
                return nil
            }
            return operation
        }

        _ = result
        XCTAssertEqual(
            postOperations,
            [.post(FakeEvent(id: 3, location: CGPoint(x: 41, y: 73)), .cghidEventTap)]
        )
    }

    func testCoreGateUsesPreflightAndNeverCallsRequest() {
        let (eventAdapter, backend) = makeAdapter()
        let idle = FakeIdleBackend()
        let session = FakeSessionBackend()
        session.sessionDictionary = [:]
        let readings = NativeSessionAdapter(idleBackend: idle, sessionBackend: session)
        let gate = NativeGateAdapter(access: eventAdapter, readings: readings)

        _ = gate.permissionToPost()
        _ = gate.screenLockReading()
        _ = gate.idleTimeReading()

        XCTAssertEqual(backend.operations, [.preflight])
    }
}
