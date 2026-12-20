import CoreFoundation
import Foundation
import IOKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform

final class NativeSessionAdapterTests: XCTestCase {
    private func makeAdapter(
        idle: FakeIdleBackend = FakeIdleBackend(),
        session: FakeSessionBackend = FakeSessionBackend()
    ) -> NativeSessionAdapter<FakeIdleBackend, FakeSessionBackend> {
        NativeSessionAdapter(idleBackend: idle, sessionBackend: session)
    }

    private func assertUnavailable(
        _ reading: NativeReading<TimeInterval>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .unavailable(let reason) = reading else {
            return XCTFail("Expected unavailable idle data, got \(reading)", file: file, line: line)
        }
        XCTAssertFalse(reason.isEmpty, file: file, line: line)
    }

    func testMissingIdleServiceReturnsUnavailable() {
        let idle = FakeIdleBackend()
        idle.service = nil

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.matchingNames, ["IOHIDSystem"])
        XCTAssertEqual(idle.releasedServices, [])
    }

    func testIdlePropertyReadFailureReleasesServiceOnceAndReturnsUnavailable() {
        let idle = FakeIdleBackend()
        idle.propertyStatus = -1

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.copiedServices, [17])
        XCTAssertEqual(idle.releasedServices, [17])
    }

    func testMissingIdlePropertyReturnsUnavailable() {
        let idle = FakeIdleBackend()
        idle.properties = ["other": NSNumber(value: 1)]

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.releasedServices, [17])
    }

    func testWrongIdlePropertyTypesReturnUnavailable() {
        for value in ["not a number", true] as [Any] {
            let idle = FakeIdleBackend()
            idle.properties = ["HIDIdleTime": value]

            assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
            XCTAssertEqual(idle.releasedServices, [17])
        }
    }

    func testFractionalAndOutOfRangeIdleNumbersReturnUnavailable() {
        for value in [NSNumber(value: 1.5), NSNumber(value: UInt64.max)] {
            let idle = FakeIdleBackend()
            idle.properties = ["HIDIdleTime": value]

            assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
            XCTAssertEqual(idle.copiedServices, [17])
            XCTAssertEqual(idle.releasedServices, [17])
        }
    }

    func testNegativeIdleNumberReturnsUnavailable() {
        let idle = FakeIdleBackend()
        idle.properties = ["HIDIdleTime": NSNumber(value: -1)]

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.copiedServices, [17])
        XCTAssertEqual(idle.releasedServices, [17])
    }

    func testSuccessfulIdlePropertyReadWithNilPropertiesReturnsUnavailableAndReleasesService() {
        let idle = FakeIdleBackend()
        idle.properties = nil

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.propertyStatus, KERN_SUCCESS)
        XCTAssertEqual(idle.copiedServices, [17])
        XCTAssertEqual(idle.releasedServices, [17])
    }

    func testServiceReleaseFailureReturnsUnavailable() {
        let idle = FakeIdleBackend()
        idle.releaseStatus = -2

        assertUnavailable(makeAdapter(idle: idle).idleTimeReading())
        XCTAssertEqual(idle.releasedServices, [17])
    }

    func testRetainedIOKitPropertiesAndSessionDictionaryOwnership() throws {
        let source = try repositorySource("Sources/MouserPlatform/NativeSessionAdapter.swift")
        let propertiesBody = try sourceFunctionBody(
            containing: "IORegistryEntryCreateCFProperties",
            in: source
        )
        let sessionBody = try sourceFunctionBody(
            containing: "CGSessionCopyCurrentDictionary",
            in: source
        )

        // Source contracts do not prove runtime ownership behavior.
        XCTAssertEqual(occurrenceCount(of: "takeRetainedValue()", in: propertiesBody), 1)
        XCTAssertTrue(sessionBody.contains("return session as? [String: Any]"))
        XCTAssertFalse(sessionBody.contains("passRetained"))
        XCTAssertFalse(source.contains("CFRelease(matching"))
        XCTAssertFalse(source.contains("HIDIdleTimeMicroseconds"))
    }

    func testNanosecondConversionMatchesSelectedHelperBehavior() {
        let cases: [(UInt64, TimeInterval)] = [
            (0, 0),
            (1_000_000_000, 1),
            (1_500_000_000, 1.5)
        ]
        for (nanoseconds, expected) in cases {
            let idle = FakeIdleBackend()
            idle.properties = ["HIDIdleTime": NSNumber(value: nanoseconds)]

            XCTAssertEqual(makeAdapter(idle: idle).idleTimeReading(), .value(expected))
        }
    }

    func testIdleFailureDoesNotCorruptAnotherUsableService() {
        let failed = FakeIdleBackend()
        failed.service = nil
        let usable = FakeIdleBackend()
        usable.properties = ["HIDIdleTime": NSNumber(value: 2_000_000_000 as UInt64)]

        assertUnavailable(makeAdapter(idle: failed).idleTimeReading())
        XCTAssertEqual(makeAdapter(idle: usable).idleTimeReading(), .value(2))
    }

    func testNilSessionDictionaryReturnsUnavailable() {
        let session = FakeSessionBackend()
        session.sessionDictionary = nil

        guard case .unavailable = makeAdapter(session: session).screenLockReading() else {
            return XCTFail("Expected an unavailable lock reading")
        }
    }

    func testEmptySessionDictionaryReturnsUnlocked() {
        let session = FakeSessionBackend()
        session.sessionDictionary = [:]

        XCTAssertEqual(makeAdapter(session: session).screenLockReading(), .value(false))
    }

    func testLockKeyPresenceReturnsLockedAndAbsenceReturnsUnlocked() {
        for value in [false, NSNull()] as [Any] {
            let session = FakeSessionBackend()
            session.sessionDictionary = ["CGSSessionScreenIsLocked": value]
            XCTAssertEqual(makeAdapter(session: session).screenLockReading(), .value(true))
        }
        let session = FakeSessionBackend()
        session.sessionDictionary = ["other": true]
        XCTAssertEqual(makeAdapter(session: session).screenLockReading(), .value(false))
    }
}
