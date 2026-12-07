import SwiftUI

/// Ручне створення та редагування задачі. Можна також надиктувати фразу — поля заповняться самі.
struct TaskEditorView: View {
    @Environment(TaskManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.speechLocaleKey) private var localeId = "uk-UA"

    @State private var task: TaskItem
    @State private var isSaving = false
    @State private var recognizer = SpeechRecognizer()
    @State private var quickPhrase = ""
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool

    init(task: TaskItem) {
        _task = State(initialValue: task)
    }

    private var isNew: Bool { !manager.tasks.contains { $0.id == task.id } }

    static let reminderOptions = [0, 5, 10, 15, 30, 60, 120, 1440]
    static let durationOptions = [15, 30, 45, 60, 90, 120, 180, 240]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Напишіть або надиктуйте: «завтра о 9 до лікаря»", text: $quickPhrase, axis: .vertical)
                            .submitLabel(.done)
                            .onSubmit { applyPhrase(quickPhrase) }
                        Button {
                            toggleDictation()
                        } label: {
                            Image(systemName: recognizer.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                                .font(.title)
                                .foregroundStyle(recognizer.isRecording ? Color.red : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(recognizer.isRecording ? "Зупинити" : "Надиктувати")
                    }
                    if !quickPhrase.isEmpty && !recognizer.isRecording {
                        Button("Заповнити з фрази") { applyPhrase(quickPhrase) }
                    }
                } header: {
                    Text("Швидке введення")
                } footer: {
                    if let error = recognizer.errorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section("Що зробити") {
                    TextField("Назва", text: $task.title)
                        .focused($titleFocused)
                    TextField("Нотатки", text: $task.notes, axis: .vertical)
                        .lineLimit(1...4)
                }

                Section("Коли") {
                    DatePicker("Дата і час", selection: $task.date)
                        .environment(\.locale, Locale(identifier: "uk_UA"))
                    Picker("Повтор", selection: $task.repeatRule) {
                        ForEach(RepeatRule.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section("Тип") {
                    Picker("Тип", selection: $task.kind) {
                        ForEach(TaskKind.allCases) { kind in
                            Label(kind.title, systemImage: kind.icon).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Нагадати", selection: $task.reminderMinutesBefore) {
                        ForEach(Self.reminderOptions, id: \.self) { minutes in
                            Text(minutes == 0 ? "У момент події" : "За \(ReminderScheduler.formatOffset(minutes))")
                                .tag(minutes)
                        }
                    }

                    if task.kind == .event {
                        Picker("Тривалість", selection: $task.durationMinutes) {
                            ForEach(Self.durationOptions, id: \.self) { minutes in
                                Text(minutes < 60 ? "\(minutes) хв" : String(format: "%g год", Double(minutes) / 60))
                                    .tag(minutes)
                            }
                        }
                    }
                }

                Section {
                    Toggle(isOn: $task.syncToGoogle) {
                        Label("Додати в календар", systemImage: "calendar")
                    }
                } footer: {
                    if task.syncToGoogle {
                        if let name = manager.calendarTargetName {
                            Text("Календар: \(name)")
                        } else {
                            Text("Календар ще не підключено (Налаштування). Задача потрапить туди після підключення.")
                        }
                    }
                }

                if !isNew {
                    Section {
                        if task.isInCalendar {
                            Button {
                                Task {
                                    await manager.removeFromCalendarKeepingTask(task)
                                    dismiss()
                                }
                            } label: {
                                Label("Прибрати з календаря (задача залишиться)", systemImage: "calendar.badge.minus")
                            }
                        }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label(task.isInCalendar ? "Видалити задачу і подію" : "Видалити задачу", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Нова задача" : "Редагування")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Скасувати") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Зберегти") { Task { await save() } }
                            .bold()
                            .disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear {
                if task.title.isEmpty { titleFocused = true }
            }
            .confirmationDialog("Видалити «\(task.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Видалити", role: .destructive) {
                    Task {
                        await manager.delete(task)
                        dismiss()
                    }
                }
                Button("Скасувати", role: .cancel) {}
            } message: {
                Text(task.isInCalendar ? "Задачу, нагадування і подію в календарі буде видалено." : "Задачу і нагадування буде видалено.")
            }
            .onDisappear { recognizer.cancel() }
            .onChange(of: recognizer.transcript) { _, text in
                if recognizer.isRecording { quickPhrase = text }
            }
            .onChange(of: task.kind) { _, kind in
                if kind == .alarm { task.reminderMinutesBefore = 0 }
            }
        }
    }

    private func toggleDictation() {
        if recognizer.isRecording {
            recognizer.stop()
            return
        }
        recognizer.onFinish = { text in
            guard !text.isEmpty else { return }
            quickPhrase = text
            applyPhrase(text)
        }
        Task { await recognizer.start(localeIdentifier: localeId) }
    }

    private func applyPhrase(_ phrase: String) {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parsed = CommandParser().parse(trimmed)
        task.title = parsed.title
        task.kind = parsed.kind
        if let date = parsed.date { task.date = date }
        if let offset = parsed.reminderMinutesBefore {
            task.reminderMinutesBefore = Self.reminderOptions.contains(offset) ? offset : task.reminderMinutesBefore
        } else if parsed.kind == .alarm {
            task.reminderMinutesBefore = 0
        }
        task.repeatRule = parsed.repeatRule
    }

    private func save() async {
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        await manager.save(task)
        isSaving = false
        dismiss()
    }
}
