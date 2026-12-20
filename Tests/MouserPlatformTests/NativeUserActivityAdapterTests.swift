import Dispatch
import Foundation
import IOKit
import IOKit.pwr_mgt
import XCTest
@testable import MouserCore
@testable import MouserPlatform

private final class TestSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

final class NativeUserActivityAdapterTests: XCTestCase {
    private func makeAdapter() -> (NativeUserActivityAdapter<FakeIOPMBackend>, FakeIOPMBackend) {
        let backend = FakeIOPMBackend()
        return (NativeUserActivityAdapter(backend: backend), backend)
    }

    func testFirstDeclarationUsesZeroIDRequiredNameAndLocalActivity() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 81)]

        try adapter.declareLocalUserActivity()

        XCTAssertEqual(
            backend.declarations,
            [FakeDeclaration(name: "Mouser", userType: kIOPMUserActiveLocal, previousID: 0)]
        )
        XCTAssertEqual(adapter.userActivityAssertionID, 81)
    }

    func testRepeatedDeclarationsPassLatestIDWhenReturnedIDChanges() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [
            (kIOReturnSuccess, 10),
            (kIOReturnSuccess, 20),
            (kIOReturnSuccess, 30)
        ]

        for _ in 0..<3 {
            try adapter.declareLocalUserActivity()
        }

        XCTAssertEqual(backend.declarations.map(\.previousID), [0, 10, 20])
        XCTAssertEqual(adapter.userActivityAssertionID, 30)
    }

    func testRepeatedDeclarationsPassLatestIDWhenReturnedIDStaysSame() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 19), (kIOReturnSuccess, 19)]

        try adapter.declareLocalUserActivity()
        try adapter.declareLocalUserActivity()

        XCTAssertEqual(backend.declarations.map(\.previousID), [0, 19])
        XCTAssertEqual(adapter.userActivityAssertionID, 19)
    }

    func testFailedDeclarationRetainsPreviousIDAndThrowsStatus() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 44), (-9, 999)]
        try adapter.declareLocalUserActivity()

        XCTAssertThrowsError(try adapter.declareLocalUserActivity()) { error in
            XCTAssertTrue(String(describing: error).contains("-9"))
        }
        XCTAssertEqual(adapter.userActivityAssertionID, 44)
    }

    func testReleaseUsesLatestSuccessfulIDExactlyOnceAndClearsIt() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 15), (kIOReturnSuccess, 25)]
        try adapter.declareLocalUserActivity()
        try adapter.declareLocalUserActivity()

        try adapter.releaseUserActivityAssertion()

        XCTAssertEqual(backend.releaseIDs, [25])
        XCTAssertNil(adapter.userActivityAssertionID)
    }

    func testReleaseWithoutIDIsAnIdempotentNoOp() throws {
        let (adapter, backend) = makeAdapter()

        try adapter.releaseUserActivityAssertion()
        try adapter.releaseUserActivityAssertion()

        XCTAssertEqual(backend.releaseIDs, [])
        XCTAssertNil(adapter.userActivityAssertionID)
    }

    func testFailedReleaseRetainsIDAndThrowsStatus() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 62)]
        try adapter.declareLocalUserActivity()
        backend.releaseResults = [-7]

        XCTAssertThrowsError(try adapter.releaseUserActivityAssertion()) { error in
            XCTAssertTrue(String(describing: error).contains("-7"))
        }
        XCTAssertEqual(adapter.userActivityAssertionID, 62)
        XCTAssertEqual(backend.releaseIDs, [62])
    }

    func testExplicitRetryAfterFailedReleaseUsesSameIDThenClearsOwnership() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 63)]
        try adapter.declareLocalUserActivity()
        backend.releaseResults = [-7, kIOReturnSuccess]

        XCTAssertThrowsError(try adapter.stopLocalUserActivity())
        try adapter.stopLocalUserActivity()

        XCTAssertEqual(backend.releaseIDs, [63, 63])
        XCTAssertNil(adapter.userActivityAssertionID)
    }

    func testCleanupAfterSuccessfulReleaseDoesNotDoubleRelease() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 70)]
        try adapter.declareLocalUserActivity()
        try adapter.stopLocalUserActivity()

        try adapter.stopLocalUserActivity()

        XCTAssertEqual(backend.releaseIDs, [70])
    }

    func testDeclarationAndReleaseAreSerialized() throws {
        let (adapter, backend) = makeAdapter()
        let adapterBox = TestSendableBox(adapter)
        backend.declarationResults = [(kIOReturnSuccess, 90)]
        let declarationEntered = expectation(description: "Declaration entered")
        let allowDeclarationReturn = expectation(description: "Allow declaration")
        let declarationReturned = expectation(description: "Declaration returned")
        let releaseReturned = expectation(description: "Release returned")
        let earlyRelease = expectation(description: "Release entered early")
        earlyRelease.isInverted = true
        backend.onDeclaration = {
            declarationEntered.fulfill()
            _ = XCTWaiter.wait(for: [allowDeclarationReturn], timeout: 1)
        }
        backend.onRelease = {
            earlyRelease.fulfill()
        }

        DispatchQueue.global().async {
            do {
                try adapterBox.value.declareLocalUserActivity()
            } catch {
                XCTFail("Unexpected declaration failure: \(error)")
            }
            declarationReturned.fulfill()
        }
        wait(for: [declarationEntered], timeout: 1)
        DispatchQueue.global().async {
            do {
                try adapterBox.value.releaseUserActivityAssertion()
            } catch {
                XCTFail("Unexpected release failure: \(error)")
            }
            releaseReturned.fulfill()
        }
        wait(for: [earlyRelease], timeout: 0.1)
        allowDeclarationReturn.fulfill()
        wait(for: [declarationReturned, releaseReturned], timeout: 1)

        XCTAssertEqual(backend.maximumActiveCalls, 1)
        XCTAssertEqual(backend.releaseIDs, [90])
    }

    func testAssertionNameFitsRequired128CharacterLimit() throws {
        let (adapter, backend) = makeAdapter()
        backend.declarationResults = [(kIOReturnSuccess, 1)]

        try adapter.declareLocalUserActivity()

        let name = try XCTUnwrap(backend.declarations.first?.name)
        XCTAssertFalse(name.isEmpty)
        XCTAssertLessThanOrEqual(name.utf16.count, 128)
        XCTAssertEqual(name, "Mouser")
    }
}
