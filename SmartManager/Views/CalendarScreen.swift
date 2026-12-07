import EventKit
import SwiftUI

/// Вкладка «Календар»: місячна сітка + події дня, або список найближчих подій.
/// Показує всі події з календарів iPhone (включно з Google Calendar) і задачі SmartManager.
struct CalendarScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case month = "Місяць"
        case agenda = "Найближчі"
        var id: String { rawValue }
    }

    @Environment(TaskManager.self) private var manager

    @State private var mode: Mode = .month
    @State private var month: Date = Self.calendar.startOfMonth(for: Date())
    @State private var selectedDay: Date = Self.calendar.startOfDay(for: Date())
    @State private var monthEntries: [CalendarEntry] = []
    @State private var agendaEntries: [CalendarEntry] = []
    @State private var isLoading = false

    @State private var editing: TaskItem?
    @State private var pendingEdit: TaskItem?
    @State private var details: CalendarEntry?
    @State private var pendingDelete: CalendarEntry?
    @State private var showVoice = false
    @State private var showFilter = false

    static let agendaDays = 60

    static let calendar: Calendar = {
        var c = Calendar.current
        c.firstWeekday = 2 // тиждень з понеділка
        c.locale = Locale(identifier: "uk_UA")
        return c
    }()

    private var cal: Calendar { Self.calendar }

    /// Ключ перезавантаження: місяць, зміни в календарях, задачі.
    private var reloadKey: String {
        "\(month.timeIntervalSince1970)-\(manager.deviceCalendar.changeCounter)-\(manager.tasks.hashValue)-\(manager.deviceCalendar.hiddenCalendarIds.hashValue)-\(manager.canSyncCalendar)"
    }

    var body: some View {
        NavigationStack {
            Group {
                if !manager.canSyncCalendar {
                    noAccessView
                } else {
                    switch mode {
                    case .month: monthView
                    case .agenda: agendaView
                    }
                }
            }
            .navigationTitle("Календар")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Вигляд", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                ToolbarItem(placement: .topBarLeading) {
                    if manager.deviceCalendar.hasAccess {
                        Button {
                            showFilter = true
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                        .accessibilityLabel("Які календарі показувати")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showVoice = true
                    } label: {
                        Image(systemName: "mic")
                    }
                    .accessibilityLabel("Надиктувати")
                    Button {
                        editing = newTask(on: selectedDay)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Додати на обраний день")
                }
            }
            .task(id: reloadKey) { await reload() }
            .refreshable {
                manager.deviceCalendar.refresh()
                await reload()
            }
            .sheet(item: $editing) { TaskEditorView(task: $0) }
            .sheet(item: $details) { entry in
                EventDetailView(entry: entry) {
                    details = nil
                    // даємо листу закритися, потім питаємо підтвердження
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { pendingDelete = entry }
                }
            }
            .confirmationDialog(
                pendingDelete.map { "Видалити «\($0.title)»?" } ?? "",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { entry in
                if entry.isRecurring {
                    Button("Тільки цю подію", role: .destructive) { delete(entry, includingFuture: false) }
                    Button(entry.source == .google ? "Усі повтори" : "Цю і всі наступні", role: .destructive) {
                        delete(entry, includingFuture: true)
                    }
                } else {
                    Button("Видалити", role: .destructive) { delete(entry, includingFuture: false) }
                }
                Button("Скасувати", role: .cancel) {}
            } message: { entry in
                Text(entry.taskId != nil
                     ? "Задачу SmartManager і її нагадування теж буде видалено."
                     : "Подію буде видалено з календаря «\(entry.calendarName)» (і з Google Calendar, якщо він синхронізується).")
            }
            .sheet(isPresented: $showFilter) { CalendarFilterView() }
            .sheet(isPresented: $showVoice, onDismiss: {
                if let task = pendingEdit {
                    pendingEdit = nil
                    editing = task
                }
            }) {
                VoiceCaptureView { pendingEdit = $0 }
            }
        }
    }

    // MARK: - Month

    private var monthView: some View {
        ScrollView {
            VStack(spacing: 12) {
                monthHeader
                weekdayHeader
                monthGrid
                Divider().padding(.top, 4)
                dayList
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { value in
            if value.translation.width < -60 { shiftMonth(1) }
            if value.translation.width > 60 { shiftMonth(-1) }
        })
    }

    private var monthHeader: some View {
        VStack(spacing: 4) {
            HStack {
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left").padding(8) }
                    .accessibilityLabel("Попередній місяць")
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "uk_UA"))).capitalized)
                    .font(.title3.bold())
                if isLoading { ProgressView().padding(.leading, 4) }
                Spacer()
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right").padding(8) }
                    .accessibilityLabel("Наступний місяць")
            }
            if !cal.isDate(month, equalTo: Date(), toGranularity: .month) || !cal.isDateInToday(selectedDay) {
                Button("Сьогодні") {
                    month = cal.startOfMonth(for: Date())
                    selectedDay = cal.startOfDay(for: Date())
                }
                .font(.footnote)
            }
        }
        .padding(.top, 8)
    }

    private var weekdayHeader: some View {
        let symbols = cal.shortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        return HStack(spacing: 0) {
            ForEach(Array(ordered.enumerated()), id: \.offset) { _, s in
                Text(s.uppercased())
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var monthGrid: some View {
        let days = gridDays()
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                if let day {
                    dayCell(day)
                } else {
                    Color.clear.frame(height: 46)
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let isSelected = cal.isDate(day, inSameDayAs: selectedDay)
        let isToday = cal.isDateInToday(day)
        let colors = entries(on: day, in: monthEntries).prefix(3).map(\.color)

        return Button {
            selectedDay = day
        } label: {
            VStack(spacing: 3) {
                Text("\(cal.component(.day, from: day))")
                    .font(.callout.weight(isToday || isSelected ? .bold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : (isToday ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary)))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(isSelected ? Color.accentColor : .clear))
                HStack(spacing: 3) {
                    ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                        Circle().fill(color).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
    }

    private var dayList: some View {
        let items = entries(on: selectedDay, in: monthEntries)
        return VStack(alignment: .leading, spacing: 8) {
            Text(selectedDay.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "uk_UA"))).capitalized)
                .font(.headline)
            if items.isEmpty {
                Text("Немає подій")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(items) { entry in
                    EntryRow(entry: entry)
                        .onTapGesture { open(entry) }
                        .contextMenu {
                            if entry.canDelete {
                                Button(role: .destructive) {
                                    pendingDelete = entry
                                } label: {
                                    Label("Видалити", systemImage: "trash")
                                }
                            }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Agenda

    private var agendaView: some View {
        let groups = groupedAgenda()
        return List {
            if groups.isEmpty && !isLoading {
                ContentUnavailableView("Немає запланованих подій",
                                       systemImage: "calendar",
                                       description: Text("На найближчі \(Self.agendaDays) днів нічого немає."))
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.items) { entry in
                        EntryRow(entry: entry)
                            .contentShape(Rectangle())
                            .onTapGesture { open(entry) }
                            .swipeActions(edge: .trailing) {
                                if entry.canDelete {
                                    Button(role: .destructive) {
                                        pendingDelete = entry
                                    } label: {
                                        Label("Видалити", systemImage: "trash")
                                    }
                                }
                            }
                            .contextMenu {
                                if entry.canDelete {
                                    Button(role: .destructive) {
                                        pendingDelete = entry
                                    } label: {
                                        Label("Видалити", systemImage: "trash")
                                    }
                                }
                            }
                    }
                } header: {
                    Text(sectionTitle(group.day))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func sectionTitle(_ day: Date) -> String {
        let base = day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "uk_UA")))
        if cal.isDateInToday(day) { return "Сьогодні · \(base)" }
        if cal.isDateInTomorrow(day) { return "Завтра · \(base)" }
        return base.capitalized
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [CalendarEntry]
        var id: Date { day }
    }

    private func groupedAgenda() -> [DayGroup] {
        let now = Date()
        let today = cal.startOfDay(for: now)
        var result: [DayGroup] = []
        for offset in 0..<Self.agendaDays {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            var items = entries(on: day, in: agendaEntries)
            if offset == 0 {
                // сьогодні — лише те, що ще не закінчилось
                items = items.filter { $0.isAllDay || $0.end > now || $0.start > now }
            }
            if !items.isEmpty { result.append(DayGroup(day: day, items: items)) }
        }
        return result
    }

    // MARK: - No access

    private var noAccessView: some View {
        ContentUnavailableView {
            Label("Календар не підключено", systemImage: "calendar.badge.exclamationmark")
        } description: {
            Text("Дозвольте доступ до календаря, щоб бачити тут усі події, зокрема з Google Calendar.")
        } actions: {
            if manager.deviceCalendar.isDenied {
                Button("Відкрити Параметри") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Дозволити доступ") {
                    Task {
                        await manager.deviceCalendar.requestAccess()
                        await manager.syncPending()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Logic

    private func reload() async {
        guard manager.canSyncCalendar else { return }
        isLoading = true
        defer { isLoading = false }

        // Сітка: з початку тижня першого дня місяця до кінця останнього тижня
        let gridStart = cal.date(byAdding: .day, value: -7, to: month) ?? month
        let gridEnd = cal.date(byAdding: .day, value: 45, to: month) ?? month
        monthEntries = await manager.calendarEntries(from: gridStart, to: gridEnd)

        let today = cal.startOfDay(for: Date())
        let agendaEnd = cal.date(byAdding: .day, value: Self.agendaDays, to: today) ?? today
        agendaEntries = await manager.calendarEntries(from: today, to: agendaEnd)
    }

    private func entries(on day: Date, in list: [CalendarEntry]) -> [CalendarEntry] {
        list.filter { $0.occurs(on: day, calendar: cal) }
            .sorted { a, b in
                if a.isAllDay != b.isAllDay { return a.isAllDay }
                return a.start < b.start
            }
    }

    private func gridDays() -> [Date?] {
        guard let range = cal.range(of: .day, in: .month, for: month) else { return [] }
        let weekday = cal.component(.weekday, from: month)
        let leading = (weekday - cal.firstWeekday + 7) % 7
        var days: [Date?] = Array(repeating: nil, count: leading)
        for d in range {
            days.append(cal.date(byAdding: .day, value: d - 1, to: month))
        }
        while days.count % 7 != 0 { days.append(nil) }
        return days
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = cal.date(byAdding: .month, value: delta, to: month) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            month = next
            selectedDay = cal.isDate(next, equalTo: Date(), toGranularity: .month) ? cal.startOfDay(for: Date()) : next
        }
    }

    private func delete(_ entry: CalendarEntry, includingFuture: Bool) {
        pendingDelete = nil
        // Одразу прибираємо з екрана, потім видаляємо й перечитуємо
        monthEntries.removeAll { $0.id == entry.id || (includingFuture && entry.isRecurring && $0.eventIdentifier == entry.eventIdentifier && $0.start >= entry.start) }
        agendaEntries.removeAll { $0.id == entry.id || (includingFuture && entry.isRecurring && $0.eventIdentifier == entry.eventIdentifier && $0.start >= entry.start) }
        Task {
            await manager.deleteCalendarEntry(entry, includingFuture: includingFuture)
            await reload()
        }
    }

    private func open(_ entry: CalendarEntry) {
        if let id = entry.taskId, let task = manager.task(withId: id) {
            editing = task
        } else {
            details = entry
        }
    }

    private func newTask(on day: Date) -> TaskItem {
        let s = AppSettings.current
        var date: Date
        if cal.isDateInToday(day) {
            date = cal.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime)
                ?? Date().addingTimeInterval(3600)
        } else {
            date = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        return TaskItem(title: "", date: date, reminderMinutesBefore: s.defaultReminderMinutes,
                        durationMinutes: s.defaultDurationMinutes, syncToGoogle: s.syncToGoogleByDefault)
    }
}

// MARK: - Rows & details

struct EntryRow: View {
    let entry: CalendarEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(entry.color)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(entry.timeText)
                    if entry.taskId != nil {
                        Image(systemName: "mic.fill").accessibilityLabel("Створено в SmartManager")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let location = entry.location, !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(entry.calendarName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(entry.color.opacity(0.08)))
        .contentShape(Rectangle())
    }
}

struct EventDetailView: View {
    let entry: CalendarEntry
    var onDelete: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Circle().fill(entry.color).frame(width: 12, height: 12)
                        Text(entry.title).font(.title3.bold())
                    }
                    Label(entry.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year()
                        .locale(Locale(identifier: "uk_UA"))), systemImage: "calendar")
                    Label(entry.timeText, systemImage: "clock")
                    if let location = entry.location, !location.isEmpty {
                        Label(location, systemImage: "mappin.and.ellipse")
                    }
                    Label(entry.calendarName, systemImage: "tray")
                }
                if let notes = entry.notes, !notes.isEmpty {
                    Section("Нотатки") {
                        Text(notes).textSelection(.enabled)
                    }
                }
                if entry.canDelete, let onDelete {
                    Section {
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Видалити подію", systemImage: "trash")
                        }
                    }
                }
                if entry.source == .device {
                    Section {
                        Button {
                            if let url = URL(string: "calshow:\(entry.start.timeIntervalSinceReferenceDate)") {
                                openURL(url)
                            }
                        } label: {
                            Label("Відкрити в Календарі", systemImage: "arrow.up.forward.app")
                        }
                    }
                }
            }
            .navigationTitle("Подія")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Вибір календарів, які показувати на екрані «Календар».
struct CalendarFilterView: View {
    @Environment(TaskManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let service = manager.deviceCalendar
        let grouped = Dictionary(grouping: service.allCalendars, by: { $0.source.title })
        NavigationStack {
            List {
                ForEach(grouped.keys.sorted(), id: \.self) { source in
                    Section(source) {
                        ForEach(grouped[source] ?? [], id: \.calendarIdentifier) { cal in
                            Toggle(isOn: Binding(
                                get: { !service.hiddenCalendarIds.contains(cal.calendarIdentifier) },
                                set: { visible in
                                    if visible {
                                        service.hiddenCalendarIds.remove(cal.calendarIdentifier)
                                    } else {
                                        service.hiddenCalendarIds.insert(cal.calendarIdentifier)
                                    }
                                }
                            )) {
                                HStack {
                                    Circle().fill(Color(cgColor: cal.cgColor)).frame(width: 10, height: 10)
                                    Text(cal.title)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Календарі")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}

extension Calendar {
    func startOfMonth(for date: Date) -> Date {
        self.date(from: dateComponents([.year, .month], from: date)) ?? startOfDay(for: date)
    }
}
