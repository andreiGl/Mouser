import AppKit
import MouserCore
import MouserPlatform

// The URL comes from AlwaysJiggle v1.1.8 src/main/index.ts:292.
enum AppSupportConfiguration {
    static let privacySettingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    static let authorProfileURLString = "https://github.com/andreiGl"
    static var startupSettingsURLString: String {
        if #available(macOS 13.0, *) {
            return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
        return "x-apple.systempreferences:com.apple.preferences.users?LoginItems"
    }
    static var startupSettingsManualInstructions: String {
        if #available(macOS 13.0, *) {
            return "Open System Settings > General > Login Items. Add Mouser yourself."
        }
        return "Open System Preferences > Users & Groups > Login Items. Add Mouser yourself."
    }
    static let privacySettingsManualInstructions = """
        Open System Settings > Privacy & Security > Accessibility. On macOS 27.0-27.2, open Device Control and Data Access. On macOS 27.3 and later, open Privacy & Security > System & App Protection Override. Add Mouser and choose Override System Protections if macOS requires it. You control any security change.
        """

    static func statusVersionText(_ shortVersion: String?) -> String {
        guard let shortVersion, !shortVersion.isEmpty else {
            return "Version development"
        }
        return "Version \(shortVersion)"
    }
}

@MainActor
public enum MouserAppSupportComposition {
    public static func makeApplicationDelegate() throws -> NSApplicationDelegate {
        MouserApplicationDelegate()
    }
}

@MainActor
private final class MouserApplicationDelegate: NSObject, NSApplicationDelegate {
    private let statusItem: NSStatusItem
    private let controller: MouserAppController
    private let popover: NSPopover
    private let popoverContentController: MenuPopoverViewController

    override init() {
        let settingsStore = UserDefaultsSettingsStore(defaults: .standard)
        let eventAdapter = NativeEventAdapter(backend: CoreGraphicsEventBackend())
        let sessionAdapter = NativeSessionAdapter(
            idleBackend: SystemIdleBackend(),
            sessionBackend: SystemSessionBackend()
        )
        let nativeGate = NativeGateAdapter(access: eventAdapter, readings: sessionAdapter)
        let userActivity = NativeUserActivityAdapter(backend: SystemIOPMUserActivityBackend())
        let processServices = MouserProcessServiceFactory.make(
            appProcessID: ProcessInfo.processInfo.processIdentifier
        )
        let menuBarView = MenuBarView()
        weak var weakController: MouserAppController?
        weak var weakPopoverContentController: MenuPopoverViewController?
        weak var weakStatusItem: NSStatusItem?
        let timerScheduler = AppKitTimerScheduler(
            driver: RunLoopTimerScheduler(),
            onChange: { weakController?.render() }
        )
        let completionDelivery = MainActorServiceCompletionDelivery()
        let sleepService = ObservingSleepService(
            underlying: processServices.sleep,
            delivery: completionDelivery,
            onChange: { weakController?.render() }
        )
        let vpnService = ObservingVPNService(
            underlying: processServices.vpn,
            delivery: completionDelivery,
            onChange: { weakController?.render() }
        )
        let engine = MouserEngine(
            settingsStore: settingsStore,
            timeProvider: SystemTimeProvider(),
            timerScheduler: timerScheduler,
            pauseEvaluator: SlackPauseEvaluator(),
            nativeGate: nativeGate,
            userActivity: userActivity,
            nativeActivity: eventAdapter,
            sleepService: sleepService,
            vpnService: vpnService
        )
        timerScheduler.bind(engine: engine)
        let wakeAdapter = WorkspaceWakeAdapter(
            notificationCenter: NSWorkspace.shared.notificationCenter,
            engine: engine,
            onChange: { weakController?.render() }
        )
        let urlOpener = WorkspaceURLOpener()
        let alertPresenter = AppKitValidationAlertPresenter()
        let controller = MouserAppController(
            engine: engine,
            access: eventAdapter,
            timeProvider: SystemTimeProvider(),
            termination: ApplicationTerminationAdapter(),
            urlOpener: urlOpener,
            wakeAdapter: wakeAdapter,
            menuBarView: menuBarView,
            cleanupIssues: processServices.cleanupIssues,
            onRender: {
                guard let presentation = menuBarView.renderedPresentation else {
                    return
                }
                weakPopoverContentController?.render(
                    presentation,
                    statusItemImage: menuBarView.statusItemImage,
                    isEnabled: engine.state.settings.isEnabled
                )
                weakStatusItem?.button?.image = menuBarView.statusItemImage
                weakStatusItem?.button?.title = ""
                weakStatusItem?.button?.setAccessibilityLabel(menuBarView.statusItemAccessibilityLabel)
            },
            onShowSettings: { weakPopoverContentController?.showSettings() }
        )
        weakController = controller
        let popoverContentController = MenuPopoverViewController(
            appController: controller,
            engine: engine,
            alertPresenter: alertPresenter,
            onRender: { weakController?.render() }
        )
        weakPopoverContentController = popoverContentController
        let newPopover = NSPopover()
        newPopover.behavior = .transient
        newPopover.contentViewController = popoverContentController
        newPopover.contentSize = popoverContentController.preferredContentSize
        popoverContentController.onPreferredContentSizeChange = { [weak newPopover] size in
            newPopover?.contentSize = size
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.controller = controller
        self.popoverContentController = popoverContentController
        popover = newPopover
        weakStatusItem = statusItem
        super.init()
        statusItem.button?.title = ""
        statusItem.button?.target = self
        statusItem.button?.action = #selector(showPopover)
        statusItem.menu = nil
    }

    @objc private func showPopover() {
        guard let button = statusItem.button else {
            return
        }
        popoverContentController.prepareForPopover()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        return controller.applicationShouldTerminate()
    }
}
