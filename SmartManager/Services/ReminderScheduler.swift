import Foundation
import SwiftUI
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif

#if canImport(AlarmKit)
@available(iOS 26.0, *)
struct TaskAlarmMetadata: AlarmMetadata {}
#endif

/// Локальні нагадування (сповіщення) і будильники на пристрої.
/// Працюють навіть без інтернету та без входу в Google.
@MainActor
final class ReminderScheduler {
    private let center = UNUserNotificationCenter.current()

    /// Скільки повторних сигналів робити для «будильника», якщо AlarmKit недоступний.
    private let fallbackAlarmRepeats = 5

    func requestPermissions() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            if AlarmManager.shared.authorizationState == .notDetermined {
                _ = try? await AlarmManager.shared.requestAuthorization()
            }
        }
        #endif
    }

    /// Ставить (або переставляє) нагадування для задачі. Повертає задачу з оновленим alarmId.
    func schedule(_ task: TaskItem) async -> TaskItem {
        var task = task
        await cancel(task)
        task.alarmId = nil
        guard !task.isDone, !task.isPast else { return task }

        if task.kind == .alarm {
            #if canImport(AlarmKit)
            if #available(iOS 26.0, *), let id = try? await scheduleSystemAlarm(task) {
                task.alarmId = id
                return task
            }
            #endif
            await scheduleNotifications(task, alarmLike: true)
        } else {
            await scheduleNotifications(task, alarmLike: false)
        }
        return task
    }

    func cancel(_ task: TaskItem) async {
        let ids = notificationIds(for: task)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *), let id = task.alarmId {
            try? AlarmManager.shared.cancel(id: id)
        }
        #endif
    }

    // MARK: - Notifications

    private func notificationIds(for task: TaskItem) -> [String] {
        let base = task.id.uuidString
        var ids = [base, base + "-early"] + (1...fallbackAlarmRepeats).map { "\(base)-r\($0)" }
        for prefix in [base, base + "-early"] {
            ids += (2...6).map { "\(prefix)-wd\($0)" }
        }
        return ids
    }

    private func scheduleNotifications(_ task: TaskItem, alarmLike: Bool) async {
        let base = task.id.uuidString

        // Основний сигнал у момент події
        await add(id: base, title: task.title,
                  body: alarmLike ? "⏰ Будильник" : task.kind.title,
                  date: task.date, repeatRule: task.repeatRule, alarmLike: alarmLike)

        // Попередження заздалегідь
        if task.reminderMinutesBefore > 0 {
            let early = task.date.addingTimeInterval(TimeInterval(-task.reminderMinutesBefore * 60))
            if task.repeatRule != .none || early > Date() {
                await add(id: base + "-early", title: task.title,
                          body: "Через \(Self.formatOffset(task.reminderMinutesBefore))",
                          date: early, repeatRule: task.repeatRule, alarmLike: false)
            }
        }

        // «Будильник» без AlarmKit: кілька сигналів поспіль щохвилини
        if alarmLike && task.repeatRule == .none {
            for i in 1...fallbackAlarmRepeats {
                await add(id: "\(base)-r\(i)", title: task.title, body: "⏰ Будильник",
                          date: task.date.addingTimeInterval(TimeInterval(i * 60)),
                          repeatRule: .none, alarmLike: true)
            }
        }
    }

    private func add(id: String, title: String, body: String, date: Date,
                     repeatRule: RepeatRule, alarmLike: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let cal = Calendar.current
        let requests: [UNNotificationRequest]
        switch repeatRule {
        case .none:
            guard date > Date() else { return }
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            requests = [UNNotificationRequest(identifier: id, content: content,
                                              trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))]
        case .daily:
            let comps = cal.dateComponents([.hour, .minute], from: date)
            requests = [UNNotificationRequest(identifier: id, content: content,
                                              trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true))]
        case .weekly:
            let comps = cal.dateComponents([.weekday, .hour, .minute], from: date)
            requests = [UNNotificationRequest(identifier: id, content: content,
                                              trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true))]
        case .weekdays:
            // Окремий запит на кожен будній день (2...6 = пн...пт).
            requests = (2...6).map { weekday in
                var comps = cal.dateComponents([.hour, .minute], from: date)
                comps.weekday = weekday
                return UNNotificationRequest(identifier: "\(id)-wd\(weekday)", content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true))
            }
        }
        for request in requests {
            try? await center.add(request)
        }
    }

    static func formatOffset(_ minutes: Int) -> String {
        if minutes % 1440 == 0 { return "\(minutes / 1440) дн." }
        if minutes % 60 == 0 { return "\(minutes / 60) год." }
        return "\(minutes) хв."
    }

    // MARK: - AlarmKit (iOS 26+)

    #if canImport(AlarmKit)
    @available(iOS 26.0, *)
    private func scheduleSystemAlarm(_ task: TaskItem) async throws -> UUID? {
        let manager = AlarmManager.shared
        if manager.authorizationState == .notDetermined {
            _ = try await manager.requestAuthorization()
        }
        guard manager.authorizationState == .authorized else { return nil }

        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: task.title),
            stopButton: AlarmButton(text: "Стоп", textColor: .white, systemImageName: "stop.circle")
        )
        let attributes = AlarmAttributes<TaskAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: TaskAlarmMetadata(),
            tintColor: .orange
        )

        let cal = Calendar.current
        let time = Alarm.Schedule.Relative.Time(
            hour: cal.component(.hour, from: task.date),
            minute: cal.component(.minute, from: task.date)
        )
        let schedule: Alarm.Schedule
        switch task.repeatRule {
        case .none:
            schedule = .fixed(task.date)
        case .daily:
            schedule = .relative(.init(time: time, repeats: .weekly([.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday])))
        case .weekdays:
            schedule = .relative(.init(time: time, repeats: .weekly([.monday, .tuesday, .wednesday, .thursday, .friday])))
        case .weekly:
            schedule = .relative(.init(time: time, repeats: .weekly([Self.localeWeekday(for: task.date)])))
        }

        let id = UUID()
        let configuration = AlarmManager.AlarmConfiguration<TaskAlarmMetadata>(
            schedule: schedule,
            attributes: attributes
        )
        _ = try await manager.schedule(id: id, configuration: configuration)
        return id
    }

    @available(iOS 26.0, *)
    private static func localeWeekday(for date: Date) -> Locale.Weekday {
        switch Calendar.current.component(.weekday, from: date) {
        case 1: return .sunday
        case 2: return .monday
        case 3: return .tuesday
        case 4: return .wednesday
        case 5: return .thursday
        case 6: return .friday
        default: return .saturday
        }
    }
    #endif
}
