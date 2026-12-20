import AppKit
import MouserAppSupport

@main
@MainActor
enum MouserApplication {
    static func main() throws {
        let application = NSApplication.shared
        let delegate = try MouserAppSupportComposition.makeApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
