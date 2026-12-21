import Foundation

public final class UserDefaultsSettingsStore: SettingsStoring {
    private struct StoredSettings: Codable {
        let version: Int
        let isEnabled: Bool
        let nativeIdleThreshold: TimeInterval?
        let dailySlackStart: String?
        let dailySlackEnd: String?
        let slackOffWeekends: Bool
        let vpnHost: String?

        init(settings: MouserSettings) {
            version = 1
            isEnabled = settings.isEnabled
            nativeIdleThreshold = settings.nativeIdleThreshold
            dailySlackStart = settings.dailySlackPause.map {
                String(format: "%02d:%02d", $0.start.hour, $0.start.minute)
            }
            dailySlackEnd = settings.dailySlackPause.map {
                String(format: "%02d:%02d", $0.end.hour, $0.end.minute)
            }
            slackOffWeekends = settings.slackOffWeekends
            vpnHost = settings.vpnHost
        }
    }

    private static let payloadKey = "ca.glotov.mouser.app.settings"
    private static let unreadableBackupKey = "ca.glotov.mouser.app.settings.unreadable-backup"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public init(suiteName: String) throws {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw SettingsPersistenceError.loadFailed("Could not create settings suite: \(suiteName)")
        }
        self.defaults = defaults
    }

    public func loadSettings() throws -> MouserSettings? {
        guard let object = defaults.object(forKey: Self.payloadKey) else {
            return nil
        }
        do {
            guard let data = object as? Data else {
                throw SettingsPersistenceError.loadFailed("Settings payload is not data")
            }
            let stored = try JSONDecoder().decode(StoredSettings.self, from: data)
            guard stored.version == 1 else {
                throw SettingsPersistenceError.loadFailed("Unsupported settings version: \(stored.version)")
            }
            let dailyPause: DailyPauseInterval?
            switch (stored.dailySlackStart, stored.dailySlackEnd) {
            case let (start?, end?):
                dailyPause = try DailyPauseInterval(
                    start: LocalTime.parse(start),
                    end: LocalTime.parse(end)
                )
            case (nil, nil):
                dailyPause = nil
            default:
                throw SettingsPersistenceError.loadFailed("Daily pause requires both times")
            }
            return try MouserSettings(
                isEnabled: stored.isEnabled,
                nativeIdleThreshold: stored.nativeIdleThreshold,
                dailySlackPause: dailyPause,
                slackOffWeekends: stored.slackOffWeekends,
                vpnHost: stored.vpnHost
            )
        } catch let error as SettingsPersistenceError {
            throw error
        } catch {
            throw SettingsPersistenceError.loadFailed(String(describing: error))
        }
    }

    public func saveSettings(_ settings: MouserSettings) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(StoredSettings(settings: settings))
            backUpUnreadablePayload()
            defaults.set(data, forKey: Self.payloadKey)
        } catch {
            throw SettingsPersistenceError.saveFailed(String(describing: error))
        }
    }

    /// Keeps a payload that cannot be loaded, so that saving new settings does not destroy it.
    private func backUpUnreadablePayload() {
        guard let payload = defaults.object(forKey: Self.payloadKey) else {
            return
        }
        do {
            _ = try loadSettings()
        } catch {
            defaults.set(payload, forKey: Self.unreadableBackupKey)
        }
    }
}
