import Foundation

struct KylianPreferences: Codable, Equatable, Sendable {
    static let defaults = Self(
        standardDictationShortcut: .standardDictationDefault,
        activeProfileID: "default",
        isCleanupEnabled: true,
        inputDeviceUID: nil
    )

    var standardDictationShortcut: KeyboardShortcut
    var activeProfileID: String
    var isCleanupEnabled: Bool
    var inputDeviceUID: String?

    init(
        standardDictationShortcut: KeyboardShortcut,
        activeProfileID: String,
        isCleanupEnabled: Bool,
        inputDeviceUID: String? = nil
    ) {
        self.standardDictationShortcut = standardDictationShortcut
        self.activeProfileID = activeProfileID
        self.isCleanupEnabled = isCleanupEnabled
        self.inputDeviceUID = inputDeviceUID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        standardDictationShortcut = try container.decodeIfPresent(
            KeyboardShortcut.self,
            forKey: .standardDictationShortcut
        ) ?? Self.defaults.standardDictationShortcut
        activeProfileID = try container.decodeIfPresent(
            String.self,
            forKey: .activeProfileID
        ) ?? Self.defaults.activeProfileID
        isCleanupEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .isCleanupEnabled
        ) ?? Self.defaults.isCleanupEnabled
        inputDeviceUID = try container.decodeIfPresent(
            String.self,
            forKey: .inputDeviceUID
        )
    }
}

@MainActor
protocol KylianPreferencesStoring: AnyObject {
    func load() -> KylianPreferences
    func save(_ preferences: KylianPreferences) throws
}

@MainActor
final class UserDefaultsKylianPreferencesStore: KylianPreferencesStoring {
    nonisolated static let storageKey = "kylian.preferences.v1"

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = UserDefaultsKylianPreferencesStore.storageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        encoder = JSONEncoder()
        decoder = JSONDecoder()
    }

    func load() -> KylianPreferences {
        guard let data = userDefaults.data(forKey: storageKey) else {
            return .defaults
        }

        return (try? decoder.decode(KylianPreferences.self, from: data)) ?? .defaults
    }

    func save(_ preferences: KylianPreferences) throws {
        userDefaults.set(try encoder.encode(preferences), forKey: storageKey)
    }
}
