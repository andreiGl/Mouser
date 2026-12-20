import Foundation
import MouserCore
import MouserPlatform

enum EventAccessKind {
    case preflight
    case request
}

enum ActivityIndicator {
    case disabled
    case enabled
    case paused
    case error
}

enum NativeCallIndicator {
    case inactive
    case recent
    case error
}

struct AppPresentation: Equatable {
    let runtimeText: String
    let activityText: String
    let eventAccessText: String
    let sleepText: String
    let vpnText: String
    let vpnCompletionText: String
    let persistenceText: String
    let userActivityCleanupText: String
    let lastActivityText: String
    let activityHelpText: String
    let scheduleText: String
    let cleanupTextByResource: [ManagedResource: String]
    let eventAccessChangeRequired: Bool
    let statusIndicator: ActivityIndicator
    let nativeCallIndicator: NativeCallIndicator

    init(
        runtimeText: String = "",
        activityText: String = "",
        eventAccessText: String = "",
        sleepText: String = "",
        vpnText: String = "",
        vpnCompletionText: String = "",
        persistenceText: String = "",
        userActivityCleanupText: String = "",
        lastActivityText: String = "",
        activityHelpText: String = "",
        scheduleText: String = "",
        cleanupTextByResource: [ManagedResource: String] = [:],
        eventAccessChangeRequired: Bool = false,
        statusIndicator: ActivityIndicator = .disabled,
        nativeCallIndicator: NativeCallIndicator = .inactive
    ) {
        self.runtimeText = runtimeText
        self.activityText = activityText
        self.eventAccessText = eventAccessText
        self.sleepText = sleepText
        self.vpnText = vpnText
        self.vpnCompletionText = vpnCompletionText
        self.persistenceText = persistenceText
        self.userActivityCleanupText = userActivityCleanupText
        self.lastActivityText = lastActivityText
        self.activityHelpText = activityHelpText
        self.scheduleText = scheduleText
        self.cleanupTextByResource = cleanupTextByResource
        self.eventAccessChangeRequired = eventAccessChangeRequired
        self.statusIndicator = statusIndicator
        self.nativeCallIndicator = nativeCallIndicator
    }

    static func make(
        state: EngineState,
        eventAccess: Bool?,
        eventAccessKind: EventAccessKind = .preflight,
        eventAccessOverridesEngineDenial: Bool = false,
        cleanupIssues: [ManagedResource: ProcessCleanupIssue]
    ) -> AppPresentation {
        AppPresentation(
            runtimeText: runtimeText(for: state),
            activityText: activityText(for: state),
            eventAccessText: eventAccessText(
                state: state,
                result: eventAccess,
                kind: eventAccessKind
            ),
            sleepText: sleepText(for: state),
            vpnText: vpnText(for: state),
            vpnCompletionText: vpnCompletionText(for: state.lastVPNCompletion),
            persistenceText: persistenceText(for: state.persistenceError),
            userActivityCleanupText: state.userActivityCleanupError.map {
                "User activity cleanup error: \(String(describing: $0))"
            } ?? "",
            lastActivityText: lastActivityText(for: state.lastNativeActionResult),
            activityHelpText: "An activity call does not confirm delivery or Slack state",
            scheduleText: scheduleText(for: state.settings),
            cleanupTextByResource: cleanupIssues.mapValues(\.reason),
            eventAccessChangeRequired: eventAccessChangeRequired(
                state: state,
                result: eventAccess,
                overridesEngineDenial: eventAccessOverridesEngineDenial
            ),
            statusIndicator: statusIndicator(for: state, cleanupIssues: cleanupIssues),
            nativeCallIndicator: nativeCallIndicator(for: state)
        )
    }

    private static func runtimeText(for state: EngineState) -> String {
        if state.isShutdown {
            return "Mouser: shut down"
        }
        return state.settings.isEnabled ? "Mouser: enabled" : "Mouser: disabled"
    }

    private static func activityText(for state: EngineState) -> String {
        if state.isShutdown {
            if let error = state.nativeActionError {
                return "Native activity: shut down. Error: \(String(describing: error))"
            }
            return "Native activity: shut down"
        }
        guard state.settings.isEnabled else {
            if let error = state.nativeActionError {
                return "Native activity: disabled. Error: \(String(describing: error))"
            }
            return "Native activity: disabled"
        }
        switch state.activityPauseReason {
        case .permissionDenied:
            return "Native activity: event access denied"
        case .screenLocked:
            return "Native activity: screen is locked"
        case .idleThresholdNotMet:
            return "Native activity: idle threshold not met"
        case .dailySlackInterval:
            return "Slack activity paused: daily interval"
        case .slackWeekend:
            return "Slack activity paused: weekend"
        case .nativeFailure(let reason):
            return "Native activity error: \(reason)"
        case nil:
            if case .suppressed(let reason) = state.lastNativeActionResult {
                return "Native activity: \(reason)"
            }
            return "Native activity: no current blocker"
        }
    }

