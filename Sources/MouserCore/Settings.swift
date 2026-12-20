import Foundation

public enum SettingsValidationError: Error, Equatable {
    case nonPositiveIdleThreshold
    case invalidVPNHost
}

public enum VPNHostValidator {
    public static func isValid(_ host: String) -> Bool {
        !host.isEmpty
            && host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            && host.rangeOfCharacter(from: .controlCharacters) == nil
            && !host.hasPrefix("-")
            && !host.contains("://")
            && !host.contains("/")
            && host.filter({ $0 == ":" }).count != 1
            && !host.contains("]:")
    }
}

public struct MouserSettings: Equatable, Sendable {
    public static let initial = MouserSettings()

    public let isEnabled: Bool
    public let nativeIdleThreshold: TimeInterval?
    public let dailySlackPause: DailyPauseInterval?
    public let slackOffWeekends: Bool
    public let vpnHost: String?

    public init() {
        isEnabled = false
        nativeIdleThreshold = nil
        dailySlackPause = nil
        slackOffWeekends = false
        vpnHost = nil
    }

    public init(
        isEnabled: Bool,
        nativeIdleThreshold: TimeInterval? = nil,
        dailySlackPause: DailyPauseInterval? = nil,
        slackOffWeekends: Bool = false,
        vpnHost: String? = nil
    ) throws {
        if let nativeIdleThreshold {
            guard nativeIdleThreshold.isFinite, nativeIdleThreshold > 0 else {
                throw SettingsValidationError.nonPositiveIdleThreshold
            }
        }
        if let vpnHost {
            guard VPNHostValidator.isValid(vpnHost) else {
                throw SettingsValidationError.invalidVPNHost
            }
        }
        self.isEnabled = isEnabled
        self.nativeIdleThreshold = nativeIdleThreshold
        self.dailySlackPause = dailySlackPause
        self.slackOffWeekends = slackOffWeekends
        self.vpnHost = vpnHost
    }
}

public protocol SettingsStoring {
    func loadSettings() throws -> MouserSettings?
    func saveSettings(_ settings: MouserSettings) throws
}

public enum SettingsPersistenceError: Error, Equatable, Sendable {
    case loadFailed(String)
    case saveFailed(String)
}
