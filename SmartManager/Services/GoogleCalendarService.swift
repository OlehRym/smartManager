import Foundation

enum GoogleCalendarError: LocalizedError {
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case let .http(code, body):
            return "Google Calendar відповів помилкою \(code): \(body.prefix(200))"
        }
    }
}

/// Мінімальний клієнт Google Calendar API v3 (календар «primary»).
struct GoogleCalendarService {
    private let base = URL(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!

    /// Створює подію й повертає її id.
    func create(_ task: TaskItem, token: String) async throws -> String {
        var request = URLRequest(url: base)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body(for: task))
        let data = try await send(request, token: token)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let id = json?["id"] as? String else {
            throw GoogleCalendarError.http(200, "у відповіді немає id події")
        }
        return id
    }

    /// Оновлює існуючу подію. Якщо її видалили в календарі — створює заново.
    func update(_ task: TaskItem, eventId: String, token: String) async throws -> String {
        var request = URLRequest(url: base.appendingPathComponent(eventId))
        request.httpMethod = "PUT"
        request.httpBody = try JSONSerialization.data(withJSONObject: body(for: task))
        do {
            _ = try await send(request, token: token)
            return eventId
        } catch GoogleCalendarError.http(let code, _) where code == 404 || code == 410 {
            return try await create(task, token: token)
        }
    }

    func delete(eventId: String, token: String) async throws {
        var request = URLRequest(url: base.appendingPathComponent(eventId))
        request.httpMethod = "DELETE"
        do {
            _ = try await send(request, token: token)
        } catch GoogleCalendarError.http(let code, _) where code == 404 || code == 410 {
            // уже видалено — нічого робити не треба
        }
    }

    // MARK: - Private

    private func send(_ request: URLRequest, token: String) async throws -> Data {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw GoogleCalendarError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func body(for task: TaskItem) -> [String: Any] {
        let tz = TimeZone.current.identifier
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone.current

        let duration = task.kind == .alarm ? 5 : max(5, task.durationMinutes)
        let end = task.date.addingTimeInterval(TimeInterval(duration * 60))

        var description = task.notes
        if !description.isEmpty { description += "\n\n" }
        description += "\(task.kind.title) · створено в SmartManager"

        var body: [String: Any] = [
            "summary": task.kind == .alarm ? "⏰ \(task.title)" : task.title,
            "description": description,
            "start": ["dateTime": formatter.string(from: task.date), "timeZone": tz],
            "end": ["dateTime": formatter.string(from: end), "timeZone": tz],
            "reminders": [
                "useDefault": false,
                "overrides": [["method": "popup", "minutes": max(0, task.reminderMinutesBefore)]],
            ],
        ]
        if let rule = task.repeatRule.googleRRule {
            body["recurrence"] = [rule]
        }
        return body
    }
}
