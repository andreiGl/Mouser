import Foundation
import IOKit
import IOKit.pwr_mgt
import MouserCore

public protocol IOPMUserActivityBackend {
    func declareUserActivity(
        name: String,
        userType: IOPMUserActiveType,
        previousID: IOPMAssertionID
    ) -> (status: IOReturn, assertionID: IOPMAssertionID)

    func releaseUserActivityAssertion(id: IOPMAssertionID) -> IOReturn
}

public final class NativeUserActivityAdapter<Backend: IOPMUserActivityBackend>:
    UserActivityEffect, NativeUserActivityAsserting {
    private let backend: Backend
    private let lock = NSLock()
    private var retainedAssertionID: IOPMAssertionID?

    public var userActivityAssertionID: IOPMAssertionID? {
        lock.lock()
        defer { lock.unlock() }
        return retainedAssertionID
    }

    public init(backend: Backend) {
        self.backend = backend
    }

    public func declareLocalUserActivity() throws {
        lock.lock()
        let previousID = retainedAssertionID ?? IOPMAssertionID(kIOPMNullAssertionID)
        let result = backend.declareUserActivity(
            name: "Mouser",
            userType: kIOPMUserActiveLocal,
            previousID: previousID
        )
        if result.status == kIOReturnSuccess {
            retainedAssertionID = result.assertionID
        }
        lock.unlock()
        guard result.status == kIOReturnSuccess else {
            throw NativeActionError.nativeFailure(
                "User activity declaration failed with status \(result.status)"
            )
        }
    }

    public func stopLocalUserActivity() throws {
        try releaseUserActivityAssertion()
    }

    public func releaseUserActivityAssertion() throws {
        lock.lock()
        let previousID = retainedAssertionID
        guard let assertionID = previousID else {
            lock.unlock()
            return
        }
        let status = backend.releaseUserActivityAssertion(id: assertionID)
        if status == kIOReturnSuccess {
            retainedAssertionID = nil
        }
        lock.unlock()
        guard status == kIOReturnSuccess else {
            throw NativeActionError.userActivityReleaseFailed(
                "User activity release failed with status \(status)"
            )
        }
    }
}

public final class SystemIOPMUserActivityBackend: IOPMUserActivityBackend {
    public init() {}

    public func declareUserActivity(
        name: String,
        userType: IOPMUserActiveType,
        previousID: IOPMAssertionID
    ) -> (status: IOReturn, assertionID: IOPMAssertionID) {
        var assertionID = previousID
        let status = IOPMAssertionDeclareUserActivity(
            name as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        return (status: status, assertionID: assertionID)
    }

    public func releaseUserActivityAssertion(id: IOPMAssertionID) -> IOReturn {
        IOPMAssertionRelease(id)
    }
}