    private static func scheduleText(for settings: MouserSettings) -> String {
        var parts: [String] = []
        if let pause = settings.dailySlackPause {
            let start = String(format: "%02d:%02d", pause.start.hour, pause.start.minute)
            let end = String(format: "%02d:%02d", pause.end.hour, pause.end.minute)
            parts.append("Daily Slack pause: \(start)-\(end)")
        }
        if settings.slackOffWeekends {
            parts.append("Slack activity paused on weekends")
        }
        return parts.isEmpty ? "Schedule: no Slack pauses" : parts.joined(separator: ". ")
    }

    private static func statusIndicator(
        for state: EngineState,
        cleanupIssues: [ManagedResource: ProcessCleanupIssue]
    ) -> ActivityIndicator {
        if state.isShutdown || !state.settings.isEnabled {
            return .disabled
        }
        if state.nativeActionError != nil
            || state.userActivityCleanupError != nil
            || state.persistenceError != nil
            || state.sleepPreventionError != nil
            || state.vpnError != nil
            || !cleanupIssues.isEmpty {
            return .error
        }
        if state.activityPauseReason != nil {
            return .paused
        }
        return .enabled
    }

    private static func nativeCallIndicator(for state: EngineState) -> NativeCallIndicator {
        if state.isShutdown || !state.settings.isEnabled {
            return .inactive
        }
        if state.nativeActionError != nil {
            return .error
        }
        if state.activityPauseReason != nil {
            return .inactive
        }
        if case .posted = state.lastNativeActionResult {
            return .recent
        }
        return .inactive
    }

    private static func eventAccessChangeRequired(
        state: EngineState,
        result: Bool?,
        overridesEngineDenial: Bool
    ) -> Bool {
        guard !state.isShutdown else {
            return false
        }
        if result == false {
            return true
        }
        if state.activityPauseReason == .permissionDenied {
            return result != true || !overridesEngineDenial
        }
        return false
    }

    private static func eventAccessText(
        state: EngineState,
        result: Bool?,
        kind: EventAccessKind
    ) -> String {
        guard let result else {
            if state.nativeActionError == .permissionDenied {
                return "Event access preflight: denied"
            }
            return "Event access: not checked"
        }
        let freshResultText: String
        switch kind {
        case .preflight:
            freshResultText = "Event access preflight: \(result ? "granted" : "denied")"
        case .request:
            freshResultText = "Event access request result: \(result ? "granted" : "denied")"
        }
        if state.nativeActionError == .permissionDenied {
            return "\(freshResultText). Last engine activity: event access denied"
        }
        return freshResultText
    }

    private static func sleepText(for state: EngineState) -> String {
        if let error = state.sleepPreventionError {
            return "Sleep service error: \(String(describing: error))"
        }
        return state.sleepPreventionActive ? "Sleep service: active" : "Sleep service: inactive"
    }

    private static func vpnText(for state: EngineState) -> String {
        guard let host = state.settings.vpnHost else {
            return "VPN: not configured"
        }
        if let error = state.vpnError {
            return "VPN service error for \(host): \(String(describing: error))"
        }
        return state.vpnActive
            ? "VPN service: active for \(host)"
            : "VPN service: inactive for \(host)"
    }

    private static func vpnCompletionText(for completion: ServiceCompletion?) -> String {
        guard let completion else {
            return ""
        }
        if let reason = completion.failureReason {
            return "Last ping failure: \(reason)"
        }
        if let status = completion.exitStatus {
            return "Last ping exit: \(status)"
        }
        return "Last ping status unavailable"
    }

    private static func persistenceText(for error: SettingsPersistenceError?) -> String {
        switch error {
        case .loadFailed(let reason):
            return "Settings load failed: \(reason)"
        case .saveFailed(let reason):
            return "Settings save failed: \(reason)"
        case nil:
            return ""
        }
    }

    private static func lastActivityText(for result: NativeActionResult?) -> String {
        switch result {
        case .posted(let date):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
            return "Last activity call: \(formatter.string(from: date))"
        case .suppressed(let reason):
            return "Last activity result: \(reason)"
        case nil:
            return "No activity call yet"
        }
    }
}
