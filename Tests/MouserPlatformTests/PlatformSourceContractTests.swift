import Foundation
import XCTest

final class PlatformSourceContractTests: XCTestCase {
    func testNativeAPIAvailabilityAndFrameworkImportsMatchMacOS12Target() throws {
        let manifest = try repositorySource("Package.swift")
        let event = try repositorySource("Sources/MouserPlatform/NativeEventAdapter.swift")
        let session = try repositorySource("Sources/MouserPlatform/NativeSessionAdapter.swift")
        let activity = try repositorySource("Sources/MouserPlatform/NativeUserActivityAdapter.swift")

        XCTAssertTrue(manifest.contains(".macOS(.v12)"))
        XCTAssertFalse(manifest.contains(".macOS(.v13)"))
        XCTAssertTrue(event.contains("import CoreGraphics"))
        XCTAssertTrue(session.contains("import CoreGraphics"))
        XCTAssertTrue(session.contains("import IOKit"))
        XCTAssertTrue(activity.contains("import IOKit.pwr_mgt"))
        XCTAssertFalse(event.contains("#available(macOS 15"))
        XCTAssertFalse(activity.contains("#available(macOS 15"))
    }

    func testProductionNativeCallsRemainInsideSystemBackends() throws {
        let event = try repositorySource("Sources/MouserPlatform/NativeEventAdapter.swift")
        let session = try repositorySource("Sources/MouserPlatform/NativeSessionAdapter.swift")
        let activity = try repositorySource("Sources/MouserPlatform/NativeUserActivityAdapter.swift")
        let eventAdapter = try sourceBody(startingAt: "NativeEventAdapter<", in: event)
        let gateAdapter = try sourceBody(startingAt: "NativeGateAdapter", in: event)
        let sessionAdapter = try sourceBody(startingAt: "NativeSessionAdapter<", in: session)
        let activityAdapter = try sourceBody(startingAt: "NativeUserActivityAdapter<", in: activity)
        let eventBackend = try sourceConcreteTypeBody(conformingTo: "NativeEventBackend", in: event)
        let idleBackend = try sourceConcreteTypeBody(conformingTo: "NativeIdleBackend", in: session)
        let sessionBackend = try sourceConcreteTypeBody(conformingTo: "NativeSessionBackend", in: session)
        let activityBackend = try sourceConcreteTypeBody(conformingTo: "IOPMUserActivityBackend", in: activity)

        for forbidden in [
            "CGPreflightPostEventAccess(", "CGRequestPostEventAccess(", "CGEventSource(",
            "CGEvent(", "CGEventGetLocation(", "CGEventSetIntegerValueField(", "CGEventPost("
        ] {
            XCTAssertFalse(eventAdapter.contains(forbidden), "Event adapter: \(forbidden)")
            XCTAssertFalse(gateAdapter.contains(forbidden), "Gate adapter: \(forbidden)")
        }
        for forbidden in [
            "IOServiceGetMatchingService(", "IORegistryEntryCreateCFProperties(", "IOObjectRelease(",
            "CFNumberGetTypeID(", "CFNumberGetValue(", "CGSessionCopyCurrentDictionary("
        ] {
            XCTAssertFalse(sessionAdapter.contains(forbidden), "Session adapter: \(forbidden)")
        }
        for forbidden in ["IOPMAssertionDeclareUserActivity(", "IOPMAssertionRelease("] {
            XCTAssertFalse(activityAdapter.contains(forbidden), "Activity adapter: \(forbidden)")
        }
        let activeEventBackend = try sourceWithoutComments(eventBackend)
        for required in [
            "CGPreflightPostEventAccess()", "CGRequestPostEventAccess()",
            "CGEventSource(stateID: .hidSystemState)", "CGEvent("
        ] {
            XCTAssertTrue(activeEventBackend.contains(required), "Event backend: \(required)")
        }
        XCTAssertTrue(idleBackend.contains("IOServiceGetMatchingService"))
        XCTAssertTrue(idleBackend.contains("IORegistryEntryCreateCFProperties"))
        XCTAssertTrue(idleBackend.contains("IOObjectRelease"))
        XCTAssertTrue(sessionBackend.contains("CGSessionCopyCurrentDictionary()"))
        XCTAssertTrue(activityBackend.contains("IOPMAssertionDeclareUserActivity"))
        XCTAssertTrue(activityBackend.contains("IOPMAssertionRelease"))
    }

