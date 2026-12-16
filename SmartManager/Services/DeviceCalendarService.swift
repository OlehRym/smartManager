import EventKit
import Foundation
import Observation
import SwiftUI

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

    /// Календарі, приховані на екрані «Календар».
    var hiddenCalendarIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenCalendarIds), forKey: Self.hiddenKey) }
    }

    /// Збільшується при кожній зміні в календарях (у т.ч. після синхронізації з Google) — екрани перечитують події.
    private(set) var changeCounter = 0

    private static let calendarKey = "deviceCalendarId"
    private static let hiddenKey = "hiddenCalendarIds"

    init() {
        selectedCalendarId = UserDefaults.standard.string(forKey: Self.calendarKey)
        hiddenCalendarIds = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.status = EKEventStore.authorizationStatus(for: .event)
                self.changeCounter += 1
            }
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

    /// Усі календарі (включно з тими, що лише для читання: свята, підписки) — для фільтра.
    var allCalendars: [EKCalendar] {
        guard hasAccess else { return [] }
        return store.calendars(for: .event).sorted { a, b in
            let ga = Self.isGoogle(a), gb = Self.isGoogle(b)
            if ga != gb { return ga }
            return (a.source.title, a.title) < (b.source.title, b.title)
        }
    }

    /// Події з усіх видимих календарів iPhone (Google, iCloud, Exchange...) за період.
    func entries(from start: Date, to end: Date) -> [CalendarEntry] {
        guard hasAccess else { return [] }
        let calendars = store.calendars(for: .event).filter { !hiddenCalendarIds.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return store.events(matching: predicate).map { event in
            CalendarEntry(
                id: "\(event.eventIdentifier ?? UUID().uuidString)@\(event.startDate.timeIntervalSince1970)",
                title: event.title?.isEmpty == false ? event.title! : "(без назви)",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                calendarName: event.calendar.title,
                color: Color(cgColor: event.calendar.cgColor),
                location: event.location,
                notes: event.notes,
                source: .device,
                eventIdentifier: event.eventIdentifier,
                isRecurring: event.hasRecurrenceRules,
                canDelete: event.calendar.allowsContentModifications
            )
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

        var existing = task.calendarEventId.flatMap { store.event(withIdentifier: $0) }
        // Між акаунтами (iCloud → Google) EventKit події не переносить — видаляємо стару і створюємо нову.
        if let old = existing, old.calendar.source.sourceIdentifier != calendar.source.sourceIdentifier {
            try store.remove(old, span: .futureEvents, commit: false)
            existing = nil
        }
        let event = existing ?? EKEvent(eventStore: store)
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

    /// Видаляє конкретну подію з календаря (для повторюваних — цей екземпляр або цей і всі наступні).
    func delete(entry: CalendarEntry, includingFuture: Bool) throws {
        guard hasAccess, let id = entry.eventIdentifier else { return }
        // Шукаємо саме той екземпляр, який бачить користувач
        let predicate = store.predicateForEvents(
            withStart: entry.start.addingTimeInterval(-60),
            end: entry.start.addingTimeInterval(60),
            calendars: nil
        )
        let occurrence = store.events(matching: predicate).first {
            $0.eventIdentifier == id && abs($0.startDate.timeIntervalSince(entry.start)) < 1
        }
        guard let event = occurrence ?? store.event(withIdentifier: id) else { return }
        try store.remove(event, span: includingFuture ? .futureEvents : .thisEvent, commit: true)
    }

    /// Чи лежить подія вже в календарі, куди зараз пишемо (false — якщо календар змінили).
    func isInTargetCalendar(eventId: String) -> Bool {
        guard hasAccess, let target = targetCalendar,
              let event = store.event(withIdentifier: eventId) else { return true }
        return event.calendar.calendarIdentifier == target.calendarIdentifier
    }

    /// Обраний календар не Google, хоча Google-календар на iPhone є.
    var targetIsNotGoogle: Bool {
        guard let target = targetCalendar else { return false }
        return hasGoogleCalendar && !Self.isGoogle(target)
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
