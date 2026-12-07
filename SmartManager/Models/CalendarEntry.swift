import SwiftUI

/// Подія для екрана «Календар»: з Календаря iPhone (у т.ч. Google), з Google API або локальна задача.
struct CalendarEntry: Identifiable, Hashable {
    enum Source: Hashable {
        case device
        case google
        case local
    }

    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarName: String
    var color: Color
    var location: String?
    var notes: String?
    var source: Source
    /// Ідентифікатор події в її календарі (для зв'язку із задачею).
    var eventIdentifier: String?
    /// Якщо подію створено в SmartManager — id задачі (відкриваємо редактор).
    var taskId: UUID?
    /// Подія повторюється (при видаленні питаємо: лише цю чи всі наступні).
    var isRecurring: Bool = false
    /// Чи можна змінювати календар цієї події (свята, підписки — лише для читання).
    var canDelete: Bool = true
    /// Google API: id конкретного екземпляра повторюваної події.
    var googleInstanceId: String?

    var timeText: String {
        if isAllDay { return "Весь день" }
        let s = start.formatted(date: .omitted, time: .shortened)
        let e = end.formatted(date: .omitted, time: .shortened)
        return s == e ? s : "\(s) – \(e)"
    }

    /// Чи припадає подія на вказаний день (багатоденні теж враховуються).
    func occurs(on day: Date, calendar: Calendar) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return false }
        let effectiveEnd = end > start ? end : start.addingTimeInterval(1)
        return start < dayEnd && effectiveEnd > dayStart
    }
}
