import EventKit
import Foundation
import Observation

/// Запис подій у Календар iPhone (EventKit).
/// Якщо в iPhone додано Google-акаунт, iOS сама синхронізує ці події з Google Calendar —
/// без Google Cloud, OAuth і будь-яких ключів. Працює для будь-якого користувача.
@MainActor
@Observable
final class DeviceCalendarService {
    @ObservationIgnored private let store = EKEventStore()

    private(set) var status: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    /// Обраний календар (зберігається між запусками).
    var selectedCalendarId: String? {
        didSet { UserDefaults.standard.set(selectedCalendarId, forKey: Self.calendarKey) }
    }

    private static let calendarKey = "deviceCalendarId"

    init() {
        selectedCalendarId = UserDefaults.standard.string(forKey: Self.calendarKey)
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    var hasAccess: Bool { status == .fullAccess }
    var isDenied: Bool { status == .denied || status == .restricted || status == .writeOnly }

    @discardableResult
    func requestAccess() async -> Bool {
        if status == .notDetermined {
            _ = try? await store.requestFullAccessToEvents()
        }
        refresh()
        return hasAccess
    }

    func refresh() {
        status = EKEventStore.authorizationStatus(for: .event)
        if hasAccess { store.refreshSourcesIfNecessary() }
    }

    // MARK: - Calendars

    /// Календарі, у які можна писати; Google-календарі першими.
    var calendars: [EKCalendar] {
        guard hasAccess else { return [] }
        return store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .sorted { a, b in
                let ga = Self.isGoogle(a), gb = Self.isGoogle(b)
                if ga != gb { return ga }
                return (a.source.title, a.title) < (b.source.title, b.title)
            }
    }

    var hasGoogleCalendar: Bool { calendars.contains(where: Self.isGoogle) }

    /// Календар, куди пишемо: обраний → перший Google → календар за замовчуванням.
    var targetCalendar: EKCalendar? {
        guard hasAccess else { return nil }
        if let id = selectedCalendarId, let cal = store.calendar(withIdentifier: id), cal.allowsContentModifications {
            return cal
        }
        return calendars.first(where: Self.isGoogle) ?? store.defaultCalendarForNewEvents
    }

    static func isGoogle(_ calendar: EKCalendar) -> Bool {
        let source = calendar.source.title.lowercased()
        return calendar.source.sourceType == .calDAV
            && (source.contains("gmail") || source.contains("google") || calendar.calendarIdentifier.contains("google"))
    }

    static func displayName(_ calendar: EKCalendar) -> String {
        "\(calendar.title) · \(calendar.source.title)"
    }

    // MARK: - Events

    /// Створює або оновлює подію, повертає її ідентифікатор.
    func save(_ task: TaskItem) throws -> String? {
        guard let calendar = targetCalendar else { return nil }

        let event = task.calendarEventId.flatMap { store.event(withIdentifier: $0) } ?? EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = task.kind == .alarm ? "⏰ \(task.title)" : task.title
        var notes = task.notes
        if !notes.isEmpty { notes += "\n\n" }
        event.notes = notes + "\(task.kind.title) · SmartManager"
        event.startDate = task.date
        let duration = task.kind == .alarm ? 5 : max(5, task.durationMinutes)
        event.endDate = task.date.addingTimeInterval(TimeInterval(duration * 60))
        event.alarms = [EKAlarm(relativeOffset: TimeInterval(-task.reminderMinutesBefore * 60))]
        event.recurrenceRules = Self.recurrence(for: task.repeatRule)

        try store.save(event, span: .futureEvents, commit: true)
        return event.eventIdentifier
    }

    func delete(eventId: String) throws {
        guard hasAccess, let event = store.event(withIdentifier: eventId) else { return }
        try store.remove(event, span: .futureEvents, commit: true)
    }

    private static func recurrence(for rule: RepeatRule) -> [EKRecurrenceRule]? {
        switch rule {
        case .none:
            return nil
        case .daily:
            return [EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)]
        case .weekly:
            return [EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)]
        case .weekdays:
            let days: [EKWeekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
            return [EKRecurrenceRule(
                recurrenceWith: .weekly, interval: 1,
                daysOfTheWeek: days.map { EKRecurrenceDayOfWeek($0) },
                daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil,
                daysOfTheYear: nil, setPositions: nil, end: nil
            )]
        }
    }
}
