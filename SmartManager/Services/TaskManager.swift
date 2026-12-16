import Foundation
import Observation

/// Центральне сховище задач: зберігає локально, ставить нагадування, пише в календар.
/// Календар: основний шлях — Календар iPhone (EventKit), який iOS синхронізує з Google;
/// запасний — пряме Google Calendar API, якщо налаштовано Google Client ID і виконано вхід.
@MainActor
@Observable
final class TaskManager {
    static let shared = TaskManager()

    let auth = GoogleAuthService()
    let deviceCalendar = DeviceCalendarService()
    @ObservationIgnored private let calendarAPI = GoogleCalendarService()
    @ObservationIgnored private let scheduler = ReminderScheduler()

    private(set) var tasks: [TaskItem] = []
    var lastError: String?
    var isSyncing = false
    /// Встановлюється з Siri/Шорткатів/посилання smartmanager://voice — відкриває екран диктування.
    var voiceRequested = false

    @ObservationIgnored private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tasks.json")
    }()

    init() {
        load()
    }

    // MARK: - Queries

    var upcoming: [TaskItem] {
        tasks.filter { !$0.isDone && !$0.isPast }.sorted { $0.date < $1.date }
    }

    var finished: [TaskItem] {
        tasks.filter { $0.isDone || $0.isPast }.sorted { $0.date > $1.date }
    }

    var pendingSyncCount: Int {
        guard canSyncCalendar else { return 0 }
        return tasksNeedingSync.count
    }

    /// Майбутні задачі, яких ще немає в календарі або які лежать не в обраному календарі.
    private var tasksNeedingSync: [TaskItem] {
        tasks.filter { task in
            guard task.syncToGoogle, !task.isDone, !task.isPast else { return false }
            if !task.isInCalendar { return true }
            if let id = task.calendarEventId { return !deviceCalendar.isInTargetCalendar(eventId: id) }
            return false
        }
    }

    /// Є куди писати події.
    var canSyncCalendar: Bool { deviceCalendar.hasAccess || auth.isSignedIn }

    /// Назва місця, куди потрапляють події (для підказок в інтерфейсі).
    var calendarTargetName: String? {
        if let cal = deviceCalendar.targetCalendar { return DeviceCalendarService.displayName(cal) }
        if auth.isSignedIn { return "Google Calendar" }
        return nil
    }

    // MARK: - Lifecycle

    func start() async {
        await scheduler.requestPermissions()
        await SigningExpiry.scheduleReminders()
        await deviceCalendar.requestAccess()
        await auth.restore()
        await syncPending()
    }

    // MARK: - CRUD

    /// Створює або оновлює задачу: нагадування на пристрої + подія в календарі.
    @discardableResult
    func save(_ task: TaskItem) async -> TaskItem {
        var task = await scheduler.schedule(task)
        upsert(task)
        if task.syncToGoogle {
            task = await pushToCalendar(task)
        } else {
            task = await removeFromCalendar(task)
        }
        upsert(task)
        return task
    }

    func delete(_ task: TaskItem) async {
        await scheduler.cancel(task)
        tasks.removeAll { $0.id == task.id }
        persist()
        _ = await removeFromCalendar(task)
    }

    private func pushToCalendar(_ task: TaskItem) async -> TaskItem {
        var task = task
        // 1. Календар iPhone (якщо подія вже створена через Google API — оновлюємо там же)
        if deviceCalendar.hasAccess, task.googleEventId == nil || !auth.isSignedIn {
            do {
                if let id = try deviceCalendar.save(task) {
                    task.calendarEventId = id
                    return task
                }
            } catch {
                lastError = "Збережено на телефоні, але не в календарі: \(error.localizedDescription)"
                return task
            }
        }
        // 2. Пряме Google API
        if auth.isSignedIn {
            do {
                let token = try await auth.accessToken()
                if let eventId = task.googleEventId {
                    task.googleEventId = try await calendarAPI.update(task, eventId: eventId, token: token)
                } else {
                    task.googleEventId = try await calendarAPI.create(task, token: token)
                }
            } catch {
                lastError = "Збережено на телефоні, але не в Google Calendar: \(error.localizedDescription)"
            }
        }
        return task
    }

    private func removeFromCalendar(_ task: TaskItem) async -> TaskItem {
        var task = task
        if let id = task.calendarEventId {
            do {
                try deviceCalendar.delete(eventId: id)
                task.calendarEventId = nil
            } catch {
                lastError = "Не вдалося видалити подію з календаря: \(error.localizedDescription)"
            }
        }
        if let id = task.googleEventId, auth.isSignedIn {
            do {
                let token = try await auth.accessToken()
                try await calendarAPI.delete(eventId: id, token: token)
                task.googleEventId = nil
            } catch {
                lastError = "Не вдалося видалити подію з Google Calendar: \(error.localizedDescription)"
            }
        }
        return task
    }

    func toggleDone(_ task: TaskItem) async {
        var task = task
        task.isDone.toggle()
        if task.isDone {
            await scheduler.cancel(task)
            upsert(task)
        } else {
            task = await scheduler.schedule(task)
            upsert(task)
        }
    }

    /// Відправляє в календар задачі, створені до того, як дали доступ / увійшли,
    /// ті, що не вдалося записати раніше, і переносить події в нововибраний календар.
    /// Викликається при запуску, при поверненні в застосунок і при зміні календаря.
    func syncPending() async {
        guard canSyncCalendar, !isSyncing else { return }
        deviceCalendar.refresh()
        let pending = tasksNeedingSync
        guard !pending.isEmpty else { return }
        lastError = nil
        isSyncing = true
        defer { isSyncing = false }
        for task in pending {
            let updated = await pushToCalendar(task)
            upsert(updated)
            if !updated.isInCalendar || lastError != nil { break } // помилка — не спамимо далі
        }
    }

    // MARK: - Calendar feed

    /// Усі події за період: календарі iPhone (включно з Google) або Google API,
    /// плюс задачі SmartManager, яких ще немає в календарі.
    func calendarEntries(from start: Date, to end: Date) async -> [CalendarEntry] {
        var result: [CalendarEntry] = []

        if deviceCalendar.hasAccess {
            result = deviceCalendar.entries(from: start, to: end)
        } else if auth.isSignedIn {
            do {
                let token = try await auth.accessToken()
                result = try await calendarAPI.list(from: start, to: end, token: token)
            } catch {
                lastError = "Не вдалося завантажити події з Google Calendar: \(error.localizedDescription)"
            }
        }

        // Зв'язуємо події із задачами, щоб по тапу відкривати редактор
        var taskByEvent: [String: UUID] = [:]
        for task in tasks {
            if let id = task.calendarEventId { taskByEvent[id] = task.id }
            if let id = task.googleEventId { taskByEvent[id] = task.id }
        }
        for i in result.indices {
            if let id = result[i].eventIdentifier { result[i].taskId = taskByEvent[id] }
        }

        // Задачі, які ще не потрапили в календар
        for task in tasks where !task.isInCalendar && !task.isDone && task.date >= start && task.date < end {
            let duration = task.kind == .event ? task.durationMinutes : 0
            result.append(CalendarEntry(
                id: "task:\(task.id.uuidString)",
                title: task.title,
                start: task.date,
                end: task.date.addingTimeInterval(TimeInterval(duration * 60)),
                isAllDay: false,
                calendarName: "SmartManager (лише на телефоні)",
                color: .orange,
                notes: task.notes,
                source: .local,
                taskId: task.id
            ))
        }

        return result.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    /// Видаляє подію, обрану на екрані «Календар».
    /// Якщо це задача SmartManager — видаляє задачу (або лише один повтор, якщо так обрано).
    func deleteCalendarEntry(_ entry: CalendarEntry, includingFuture: Bool) async {
        if let taskId = entry.taskId, let task = task(withId: taskId),
           !entry.isRecurring || includingFuture {
            await delete(task)
            return
        }
        switch entry.source {
        case .local:
            if let taskId = entry.taskId, let task = task(withId: taskId) { await delete(task) }
        case .device:
            do {
                try deviceCalendar.delete(entry: entry, includingFuture: includingFuture)
            } catch {
                lastError = "Не вдалося видалити подію: \(error.localizedDescription)"
            }
        case .google:
            guard auth.isSignedIn else { return }
            let id = (entry.isRecurring && !includingFuture ? entry.googleInstanceId : entry.eventIdentifier)
                ?? entry.googleInstanceId
            guard let id else { return }
            do {
                let token = try await auth.accessToken()
                try await calendarAPI.delete(eventId: id, token: token)
            } catch {
                lastError = "Не вдалося видалити подію з Google Calendar: \(error.localizedDescription)"
            }
        }
    }

    /// Прибирає подію задачі з календаря, але залишає саму задачу й нагадування.
    func removeFromCalendarKeepingTask(_ task: TaskItem) async {
        var task = task
        task.syncToGoogle = false
        await save(task)
    }

    func task(withId id: UUID) -> TaskItem? {
        tasks.first { $0.id == id }
    }

    // MARK: - Voice helpers

    /// Розбирає фразу і одразу зберігає задачу (для Siri та автозбереження).
    @discardableResult
    func addFromPhrase(_ phrase: String) async -> TaskItem {
        // Siri може запустити нас у фоні без start() — відновлюємо вхід у Google.
        if !auth.isSignedIn { await auth.restore() }
        let parsed = CommandParser().parse(phrase)
        let task = TaskItem(parsed: parsed, defaults: AppSettings.current)
        return await save(task)
    }

    static func confirmation(for task: TaskItem) -> String {
        "\(task.kind.title): \(task.title), \(spokenDate(task.date))"
    }

    static func spokenDate(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "сьогодні о \(time)" }
        if cal.isDateInTomorrow(date) { return "завтра о \(time)" }
        let day = date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "uk_UA")))
        return "\(day) о \(time)"
    }

    // MARK: - Persistence

    private func upsert(_ task: TaskItem) {
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[i] = task
        } else {
            tasks.append(task)
        }
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        tasks = (try? decoder.decode([TaskItem].self, from: data)) ?? []
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(tasks) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}
