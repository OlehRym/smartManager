import SwiftUI
import EventKit

struct SettingsView: View {
    @Environment(TaskManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.speechLocaleKey) private var localeId = "uk-UA"
    @AppStorage(AppSettings.autoSaveVoiceKey) private var autoSave = false
    @AppStorage(AppSettings.speakConfirmationKey) private var speakConfirmation = true
    @AppStorage(AppSettings.autoStopSilenceKey) private var autoStopOnSilence = false
    @AppStorage(AppSettings.defaultReminderKey) private var defaultReminder = 10
    @AppStorage(AppSettings.defaultDurationKey) private var defaultDuration = 30
    @AppStorage(AppSettings.syncToGoogleKey) private var syncByDefault = true

    @State private var signInError: String?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                calendarSection
                if manager.auth.isConfigured {
                    googleSection
                }

                Section("Голос") {
                    Picker("Мова розпізнавання", selection: $localeId) {
                        ForEach(AppSettings.supportedLocales, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    Toggle("Зупиняти запис після паузи", isOn: $autoStopOnSilence)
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
                    LabeledContent("Збірка", value: Self.buildDescription)
                    if let expiry = SigningExpiry.expirationDate {
                        LabeledContent("Підпис дійсний до",
                                       value: expiry.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text("Встановлення")
                } footer: {
                    if SigningExpiry.expirationDate != nil {
                        Text("Щоб продовжити, підключіть iPhone кабелем до ноутбука — продовження відбудеться автоматично. За добу до кінця прийде нагадування.")
                    }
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

    /// «df08226 · 16.12.2026 19:12» — коміт і час збірки з CI.
    static var buildDescription: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let commit = (info["SMBuildCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "dev"
        let date = (info["SMBuildDate"] as? String) ?? ""
        return date.isEmpty ? commit : "\(commit) · \(date)"
    }

    @ViewBuilder
    private var calendarSection: some View {
        let calendar = manager.deviceCalendar
        Section {
            if calendar.hasAccess {
                Picker("Календар", selection: Binding(
                    get: { calendar.targetCalendar?.calendarIdentifier ?? "" },
                    set: {
                        calendar.selectedCalendarId = $0
                        // Переносимо вже створені майбутні події в новий календар
                        Task { await manager.syncPending() }
                    }
                )) {
                    ForEach(calendar.calendars, id: \.calendarIdentifier) { cal in
                        Label {
                            Text(DeviceCalendarService.displayName(cal))
                        } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(Color(cgColor: cal.cgColor))
                        }
                        .tag(cal.calendarIdentifier)
                    }
                }
                .pickerStyle(.navigationLink)

                if calendar.targetIsNotGoogle {
                    Label("Обрано не Google-календар — події не потраплять у Google Calendar.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                if manager.pendingSyncCount > 0 {
                    Button("Синхронізувати з календарем (\(manager.pendingSyncCount))") {
                        Task { await manager.syncPending() }
                    }
                    .disabled(manager.isSyncing)
                }
            } else if calendar.isDenied {
                Label("Доступ до календаря заборонено.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Button("Відкрити Параметри") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } else {
                Button {
                    Task {
                        await calendar.requestAccess()
                        await manager.syncPending()
                    }
                } label: {
                    Label("Дозволити доступ до календаря", systemImage: "calendar.badge.plus")
                }
            }
        } header: {
            Text("Календар")
        } footer: {
            if calendar.hasAccess && !calendar.hasGoogleCalendar {
                Text("Google-календаря на iPhone не знайдено. Щоб події з'являлися в Google Calendar, додайте акаунт: Параметри → Програми → Календар → Облікові записи → Додати обліковий запис → Google (увімкніть «Календарі»). Після цього виберіть його тут.")
            } else {
                Text("Події записуються в Календар iPhone, а iOS сама синхронізує їх з Google Calendar. Нічого додатково налаштовувати не треба.")
            }
        }
        .onAppear { calendar.refresh() }
    }

    @ViewBuilder
    private var googleSection: some View {
        Section {
            if manager.auth.isSignedIn {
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
            Text("Пряме підключення Google (необов'язково)")
        } footer: {
            Text("Потрібне лише якщо на iPhone немає Google-акаунта. Події пишуться напряму в основний календар Google.")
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
