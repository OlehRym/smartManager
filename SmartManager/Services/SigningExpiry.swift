import Foundation
import UserNotifications

/// Термін дії підпису застосунку (для встановлення через безкоштовний Apple ID — 7 днів).
/// Дату беремо з `embedded.mobileprovision`, який кладе в застосунок інструмент підпису.
/// За добу і за кілька годин до кінця нагадуємо підключити iPhone до ноутбука —
/// там скрипт `smartmanager-refresh` сам перепідпише застосунок.
enum SigningExpiry {
    /// nil — профілю немає (симулятор, TestFlight/App Store) або його не вдалося прочитати.
    static let expirationDate: Date? = readExpirationDate()

    private static let notificationIds = ["signing-expiry-1d", "signing-expiry-3h"]

    static func scheduleReminders() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: notificationIds)
        guard let expiry = expirationDate else { return }

        let reminders: [(id: String, before: TimeInterval, body: String)] = [
            (notificationIds[0], 24 * 3600,
             "Підпис SmartManager закінчується завтра. Підключіть iPhone кабелем до ноутбука — продовження відбудеться саме."),
            (notificationIds[1], 3 * 3600,
             "Підпис SmartManager закінчується за 3 години! Підключіть iPhone до ноутбука, інакше нагадування перестануть працювати."),
        ]
        for r in reminders {
            let fire = expiry.addingTimeInterval(-r.before)
            guard fire > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Продовжіть підпис застосунку"
            content.body = r.body
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content, trigger: trigger))
        }
    }

    private static func readExpirationDate() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // Файл — підписаний CMS-контейнер, усередині якого звичайний XML plist.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["ExpirationDate"] as? Date
    }
}
