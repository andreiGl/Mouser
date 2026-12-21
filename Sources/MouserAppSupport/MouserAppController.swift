import AppKit
import Foundation
import MouserCore
import MouserPlatform

@MainActor
final class MouserAppController: NSObject {
    let menuBarView: MenuBarView
    let cleanupIssues: ProcessCleanupIssueObserver
    private let engine: EngineCoordinating
    private let access: NativeEventAccessProviding
    private let termination: ApplicationTerminating
    private let urlOpener: URLOpening
    private let wakeAdapter: WakeObserving
    private let onRender: @MainActor () -> Void
    private let onShowSettings: @MainActor () -> Void
    private var eventAccessResult: Bool?
    private var eventAccessResultSequence: UInt64?
    private var eventAccessKind = EventAccessKind.preflight
    private var privacySettingsFailureText: String?
    private var startupSettingsFailureText: String?
    private var didStart = false
    private var didQuit = false
    private var shutdownCompleted = false
    private var wakeTornDown = false
    private var terminationRequested = false
    private var isAnsweringTerminationRequest = false
    private var terminationReplyPending = false

    init(
        engine: EngineCoordinating,
        access: NativeEventAccessProviding,
        timeProvider: TimeProviding,
        termination: ApplicationTerminating,
        urlOpener: URLOpening,
        wakeAdapter: WakeObserving,
        menuBarView: MenuBarView,
        cleanupIssues: ProcessCleanupIssueObserver,
        onRender: @escaping @MainActor () -> Void,
        onShowSettings: @escaping @MainActor () -> Void = {}
    ) {
        self.engine = engine
        self.access = access
        self.termination = termination
        self.urlOpener = urlOpener
        self.wakeAdapter = wakeAdapter
        self.menuBarView = menuBarView
        self.cleanupIssues = cleanupIssues
        self.onRender = onRender
        self.onShowSettings = onShowSettings
        super.init()
        cleanupIssues.issuesDidChange = { [weak self] in
            self?.cleanupIssuesDidChange()
        }
        menuBarView.enableMenuItem?.target = self
        menuBarView.enableMenuItem?.action = #selector(enable)
        menuBarView.disableMenuItem?.target = self
        menuBarView.disableMenuItem?.action = #selector(disable)
        menuBarView.settingsMenuItem.target = self
        menuBarView.settingsMenuItem.action = #selector(showSettings)
        menuBarView.permissionAccessMenuItem.target = self
        menuBarView.permissionAccessMenuItem.action = #selector(requestPermissionAccess)
        menuBarView.quitMenuItem.target = self
        menuBarView.quitMenuItem.action = #selector(quit)
        _ = timeProvider
    }

    func start() {
        guard !didStart else {
            return
        }
        didStart = true
        engine.restore()
        wakeAdapter.start()
        render()
    }

    @objc func enable() {
        guard !engine.state.settings.isEnabled else {
            return
        }
        let granted = access.preflightPostEventAccess()
        eventAccessResult = granted
        eventAccessResultSequence = engine.state.nativeEvaluationSequence
        eventAccessKind = .preflight
        if !granted {
            eventAccessResult = access.requestPostEventAccess()
            eventAccessResultSequence = engine.state.nativeEvaluationSequence
            eventAccessKind = .request
        }
        engine.setEnabled(true)
        render()
    }

    @objc func disable() {
        guard engine.state.settings.isEnabled else {
            return
        }
        engine.setEnabled(false)
        render()
    }

    @objc func requestPermissionAccess() {
        eventAccessResult = access.requestPostEventAccess()
        eventAccessResultSequence = engine.state.nativeEvaluationSequence
        eventAccessKind = .request
        render()
    }

    @objc func checkEventAccess() {
        eventAccessResult = access.preflightPostEventAccess()
        eventAccessResultSequence = engine.state.nativeEvaluationSequence
        eventAccessKind = .preflight
        render()
    }

    @objc func openPrivacySettings() {
        guard let url = URL(string: AppSupportConfiguration.privacySettingsURLString) else {
            privacySettingsFailureText = AppSupportConfiguration.privacySettingsManualInstructions
            render()
            return
        }
        privacySettingsFailureText = urlOpener.open(url) ? nil : AppSupportConfiguration.privacySettingsManualInstructions
        render()
    }

    @objc func openAuthorProfile() {
        guard let url = URL(string: AppSupportConfiguration.authorProfileURLString) else {
            return
        }
        _ = urlOpener.open(url)
    }

    @objc func openStartupSettings() {
        guard let url = URL(string: AppSupportConfiguration.startupSettingsURLString) else {
            startupSettingsFailureText = AppSupportConfiguration.startupSettingsManualInstructions
            render()
            return
        }
        startupSettingsFailureText = urlOpener.open(url) ? nil : AppSupportConfiguration.startupSettingsManualInstructions
        render()
    }

    @objc func showSettings() {
        onShowSettings()
    }

    @objc func quit() {
        guard !didQuit else {
            return
        }
        didQuit = true
        engine.shutdown { [weak self] in
            guard let self else {
                return
            }
            self.shutdownCompleted = true
            self.terminateIfReady()
        }
        wakeAdapter.teardown()
        wakeTornDown = true
        terminateIfReady()
    }

    func applicationShouldTerminate() -> NSApplication.TerminateReply {
        if terminationRequested {
            return .terminateNow
        }
        isAnsweringTerminationRequest = true
        quit()
        isAnsweringTerminationRequest = false
        if terminationRequested {
            return .terminateNow
        }
        terminationReplyPending = true
        return .terminateLater
    }

    private func terminateIfReady() {
        guard didQuit, shutdownCompleted, wakeTornDown, !terminationRequested else {
            return
        }
        terminationRequested = true
        cleanupIssues.issuesDidChange = nil
        if terminationReplyPending {
            termination.replyToTerminationRequest()
        } else if !isAnsweringTerminationRequest {
            termination.terminate()
        }
    }

    func render() {
        let accessOverridesEngineDenial = eventAccessResultSequence == engine.state.nativeEvaluationSequence
        let hasStaleDenial = eventAccessResult == false && !accessOverridesEngineDenial
        let presentation = AppPresentation.make(
            state: engine.state,
            eventAccess: hasStaleDenial ? nil : eventAccessResult,
            eventAccessKind: eventAccessKind,
            eventAccessOverridesEngineDenial: accessOverridesEngineDenial,
            cleanupIssues: cleanupIssues.issuesByResource
        )
        menuBarView.render(
            presentation,
            isEnabled: engine.state.settings.isEnabled,
            isShutdown: engine.state.isShutdown,
            privacySettingsFailureText: privacySettingsFailureText,
            startupSettingsFailureText: startupSettingsFailureText
        )
        onRender()
    }

    func cleanupIssuesDidChange() {
        render()
    }

}
