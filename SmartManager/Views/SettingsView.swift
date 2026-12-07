import SwiftUI

struct SettingsView: View {
    @Environment(TaskManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.speechLocaleKey) private var localeId = "uk-UA"
    @AppStorage(AppSettings.autoSaveVoiceKey) private var autoSave = false
    @AppStorage(AppSettings.speakConfirmationKey) private var speakConfirmation = true
    @AppStorage(AppSettings.defaultReminderKey) private var defaultReminder = 10
    @AppStorage(AppSettings.defaultDurationKey) private var defaultDuration = 30
    @AppStorage(AppSettings.syncToGoogleKey) private var syncByDefault = true

    @State private var signInError: String?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                googleSection

                Section("Голос") {
                    Picker("Мова розпізнавання", selection: $localeId) {
                        ForEach(AppSettings.supportedLocales, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    Toggle("Зберігати одразу після диктування", isOn: $autoSave)
                    Toggle("Озвучувати підтвердження", isOn: $speakConfirmation)
                }

                Section("За замовчуванням") {
                    Picker("Нагадати", selection: $defaultReminder) {
                        ForEach(TaskEditorView.reminderOptions, id: \.self) { m in
                            Text(m == 0 ? "У момент події" : "За \(ReminderScheduler.formatOffset(m))").tag(m)
                        }
                    }
                    Picker("Тривалість події", selection: $defaultDuration) {
                        ForEach(TaskEditorView.durationOptions, id: \.self) { m in
                            Text("\(m) хв").tag(m)
                        }
                    }
                    Toggle("Додавати в Google Calendar", isOn: $syncByDefault)
                }

                Section {
                    ForEach(Self.examples, id: \.self) { Text("«\($0)»").font(.callout) }
                } header: {
                    Text("Що можна сказати")
                } footer: {
                    Text("Також працює Siri: «Нагадай у SmartManager» або «Напомни в SmartManager», і кнопка дії на iPhone через Шорткати.")
                }
            }
            .navigationTitle("Налаштування")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var googleSection: some View {
        Section {
            if !manager.auth.isConfigured {
                Label("Google Client ID не налаштовано (див. README, файл Config.xcconfig).",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if manager.auth.isSignedIn {
                VStack(alignment: .leading) {
                    Text(manager.auth.name ?? "Google")
                    Text(manager.auth.email ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Button("Синхронізувати зараз") {
                    Task { await manager.syncPending() }
                }
                .disabled(manager.isSyncing)
                Button("Вийти", role: .destructive) { manager.auth.signOut() }
            } else {
                Button {
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        do {
                            try await manager.auth.signIn()
                            await manager.syncPending()
                        } catch {
                            signInError = error.localizedDescription
                        }
                    }
                } label: {
                    HStack {
                        Label("Увійти через Google", systemImage: "person.crop.circle.badge.plus")
                        if isWorking { Spacer(); ProgressView() }
                    }
                }
                .disabled(isWorking)
            }
            if let signInError {
                Text(signInError).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Google Calendar")
        } footer: {
            Text("Події створюються в основному календарі акаунта зі сповіщенням у потрібний час.")
        }
    }

    static let examples = [
        "Нагадай завтра о 15:30 подзвонити мамі",
        "Будильник на 7 ранку",
        "Будильник по буднях о 6:45",
        "Через 2 години випити ліки",
        "Зустріч з клієнтом у п'ятницю о 10, нагадай за 30 хвилин",
        "25 грудня о 18:00 день народження Олі",
        "Кожного понеділка о 9 планірка",
        "Напомни послезавтра в 7 вечера купить хлеб",
    ]
}
