import Foundation

/// Тип задачі: звичайне нагадування, будильник (гучний сигнал) або подія в календарі.
enum TaskKind: String, Codable, CaseIterable, Identifiable {
    case reminder
    case alarm
    case event

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reminder: return "Нагадування"
        case .alarm: return "Будильник"
        case .event: return "Подія"
        }
    }

    var icon: String {
        switch self {
        case .reminder: return "bell.fill"
        case .alarm: return "alarm.fill"
        case .event: return "calendar"
        }
    }
}

/// Повторення задачі.
enum RepeatRule: String, Codable, CaseIterable, Identifiable {
    case none
    case daily
    case weekdays
    case weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Не повторювати"
        case .daily: return "Щодня"
        case .weekdays: return "По буднях"
        case .weekly: return "Щотижня"
        }
    }

    /// Правило RRULE для Google Calendar.
    var googleRRule: String? {
        switch self {
        case .none: return nil
        case .daily: return "RRULE:FREQ=DAILY"
        case .weekdays: return "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"
        case .weekly: return "RRULE:FREQ=WEEKLY"
        }
    }
}

struct TaskItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var notes: String = ""
    var date: Date
    var kind: TaskKind = .reminder
    /// За скільки хвилин до події нагадати (0 — рівно в момент події).
    var reminderMinutesBefore: Int = 0
    var durationMinutes: Int = 30
    var repeatRule: RepeatRule = .none
    var syncToGoogle: Bool = true
    /// Подія через пряме Google API (необов'язковий режим).
    var googleEventId: String?
    /// Подія в Календарі iPhone (основний режим; iOS сама синхронізує з Google).
    var calendarEventId: String?
    var alarmId: UUID?
    var isDone: Bool = false
    var createdAt = Date()

    /// Задача вже є в календарі.
    var isInCalendar: Bool { calendarEventId != nil || googleEventId != nil }

    /// Задача, яку треба (ще) відправити в календар.
    var needsCalendarSync: Bool { syncToGoogle && !isInCalendar }

    var isPast: Bool { repeatRule == .none && date < Date() }
}

extension TaskItem {
    /// Створює задачу з результату розбору голосової/текстової команди.
    init(parsed: ParsedCommand, defaults: AppSettings.Snapshot, now: Date = Date()) {
        self.init(
            title: parsed.title,
            date: parsed.date ?? now.addingTimeInterval(60 * 60),
            kind: parsed.kind,
            reminderMinutesBefore: parsed.reminderMinutesBefore
                ?? (parsed.kind == .alarm ? 0 : defaults.defaultReminderMinutes),
            durationMinutes: defaults.defaultDurationMinutes,
            repeatRule: parsed.repeatRule,
            syncToGoogle: defaults.syncToGoogleByDefault
        )
    }
}
