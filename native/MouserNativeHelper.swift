import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

private let accessDenied: Int32 = 2

private func requirePostAccess() {
    guard CGPreflightPostEventAccess() else {
        fputs("Accessibility permission denied\n", stderr)
        exit(accessDenied)
    }
}

private func declareUserActivity() {
    var assertionID: IOPMAssertionID = 0
    let status = IOPMAssertionDeclareUserActivity("Mouser" as CFString, kIOPMUserActiveLocal, &assertionID)
    guard status == kIOReturnSuccess else {
        fputs("Could not declare user activity: \(status)\n", stderr)
        exit(1)
    }
    IOPMAssertionRelease(assertionID)
}

private func postMouseMoved(to point: CGPoint) {
    let source = CGEventSource(stateID: .hidSystemState)
    guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                              mouseCursorPosition: point, mouseButton: .left) else {
        fputs("Could not create mouse event\n", stderr)
        exit(1)
    }
    event.post(tap: .cghidEventTap)
}

private func idleSeconds() throws -> Double {
    let service = IOServiceGetMatchingService(0, IOServiceMatching("IOHIDSystem"))
    guard service != 0 else {
        throw NSError(domain: "MouserNativeHelper", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "IOHIDSystem is unavailable"])
    }
    defer { IOObjectRelease(service) }

    var properties: Unmanaged<CFMutableDictionary>?
    let status = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
    guard status == KERN_SUCCESS,
          let dictionary = properties?.takeRetainedValue() as? [String: Any],
          let idleNanos = dictionary["HIDIdleTime"] as? UInt64 else {
        throw NSError(domain: "MouserNativeHelper", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "HIDIdleTime is unreadable"])
    }
    return Double(idleNanos) / 1_000_000_000.0
}

private func isScreenLocked() throws -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
        throw NSError(domain: "MouserNativeHelper", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Lock-screen state is unavailable"])
    }
    return session["CGSSessionScreenIsLocked"] != nil
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    fputs("Usage: MouserNativeHelper <check-access|idle|locked|zen>\n", stderr)
    exit(1)
}

do {
    switch arguments[1] {
    case "check-access":
        print(CGPreflightPostEventAccess() ? "granted" : "denied")
    case "idle":
        print(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), try idleSeconds()))
    case "locked":
        print(try isScreenLocked() ? "locked" : "unlocked")
    case "zen":
        requirePostAccess()
        declareUserActivity()
        guard let currentPosition = CGEvent(source: nil)?.location else {
            fputs("Could not read pointer location\n", stderr)
            exit(1)
        }
        postMouseMoved(to: currentPosition)
        print("ok")
    default:
        fputs("Unknown command: \(arguments[1])\n", stderr)
        exit(1)
    }
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