    func testConcreteEventPostUsesActiveCallAfterCommentRemoval() throws {
        let event = try repositorySource("Sources/MouserPlatform/NativeEventAdapter.swift")
        let eventBackend = try sourceConcreteTypeBody(conformingTo: "NativeEventBackend", in: event)
        let postBody = try sourceBody(
            startingAt: "public func post(event: CGEvent, tap: CGEventTapLocation)",
            in: eventBackend
        )
        let activePostBody = try sourceWithoutComments(postBody)

        XCTAssertTrue(activePostBody.contains("event.post(tap: tap)"))
    }

    func testCoreRemainsFoundationOnly() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MouserCore")
        let files = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertTrue(source.contains("import Foundation"), file.path)
            for forbidden in ["import AppKit", "import CoreGraphics", "import IOKit", "import MouserPlatform"] {
                XCTAssertFalse(source.contains(forbidden), "\(file.path): \(forbidden)")
            }
        }
    }

    func testNoCoreOrRestorePathCallsRequestPostEventAccess() throws {
        let engine = try repositorySource("Sources/MouserCore/MouserEngine.swift")
        let gate = try repositorySource("Sources/MouserPlatform/NativeEventAdapter.swift")
        let adapterBody = try sourceBody(startingAt: "NativeEventAdapter<", in: gate)
        let backendBody = try sourceConcreteTypeBody(conformingTo: "NativeEventBackend", in: gate)

        XCTAssertFalse(engine.contains("CGRequestPostEventAccess"))
        XCTAssertFalse(engine.contains("requestPostEventAccess()"))
        XCTAssertTrue(adapterBody.contains("public func requestPostEventAccess() -> Bool"))
        XCTAssertTrue(adapterBody.contains("backend.requestPostEventAccess()"))
        XCTAssertTrue(backendBody.contains("CGRequestPostEventAccess()"))
    }

    func testOwnerUsesNoBlockingCollectionWaitOrProcessConvenienceSignal() throws {
        let owner = try repositorySource("Sources/MouserPlatform/OwnedProcessManager.swift")
        let support = try repositorySource("Sources/MouserPlatform/ProcessSupport.swift")
        let app = try repositorySource("Sources/MouserApp/MouserApp.swift")
        let ownerBody = try sourceBody(startingAt: "OwnedProcessManager<", in: owner)
        let scheduler = try sourceConcreteTypeBody(conformingTo: "ProcessDeadlineScheduling", in: support)
        let collector = try sourceConcreteTypeBody(conformingTo: "OwnedProcessBackend", in: support)
        let collectionBody = try sourceFunctionBody(containing: "waitUntilExit()", in: support)

        XCTAssertTrue(ownerBody.contains("ProcessDeadlineScheduling"))
        XCTAssertTrue(collectionBody.contains("scheduleCollectionJob"))
        XCTAssertFalse(ownerBody.contains("asyncAfter"))
        XCTAssertTrue(scheduler.contains("asyncAfter"))
        for forbidden in [
            "waitUntilExit()", "Thread.sleep", "DispatchSemaphore", "DispatchGroup",
            ".terminate()", ".interrupt()", "ownerQueue.sync", "DispatchQueue.main.sync"
        ] {
            XCTAssertFalse(ownerBody.contains(forbidden), "Owner: \(forbidden)")
        }
        XCTAssertTrue(ownerBody.contains("async"))
        XCTAssertTrue(collector.contains("waitUntilExit()"))
        for forbidden in [".terminate()", ".interrupt()"] {
            XCTAssertFalse(collector.contains(forbidden), "Collector: \(forbidden)")
        }
        for forbidden in [
            "waitUntilExit()", "Thread.sleep", "DispatchSemaphore", "DispatchGroup", "DispatchQueue.main.sync"
        ] {
            XCTAssertFalse(app.contains(forbidden), "AppKit composition: \(forbidden)")
        }
    }
}

private func sourceWithoutComments(_ source: String) throws -> String {
    var result = source
    let expressions = [
        try NSRegularExpression(pattern: #"/\*.*?\*/"#, options: [.dotMatchesLineSeparators]),
        try NSRegularExpression(pattern: #"(?m)//.*$"#)
    ]
    for expression in expressions {
        result = expression.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: ""
        )
    }
    return result
}
