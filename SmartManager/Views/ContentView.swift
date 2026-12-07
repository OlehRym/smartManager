import SwiftUI

struct ContentView: View {
    @Environment(TaskManager.self) private var manager

    @State private var showVoice = false
    @State private var showSettings = false
    @State private var editing: TaskItem?
    @State private var pendingEdit: TaskItem?

    var body: some View {
        NavigationStack {
            List {
                if !manager.auth.isSignedIn {
                    Section {
                        Button {
                            showSettings = true
                        } label: {
                            Label("Підключіть Google Calendar", systemImage: "calendar.badge.plus")
                        }
                    } footer: {
                        Text("Без входу задачі й нагадування працюють тільки на телефоні.")
                    }
                } else if manager.pendingSyncCount > 0 {
                    Section {
                        Button {
                            Task { await manager.syncPending() }
                        } label: {
                            Label("Відправити в календар: \(manager.pendingSyncCount)",
                                  systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(manager.isSyncing)
                    }
                }

                Section("Найближчі") {
                    if manager.upcoming.isEmpty {
                        ContentUnavailableView {
                            Label("Немає задач", systemImage: "checklist")
                        } description: {
                            Text("Натисніть мікрофон і скажіть, наприклад:\n«Нагадай завтра о 9 подзвонити лікарю»")
                        }
                    }
                    ForEach(manager.upcoming) { task in
                        row(task)
                    }
                }

                if !manager.finished.isEmpty {
                    Section("Виконані та минулі") {
                        ForEach(manager.finished.prefix(50)) { task in
                            row(task)
                        }
                    }
                }
            }
            .navigationTitle("SmartManager")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Налаштування")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = newTask()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Додати вручну")
                }
            }
            .safeAreaInset(edge: .bottom) {
                MicButton { showVoice = true }
                    .padding(.bottom, 8)
            }
            .refreshable { await manager.syncPending() }
            .sheet(isPresented: $showVoice, onDismiss: {
                if let task = pendingEdit {
                    pendingEdit = nil
                    editing = task
                }
            }) {
                VoiceCaptureView { task in
                    pendingEdit = task
                }
            }
            .sheet(item: $editing) { task in
                TaskEditorView(task: task)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("Увага", isPresented: Binding(
                get: { manager.lastError != nil },
                set: { if !$0 { manager.lastError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(manager.lastError ?? "")
            }
            .onChange(of: manager.voiceRequested, initial: true) { _, requested in
                if requested {
                    manager.voiceRequested = false
                    showVoice = true
                }
            }
        }
    }

    private func row(_ task: TaskItem) -> some View {
        TaskRow(task: task) {
            Task { await manager.toggleDone(task) }
        }
        .contentShape(Rectangle())
        .onTapGesture { editing = task }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                Task { await manager.delete(task) }
            } label: {
                Label("Видалити", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                Task { await manager.toggleDone(task) }
            } label: {
                Label(task.isDone ? "Повернути" : "Готово", systemImage: "checkmark")
            }
            .tint(.green)
        }
    }

    private func newTask() -> TaskItem {
        let s = AppSettings.current
        let start = Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0),
                                              matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
        return TaskItem(title: "", date: start, reminderMinutesBefore: s.defaultReminderMinutes,
                        durationMinutes: s.defaultDurationMinutes, syncToGoogle: s.syncToGoogleByDefault)
    }
}

struct TaskRow: View {
    let task: TaskItem
    var onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(task.isDone ? AnyShapeStyle(Color.green) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.isDone ? "Позначити невиконаною" : "Позначити виконаною")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.body.weight(.medium))
                    .strikethrough(task.isDone)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                HStack(spacing: 6) {
                    Image(systemName: task.kind.icon)
                    Text(task.date.formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute()))
                    if task.repeatRule != .none {
                        Image(systemName: "repeat")
                    }
                    if task.reminderMinutesBefore > 0 {
                        Text("· за \(ReminderScheduler.formatOffset(task.reminderMinutesBefore))")
                    }
                }
                .font(.caption)
                .foregroundStyle(task.isPast && !task.isDone ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
            }

            Spacer()

            if task.syncToGoogle {
                Image(systemName: task.googleEventId != nil ? "checkmark.icloud" : "icloud.slash")
                    .foregroundStyle(task.googleEventId != nil ? .blue : .orange)
                    .accessibilityLabel(task.googleEventId != nil ? "У Google Calendar" : "Ще не в Google Calendar")
            }
        }
        .padding(.vertical, 2)
    }
}

struct MicButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mic.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(Circle().fill(Color.accentColor))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        }
        .accessibilityLabel("Надиктувати задачу")
    }
}
