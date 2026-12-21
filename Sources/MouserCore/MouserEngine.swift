import Foundation

@MainActor
public final class MouserEngine: EngineCoordinating {
    @MainActor
    private final class ShutdownWait {
        private var remainingCount = 2
        private let completion: @MainActor @Sendable () -> Void

        init(completion: @escaping @MainActor @Sendable () -> Void) {
            self.completion = completion
        }

        func completeOneService() {
            remainingCount -= 1
            if remainingCount == 0 {
                completion()
            }
        }
    }

    private enum Trigger {
        case restore
        case enable
        case disable
        case settings
        case reconcile
        case activityTick
        case serviceCompletion
        case vpnTimer
        case wake
    }

    public private(set) var state = EngineState()

    private let settingsStore: SettingsStoring
    private let timeProvider: TimeProviding
    private let timerScheduler: TimerScheduling
    private let pauseEvaluator: SlackPauseEvaluating
    private let nativeGate: NativeGateProviding
    private let userActivity: UserActivityEffect
    private let nativeActivity: NativeActivityEffect
    private let sleepService: SleepPreventionService
    private let vpnService: VPNService

    private let ownerID = UUID()
    private var lastOperationID: UInt64 = 0
    private var nativeSchedulingActive = false
    private var userActivityStopNeeded = false
    private var nativeNeedsImmediateAttempt = false
    private var activityTimer: TimerHandle?
    private var activityTimerToken: GenerationToken?
    private var sleepToken: GenerationToken?
    private var sleepRetryPending = false
    private var vpnCycleHost: String?
    private var vpnAttemptToken: GenerationToken?
    private var vpnAttemptInFlight = false
    private var vpnStoppingToken: GenerationToken?
    private var vpnTimer: TimerHandle?
    private var vpnTimerToken: GenerationToken?

    public init(
        settingsStore: SettingsStoring,
        timeProvider: TimeProviding,
        timerScheduler: TimerScheduling,
        pauseEvaluator: SlackPauseEvaluating,
        nativeGate: NativeGateProviding,
        userActivity: UserActivityEffect,
        nativeActivity: NativeActivityEffect,
        sleepService: SleepPreventionService,
        vpnService: VPNService
    ) {
        self.settingsStore = settingsStore
        self.timeProvider = timeProvider
        self.timerScheduler = timerScheduler
        self.pauseEvaluator = pauseEvaluator
        self.nativeGate = nativeGate
        self.userActivity = userActivity
        self.nativeActivity = nativeActivity
        self.sleepService = sleepService
        self.vpnService = vpnService
    }

