import Foundation
import Observation

/// Центральне сховище задач: зберігає локально, ставить нагадування, синхронізує з Google Calendar.
@MainActor
@Observable
final class TaskManager {
    static let shared = TaskManager()

    let auth = GoogleAuthService()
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
        tasks.filter { $0.needsGoogleSync && !$0.isDone }.count
    }

    // MARK: - Lifecycle

    func start() async {
        await scheduler.requestPermissions()
        await auth.restore()
        await syncPending()
    }

    // MARK: - CRUD

    /// Створює або оновлює задачу: нагадування на пристрої + подія в Google Calendar.
    @discardableResult
    func save(_ task: TaskItem) async -> TaskItem {
        var task = await scheduler.schedule(task)
        upsert(task)

        if task.syncToGoogle, auth.isSignedIn {
            do {
                let token = try await auth.accessToken()
                if let eventId = task.googleEventId {
                    task.googleEventId = try await calendarAPI.update(task, eventId: eventId, token: token)
                } else {
                    task.googleEventId = try await calendarAPI.create(task, token: token)
                }
                upsert(task)
            } catch {
                lastError = "Збережено на телефоні, але не в Google Calendar: \(error.localizedDescription)"
            }
        } else if !task.syncToGoogle, let eventId = task.googleEventId, auth.isSignedIn {
            // Синхронізацію вимкнули — прибираємо подію з календаря
            if let token = try? await auth.accessToken() {
                try? await calendarAPI.delete(eventId: eventId, token: token)
                task.googleEventId = nil
                upsert(task)
            }
        }
        return task
    }

    func delete(_ task: TaskItem) async {
        await scheduler.cancel(task)
        tasks.removeAll { $0.id == task.id }
        persist()
        if let eventId = task.googleEventId, auth.isSignedIn {
            do {
                let token = try await auth.accessToken()
                try await calendarAPI.delete(eventId: eventId, token: token)
            } catch {
                lastError = "Не вдалося видалити подію з Google Calendar: \(error.localizedDescription)"
            }
        }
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

    /// Відправляє в Google Calendar задачі, створені без інтернету або до входу в акаунт.
    func syncPending() async {
        guard auth.isSignedIn, !isSyncing else { return }
        let pending = tasks.filter { $0.needsGoogleSync && !$0.isDone && !$0.isPast }
        guard !pending.isEmpty else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let token = try await auth.accessToken()
            for var task in pending {
                task.googleEventId = try await calendarAPI.create(task, token: token)
                upsert(task)
            }
        } catch {
            lastError = "Синхронізація з Google Calendar не вдалася: \(error.localizedDescription)"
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
