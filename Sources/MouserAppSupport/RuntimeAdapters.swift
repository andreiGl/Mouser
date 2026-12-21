import AppKit
import Foundation
import MouserCore
import MouserPlatform

@MainActor
protocol ApplicationTerminating: AnyObject {
    func terminate()
    /// Completes a request that applicationShouldTerminate answered with terminateLater.
    func replyToTerminationRequest()
}

@MainActor
protocol URLOpening: AnyObject {
    func open(_ url: URL) -> Bool
}

@MainActor
protocol WakeObserving: AnyObject {
    func start()
    func teardown()
}

@MainActor
protocol ValidationAlertPresenting: AnyObject {
    func present(message: String)
    func notifyAccessibility(message: String)
}

@MainActor
final class RunLoopTimerScheduler: TimerScheduling {
    private final class Handle: TimerHandle {
        let token: GenerationToken
        private let timer: Timer

        init(token: GenerationToken, timer: Timer) {
            self.token = token
            self.timer = timer
        }

        func cancel() {
            timer.invalidate()
        }
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { _ in
            callback(token)
        }
        RunLoop.main.add(timer, forMode: .common)
        return Handle(token: token, timer: timer)
    }
}

@MainActor
private final class ScheduledTimerHandle: TimerHandle {
    let token: GenerationToken
    let underlying: TimerHandle
    private weak var scheduler: AppKitTimerScheduler?

    init(token: GenerationToken, underlying: TimerHandle, scheduler: AppKitTimerScheduler) {
        self.token = token
        self.underlying = underlying
        self.scheduler = scheduler
    }

    func cancel() {
        scheduler?.cancelAndInvalidate(self)
    }

    func invalidate() {
        underlying.cancel()
    }
}

@MainActor
final class AppKitTimerScheduler: TimerScheduling {
    weak var engine: EngineCoordinating?
    private let driver: TimerScheduling
    private let onChange: @MainActor () -> Void
    private var handles: [GenerationToken: ScheduledTimerHandle] = [:]
    private var isBound = false

    init(driver: TimerScheduling, onChange: @escaping @MainActor () -> Void) {
        self.driver = driver
        self.onChange = onChange
    }

    func bind(engine: EngineCoordinating) {
        precondition(!isBound)
        isBound = true
        self.engine = engine
    }

    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle {
        handles[token]?.cancel()
        let underlying = driver.schedule(token: token, at: fireDate) { [weak self] firedToken in
            self?.timerFired(firedToken)
        }
        let handle = ScheduledTimerHandle(token: token, underlying: underlying, scheduler: self)
        handles[token] = handle
        _ = callback
        return handle
    }

    fileprivate func cancelAndInvalidate(_ handle: ScheduledTimerHandle) {
        guard handles[handle.token] === handle else {
            return
        }
        handles.removeValue(forKey: handle.token)
        handle.invalidate()
    }

    private func timerFired(_ token: GenerationToken) {
        guard let handle = handles.removeValue(forKey: token) else {
            return
        }
        handle.invalidate()
        switch token.resource {
        case .nativeActivity:
            engine?.activityTimerFired(token: token)
            onChange()
        case .vpn:
            engine?.vpnTimerFired(token: token)
            onChange()
        case .sleepPrevention:
            return
        }
    }
}

final class ObservingSleepService: SleepPreventionService, @unchecked Sendable {
    private let underlying: SleepPreventionService
    private let delivery: MainActorServiceCompletionDelivery
    private let onChange: @MainActor () -> Void

    init(
        underlying: SleepPreventionService,
        delivery: MainActorServiceCompletionDelivery,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.underlying = underlying
        self.delivery = delivery
        self.onChange = onChange
    }

    func start(
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        try underlying.start(token: token) { [weak self] result in
            guard let self else {
                return
            }
            self.delivery.deliver {
                completion(result)
                self.onChange()
            }
        }
    }

    func stop(token: GenerationToken) {
        underlying.stop(token: token)
    }

    @MainActor
    func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        underlying.waitForShutdown(completion: completion)
    }
}

final class ObservingVPNService: VPNService, @unchecked Sendable {
    private let underlying: VPNService
    private let delivery: MainActorServiceCompletionDelivery
    private let onChange: @MainActor () -> Void

    init(
        underlying: VPNService,
        delivery: MainActorServiceCompletionDelivery,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.underlying = underlying
        self.delivery = delivery
        self.onChange = onChange
    }

    func start(
        host: String,
        token: GenerationToken,
        completion: @escaping @Sendable (ServiceCompletion) -> Void
    ) throws {
        try underlying.start(host: host, token: token) { [weak self] result in
            guard let self else {
                return
            }
            self.delivery.deliver {
                completion(result)
                self.onChange()
            }
        }
    }

    func stop(token: GenerationToken) {
        underlying.stop(token: token)
    }

    @MainActor
    func waitForShutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        underlying.waitForShutdown(completion: completion)
    }
}

@MainActor
final class WorkspaceWakeAdapter: WakeObserving {
    private let notificationCenter: NotificationCenter
    private let engine: EngineCoordinating
    private let onChange: @MainActor () -> Void
    private var observerToken: NSObjectProtocol?

    init(
        notificationCenter: NotificationCenter,
        engine: EngineCoordinating,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.engine = engine
        self.onChange = onChange
    }

    func start() {
        guard observerToken == nil else {
            return
        }
        observerToken = notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.engine.wake()
                self.onChange()
            }
        }
    }

    func teardown() {
        guard let observerToken else {
            return
        }
        notificationCenter.removeObserver(observerToken)
        self.observerToken = nil
    }
}

@MainActor
final class ApplicationTerminationAdapter: ApplicationTerminating {
    func terminate() {
        NSApplication.shared.terminate(nil)
    }

    func replyToTerminationRequest() {
        NSApplication.shared.reply(toApplicationShouldTerminate: true)
    }
}

@MainActor
final class WorkspaceURLOpener: URLOpening {
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

@MainActor
final class AppKitValidationAlertPresenter: ValidationAlertPresenting {
    private(set) var lastAlert: NSAlert?

    func present(message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Mouser settings are invalid"
        alert.informativeText = message
        lastAlert = alert
        alert.runModal()
    }

    func notifyAccessibility(message: String) {
        _ = message
        if let lastAlert {
            NSAccessibility.post(element: lastAlert, notification: .announcementRequested)
        }
    }
}