    public func restore() {
        guard !state.isShutdown else {
            return
        }
        do {
            guard let restored = try settingsStore.loadSettings() else {
                state.settings = .initial
                state.persistenceError = nil
                reconcile(trigger: .restore)
                return
            }
            state.settings = restored
            state.persistenceError = nil
            reconcile(trigger: .restore)
        } catch {
            state.settings = .initial
            state.persistenceError = .loadFailed(String(describing: error))
            reconcile(trigger: .restore)
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard !state.isShutdown else {
            return
        }
        guard enabled != state.settings.isEnabled else {
            return
        }
        guard let settings = settingsWithEnabled(enabled) else {
            return
        }
        if enabled {
            saveBeforeAccepting(settings, trigger: .enable)
        } else {
            acceptDisablingSettings(settings)
        }
    }

    public func apply(settings: MouserSettings) {
        guard !state.isShutdown else {
            return
        }
        if settings == state.settings && state.persistenceError == nil {
            reconcile(trigger: .settings)
            return
        }
        if settings.isEnabled || state.settings.isEnabled == settings.isEnabled {
            saveBeforeAccepting(settings, trigger: .settings)
        } else {
            acceptDisablingSettings(settings)
        }
    }

    public func reconcile() {
        guard !state.isShutdown else {
            return
        }
        reconcile(trigger: .reconcile)
    }

    public func activityTimerFired(token: GenerationToken) {
        guard !state.isShutdown else {
            return
        }
        guard token == activityTimerToken, token.resource == .nativeActivity else {
            return
        }
        activityTimer = nil
        activityTimerToken = nil
        clearActivityTimerState()
        reconcile(trigger: .activityTick)
    }

    public func sleepCompleted(_ completion: ServiceCompletion) {
        guard !state.isShutdown else {
            return
        }
        guard completion.token == sleepToken else {
            return
        }
        sleepToken = nil
        state.sleepPreventionActive = false
        state.sleepPreventionError = .exited(
            status: completion.exitStatus,
            reason: completion.failureReason
        )
        sleepRetryPending = true
        reconcile(trigger: .serviceCompletion)
    }

    public func vpnCompleted(_ completion: ServiceCompletion) {
        guard !state.isShutdown else {
            return
        }
        if completion.token == vpnStoppingToken {
            vpnStoppingToken = nil
            retryBlockedVPNStart()
            return
        }
        guard completion.token == vpnAttemptToken, vpnAttemptInFlight else {
            return
        }
        vpnAttemptToken = nil
        vpnAttemptInFlight = false
        state.lastVPNCompletion = completion
        if completion.failureReason != nil || completion.exitStatus != 0 {
            state.vpnError = .exited(
                status: completion.exitStatus,
                reason: completion.failureReason
            )
        } else {
            state.vpnError = nil
        }
        scheduleVPNWait()
        reconcile(trigger: .serviceCompletion)
    }

    public func wake() {
        guard !state.isShutdown else {
            return
        }
        reconcile(trigger: .wake)
    }

    public func shutdown() {
        if state.isShutdown {
            releaseUserActivityIfNeeded()
            return
        }
        state.isShutdown = true
        stopNativeActivity(releaseUserActivity: false)
        stopSleepPrevention()
        stopVPN()
        state.activityPauseReasons = []
        nativeNeedsImmediateAttempt = false
        releaseUserActivityIfNeeded()
    }

    public func shutdown(completion: @escaping @MainActor @Sendable () -> Void) {
        shutdown()
        let wait = ShutdownWait(completion: completion)
        sleepService.waitForShutdown { wait.completeOneService() }
        vpnService.waitForShutdown { wait.completeOneService() }
    }

    private func reconcile(trigger: Trigger) {
        guard !state.isShutdown else {
            return
        }
        guard state.settings.isEnabled else {
            stopNativeActivity(releaseUserActivity: trigger == .disable || trigger == .restore)
            stopSleepPrevention()
            stopVPN()
            state.activityPauseReasons = []
            state.nativeActionError = nil
            nativeNeedsImmediateAttempt = false
            return
        }
        reconcileNativeActivity(trigger: trigger)
        reconcileSleepPrevention(trigger: trigger)
        reconcileVPN(trigger: trigger)
    }

    private func saveBeforeAccepting(_ settings: MouserSettings, trigger: Trigger) {
        do {
            try settingsStore.saveSettings(settings)
        } catch {
            state.persistenceError = .saveFailed(String(describing: error))
            return
        }
        let wasCalendarPaused = calendarReasons(for: state.settings).isEmpty == false
        if let previousThreshold = state.settings.nativeIdleThreshold,
           settings.nativeIdleThreshold.map({ $0 < previousThreshold }) ?? true,
           state.activityPauseReasons.contains(.idleThresholdNotMet) {
            nativeNeedsImmediateAttempt = true
        }
        state.settings = settings
        state.persistenceError = nil
        if wasCalendarPaused && calendarReasons(for: settings).isEmpty {
            nativeNeedsImmediateAttempt = true
        }
        reconcile(trigger: trigger)
    }

    private func acceptDisablingSettings(_ settings: MouserSettings) {
        do {
            try settingsStore.saveSettings(settings)
            state.persistenceError = nil
        } catch {
            state.persistenceError = .saveFailed(String(describing: error))
        }
        state.settings = settings
        reconcile(trigger: .disable)
    }

    private func settingsWithEnabled(_ enabled: Bool) -> MouserSettings? {
        try? MouserSettings(
            isEnabled: enabled,
            nativeIdleThreshold: state.settings.nativeIdleThreshold,
            dailySlackPause: state.settings.dailySlackPause,
            slackOffWeekends: state.settings.slackOffWeekends,
            vpnHost: state.settings.vpnHost
        )
    }

    private func reconcileNativeActivity(trigger: Trigger) {
        if !nativeSchedulingActive {
            advanceGeneration(for: .nativeActivity)
            nativeSchedulingActive = true
            userActivityStopNeeded = true
            nativeNeedsImmediateAttempt = true
        }
        if trigger == .activityTick || nativeNeedsImmediateAttempt {
            evaluateNativeActivity()
            nativeNeedsImmediateAttempt = false
        } else {
            let currentReasons = calendarReasons(for: state.settings)
            state.activityPauseReasons.subtract([.dailySlackInterval, .slackWeekend])
            state.activityPauseReasons.formUnion(currentReasons)
        }
        scheduleNativeTimerIfNeeded()
    }

    private func evaluateNativeActivity() {
        state.nativeEvaluationSequence += 1
        state.nativeActionError = nil
        state.lastNativeActionResult = nil
        let calendarReasons = calendarReasons(for: state.settings)
        state.activityPauseReasons = calendarReasons

        guard nativeGate.permissionToPost() else {
            state.activityPauseReasons.insert(.permissionDenied)
            state.nativeActionError = .permissionDenied
            state.lastNativeActionResult = .suppressed(reason: "Permission to post events is denied")
            return
        }
        guard calendarReasons.isEmpty else {
            state.lastNativeActionResult = .suppressed(reason: "A Slack pause is active")
            return
        }
        switch nativeGate.screenLockReading() {
        case .value(true):
            state.activityPauseReasons.insert(.screenLocked)
            state.lastNativeActionResult = .suppressed(reason: "Screen is locked")
            return
        case .unavailable(let reason):
            state.nativeActionError = .lockStateUnavailable(reason)
            state.lastNativeActionResult = .suppressed(reason: reason)
            return
        case .value(false):
            break
        }
        do {
            let idlePermits = try IdleGate.permitsActivity(settings: state.settings) {
                nativeGate.idleTimeReading()
            }
            guard idlePermits else {
                state.activityPauseReasons.insert(.idleThresholdNotMet)
                state.lastNativeActionResult = .suppressed(reason: "Idle threshold is not met")
                return
            }
            try userActivity.declareLocalUserActivity()
            try nativeActivity.postZeroDeltaMouseMoved()
            state.lastNativeActionResult = .posted(at: timeProvider.now)
        } catch let error as NativeActionError {
            state.nativeActionError = error
            state.lastNativeActionResult = .suppressed(reason: String(describing: error))
        } catch {
            let error = NativeActionError.nativeFailure(String(describing: error))
            state.nativeActionError = error
            state.lastNativeActionResult = .suppressed(reason: String(describing: error))
        }
    }

    private func scheduleNativeTimerIfNeeded() {
        guard activityTimer == nil else {
            return
        }
        let token = issueToken(for: .nativeActivity)
        activityTimerToken = token
        state.activityTimerOwnerID = token.ownerID
        state.activityTimerGeneration = token.generation
        state.activityTimerOperationID = token.operationID
        activityTimer = timerScheduler.schedule(
            token: token,
            at: timeProvider.now.addingTimeInterval(30)
        ) { [weak self] token in
            self?.activityTimerFired(token: token)
        }
    }

    private func stopNativeActivity(releaseUserActivity: Bool) {
        if nativeSchedulingActive {
            nativeSchedulingActive = false
            activityTimer?.cancel()
            activityTimer = nil
            activityTimerToken = nil
            clearActivityTimerState()
            advanceGeneration(for: .nativeActivity)
        }
        if releaseUserActivity {
            releaseUserActivityIfNeeded()
        }
    }

    private func releaseUserActivityIfNeeded() {
        guard userActivityStopNeeded else {
            return
        }
        do {
            try userActivity.stopLocalUserActivity()
            userActivityStopNeeded = false
            state.userActivityCleanupError = nil
        } catch {
            state.userActivityCleanupError = .userActivityReleaseFailed(String(describing: error))
        }
    }

    private func clearActivityTimerState() {
        state.activityTimerOwnerID = nil
        state.activityTimerGeneration = nil
        state.activityTimerOperationID = nil
    }

    private func reconcileSleepPrevention(trigger: Trigger) {
        guard sleepToken == nil else {
            return
        }
        guard !sleepRetryPending || trigger == .activityTick else {
            return
        }
        startSleepPrevention()
    }

    private func startSleepPrevention() {
        advanceGeneration(for: .sleepPrevention)
        let token = issueToken(for: .sleepPrevention)
        sleepToken = token
        sleepRetryPending = false
        state.sleepPreventionActive = false
        state.sleepPreventionError = nil
        do {
            try sleepService.start(token: token) { [weak self] completion in
                MainActor.assumeIsolated {
                    self?.sleepCompleted(completion)
                }
            }
            if sleepToken == token {
                state.sleepPreventionActive = true
            }
        } catch {
            guard sleepToken == token else {
                return
            }
            sleepToken = nil
            state.sleepPreventionActive = false
            state.sleepPreventionError = .startFailed(String(describing: error))
            sleepRetryPending = true
        }
    }

    private func stopSleepPrevention() {
        let token = sleepToken
        let hadOwnership = token != nil || state.sleepPreventionActive || sleepRetryPending
        sleepToken = nil
        sleepRetryPending = false
        state.sleepPreventionActive = false
        state.sleepPreventionError = nil
        if hadOwnership {
            advanceGeneration(for: .sleepPrevention)
        }
        if let token {
            sleepService.stop(token: token)
        }
    }

    private func reconcileVPN(trigger: Trigger) {
        guard let host = state.settings.vpnHost else {
            stopVPN()
            return
        }
        if vpnCycleHost != host {
            stopVPN(invalidateGeneration: false)
            advanceGeneration(for: .vpn)
            vpnCycleHost = host
            startVPNAttempt()
            return
        }
        if trigger == .vpnTimer {
            startVPNAttempt()
            return
        }
        state.vpnActive = vpnAttemptInFlight || vpnTimer != nil
    }

    private func startVPNAttempt() {
        guard let host = vpnCycleHost, !vpnAttemptInFlight, vpnTimer == nil else {
            return
        }
        let token = issueToken(for: .vpn)
        vpnAttemptToken = token
        vpnAttemptInFlight = true
        state.vpnActive = true
        state.vpnError = nil
        do {
            try vpnService.start(host: host, token: token) { [weak self] completion in
                MainActor.assumeIsolated {
                    self?.vpnCompleted(completion)
                }
            }
        } catch {
            guard vpnAttemptToken == token else {
                return
            }
            vpnAttemptToken = nil
            vpnAttemptInFlight = false
            state.vpnError = .startFailed(String(describing: error))
            scheduleVPNWait()
        }
    }

    private func scheduleVPNWait() {
        guard vpnCycleHost != nil, vpnTimer == nil, !vpnAttemptInFlight else {
            return
        }
        let token = issueToken(for: .vpn)
        vpnTimerToken = token
        state.vpnActive = true
        vpnTimer = timerScheduler.schedule(
            token: token,
            at: timeProvider.now.addingTimeInterval(60)
        ) { [weak self] token in
            self?.vpnTimerFired(token: token)
        }
    }

    public func vpnTimerFired(token: GenerationToken) {
        guard token == vpnTimerToken else {
            return
        }
        vpnTimer = nil
        vpnTimerToken = nil
        state.vpnActive = false
        reconcile(trigger: .vpnTimer)
    }

    private func stopVPN(invalidateGeneration: Bool = true) {
        let hadCycle = vpnCycleHost != nil || vpnAttemptToken != nil || vpnTimer != nil || state.vpnActive
        let attemptToken = vpnAttemptToken
        vpnTimer?.cancel()
        vpnTimer = nil
        vpnTimerToken = nil
        vpnAttemptToken = nil
        vpnAttemptInFlight = false
        vpnCycleHost = nil
        state.vpnActive = false
        state.vpnError = nil
        if hadCycle && invalidateGeneration {
            advanceGeneration(for: .vpn)
        }
        if let attemptToken {
            vpnStoppingToken = attemptToken
            vpnService.stop(token: attemptToken)
        }
    }

    /// The service refuses a new ping until the stopped one is collected. Retry then, not after the full wait.
    private func retryBlockedVPNStart() {
        guard let vpnTimer, case .startFailed? = state.vpnError else {
            return
        }
        vpnTimer.cancel()
        self.vpnTimer = nil
        vpnTimerToken = nil
        startVPNAttempt()
    }

    private func calendarReasons(for settings: MouserSettings) -> Set<ActivityPauseReason> {
        pauseEvaluator.pauseReasons(
            at: timeProvider.now,
            calendar: timeProvider.calendar,
            settings: settings
        )
    }

    private func issueToken(for resource: ManagedResource) -> GenerationToken {
        lastOperationID += 1
        return GenerationToken(
            ownerID: ownerID,
            resource: resource,
            generation: generation(for: resource),
            operationID: lastOperationID
        )
    }

    private func generation(for resource: ManagedResource) -> UInt64 {
        switch resource {
        case .nativeActivity:
            state.nativeGeneration
        case .sleepPrevention:
            state.sleepGeneration
        case .vpn:
            state.vpnGeneration
        }
    }

    private func advanceGeneration(for resource: ManagedResource) {
        switch resource {
        case .nativeActivity:
            state.nativeGeneration += 1
        case .sleepPrevention:
            state.sleepGeneration += 1
        case .vpn:
            state.vpnGeneration += 1
        }
    }
}
