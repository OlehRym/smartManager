import SwiftUI

/// Екран диктування: слухає, показує розпізнаний текст і що з нього вийшло.
struct VoiceCaptureView: View {
    /// Користувач хоче поправити задачу вручну.
    var onEdit: (TaskItem) -> Void

    @Environment(TaskManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.speechLocaleKey) private var localeId = "uk-UA"
    @AppStorage(AppSettings.autoSaveVoiceKey) private var autoSave = false
    @AppStorage(AppSettings.speakConfirmationKey) private var speakConfirmation = true
    @AppStorage(AppSettings.autoStopSilenceKey) private var autoStopOnSilence = false

    @State private var recognizer = SpeechRecognizer()
    @State private var draft: TaskItem?
    @State private var heard = ""
    @State private var saved = false
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer(minLength: 0)

                if let draft {
                    preview(draft)
                } else {
                    listening
                }

                if let error = recognizer.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Spacer(minLength: 0)
                controls
            }
            .padding()
            .navigationTitle(draft == nil ? "Слухаю…" : "Перевірте")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрити") {
                        recognizer.cancel()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { await listen() }
        .onDisappear { recognizer.cancel() }
    }

    // MARK: - Parts

    private var listening: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 140, height: 140)
                    .scaleEffect(1 + CGFloat(recognizer.level) * 0.6)
                    .animation(.easeOut(duration: 0.12), value: recognizer.level)
                Image(systemName: recognizer.isRecording ? "waveform" : "mic.slash")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.variableColor.iterative, isActive: recognizer.isRecording)
            }

            Text(recognizer.transcript.isEmpty
                 ? "Скажіть, що і коли нагадати.\nНаприклад: «Завтра о 15:30 подзвонити мамі»\n\nКоли закінчите — натисніть «Готово»."
                 : recognizer.transcript)
                .font(recognizer.transcript.isEmpty ? .callout : .title3)
                .foregroundStyle(recognizer.transcript.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    private func preview(_ task: TaskItem) -> some View {
        VStack(spacing: 16) {
            if saved {
                Label("Збережено", systemImage: "checkmark.circle.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.green)
            }
            VStack(alignment: .leading, spacing: 10) {
                Label(task.title, systemImage: task.kind.icon)
                    .font(.title3.bold())
                Label(TaskManager.spokenDate(task.date), systemImage: "clock")
                if task.reminderMinutesBefore > 0 {
                    Label("Нагадати за \(ReminderScheduler.formatOffset(task.reminderMinutesBefore))", systemImage: "bell")
                }
                if task.repeatRule != .none {
                    Label(task.repeatRule.title, systemImage: "repeat")
                }
                if task.syncToGoogle {
                    Label(manager.calendarTargetName ?? "Календар (після підключення)",
                          systemImage: "calendar")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))

            Text("«\(heard)»")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var controls: some View {
        if draft != nil, !saved {
            HStack(spacing: 12) {
                Button {
                    Task { await listen() }
                } label: {
                    Label("Ще раз", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    if let draft { onEdit(draft) }
                    dismiss()
                } label: {
                    Label("Змінити", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    Task { await save() }
                } label: {
                    Label("Зберегти", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
            }
            .controlSize(.large)
        } else if draft == nil {
            Button {
                if recognizer.isRecording {
                    recognizer.stop()
                } else {
                    Task { await listen() }
                }
            } label: {
                Label(recognizer.isRecording ? "Готово" : "Слухати знову",
                      systemImage: recognizer.isRecording ? "stop.fill" : "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // MARK: - Logic

    private func listen() async {
        draft = nil
        saved = false
        recognizer.autoStopOnSilence = autoStopOnSilence
        recognizer.onFinish = { text in
            Task { await handle(text) }
        }
        await recognizer.start(localeIdentifier: localeId)
    }

    private func handle(_ text: String) async {
        guard !text.isEmpty else {
            if recognizer.errorMessage == nil {
                recognizer.errorMessage = "Нічого не почув. Спробуйте ще раз."
            }
            return
        }
        heard = text
        let parsed = CommandParser().parse(text)
        draft = TaskItem(parsed: parsed, defaults: AppSettings.current)
        if autoSave {
            await save()
        }
    }

    private func save() async {
        guard let draft, !isSaving else { return }
        isSaving = true
        let stored = await manager.save(draft)
        self.draft = stored
        isSaving = false
        saved = true
        if speakConfirmation {
            Speaker.shared.say("Додано. " + TaskManager.confirmation(for: stored), localeIdentifier: localeId)
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        dismiss()
    }
}
