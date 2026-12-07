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
        return tasks.filter { $0.needsCalendarSync && !$0.isDone && !$0.isPast }.count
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

    /// Відправляє в календар задачі, створені до того, як дали доступ / увійшли.
    func syncPending() async {
        guard canSyncCalendar, !isSyncing else { return }
        let pending = tasks.filter { $0.needsCalendarSync && !$0.isDone && !$0.isPast }
        guard !pending.isEmpty else { return }
        isSyncing = true
        defer { isSyncing = false }
        for task in pending {
            let updated = await pushToCalendar(task)
            upsert(updated)
            if !updated.isInCalendar { break } // помилка — не спамимо далі
        }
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
