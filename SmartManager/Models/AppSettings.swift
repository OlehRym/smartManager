import Foundation

/// Ключі налаштувань (використовуються і через @AppStorage у view, і напряму з UserDefaults).
enum AppSettings {
    static let speechLocaleKey = "speechLocale"
    static let defaultReminderKey = "defaultReminderMinutes"
    static let defaultDurationKey = "defaultDurationMinutes"
    static let autoSaveVoiceKey = "autoSaveVoice"
    static let speakConfirmationKey = "speakConfirmation"
    static let syncToGoogleKey = "syncToGoogleByDefault"
    static let autoStopSilenceKey = "autoStopOnSilence"

    static let supportedLocales: [(id: String, title: String)] = [
        ("uk-UA", "Українська"),
        ("ru-RU", "Русский"),
        ("en-US", "English"),
    ]

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            speechLocaleKey: "uk-UA",
            defaultReminderKey: 10,
            defaultDurationKey: 30,
            autoSaveVoiceKey: false,
            speakConfirmationKey: true,
            syncToGoogleKey: true,
            autoStopSilenceKey: false,
        ])
    }

    struct Snapshot {
        var speechLocale: String
        var defaultReminderMinutes: Int
        var defaultDurationMinutes: Int
        var autoSaveVoice: Bool
        var speakConfirmation: Bool
        var syncToGoogleByDefault: Bool
    }

    static var current: Snapshot {
        let d = UserDefaults.standard
        return Snapshot(
            speechLocale: d.string(forKey: speechLocaleKey) ?? "uk-UA",
            defaultReminderMinutes: d.integer(forKey: defaultReminderKey),
            defaultDurationMinutes: max(5, d.integer(forKey: defaultDurationKey)),
            autoSaveVoice: d.bool(forKey: autoSaveVoiceKey),
            speakConfirmation: d.bool(forKey: speakConfirmationKey),
            syncToGoogleByDefault: d.bool(forKey: syncToGoogleKey)
        )
    }
}
