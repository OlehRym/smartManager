import AppIntents

/// «Привіт, Siri, нагадай у SmartManager» → Siri питає «Що і коли?» → задача створюється без відкриття застосунку.
struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Додати задачу"
    static var description = IntentDescription("Створює нагадування, будильник або подію з фрази на кшталт «завтра о 9 подзвонити лікарю».")
    static var openAppWhenRun = false

    @Parameter(title: "Що і коли", requestValueDialog: "Що і коли нагадати?")
    var phrase: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let task = await TaskManager.shared.addFromPhrase(phrase)
        let message = "Додано. " + TaskManager.confirmation(for: task)
        return .result(dialog: "\(message)")
    }
}

/// Відкриває застосунок одразу на екрані диктування (зручно для кнопки дії iPhone).
struct OpenVoiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Надиктувати задачу"
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        TaskManager.shared.voiceRequested = true
        return .result()
    }
}

struct SmartManagerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: [
                "Нагадай у \(.applicationName)",
                "Напомни в \(.applicationName)",
                "Add a task in \(.applicationName)",
            ],
            shortTitle: "Нова задача",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: OpenVoiceIntent(),
            phrases: [
                "Надиктувати в \(.applicationName)",
                "Диктовать в \(.applicationName)",
                "Dictate in \(.applicationName)",
            ],
            shortTitle: "Диктування",
            systemImageName: "mic.fill"
        )
    }
}
