import XCTest
@testable import SmartManager

final class CommandParserTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Kyiv")!
        c.locale = Locale(identifier: "uk_UA")
        return c
    }()

    /// Понеділок, 7 грудня 2026, 12:00.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12, minute: 0))!
    }

    private func parse(_ text: String) -> ParsedCommand {
        CommandParser(now: now, calendar: calendar).parse(text)
    }

    private func components(_ date: Date?) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date!)
    }

    private func assertDate(_ text: String, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int,
                            file: StaticString = #filePath, line: UInt = #line) {
        let c = components(parse(text).date)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [y, mo, d, h, mi], text, file: file, line: line)
    }

    func testTomorrowWithTimeUkrainian() {
        let r = parse("Нагадай завтра о 15:30 подзвонити мамі")
        XCTAssertEqual(r.title, "Подзвонити мамі")
        XCTAssertEqual(r.kind, .reminder)
        XCTAssertTrue(r.hasExplicitTime)
        assertDate("Нагадай завтра о 15:30 подзвонити мамі", 2026, 12, 8, 15, 30)
    }

    func testRussian() {
        let r = parse("напомни послезавтра в 7 вечера купить хлеб")
        XCTAssertEqual(r.title, "Купить хлеб")
        assertDate("напомни послезавтра в 7 вечера купить хлеб", 2026, 12, 9, 19, 0)
    }

    func testAlarm() {
        let r = parse("Будильник на 7 ранку")
        XCTAssertEqual(r.kind, .alarm)
        XCTAssertEqual(r.title, "Будильник")
        assertDate("Будильник на 7 ранку", 2026, 12, 8, 7, 0) // 7:00 сьогодні вже минуло
    }

    func testAlarmDaily() {
        let r = parse("постав будильник щодня на 6:45")
        XCTAssertEqual(r.kind, .alarm)
        XCTAssertEqual(r.repeatRule, .daily)
        assertDate("постав будильник щодня на 6:45", 2026, 12, 8, 6, 45)
    }

    func testRelative() {
        let r = parse("через 2 години випити ліки")
        XCTAssertEqual(r.title, "Випити ліки")
        assertDate("через 2 години випити ліки", 2026, 12, 7, 14, 0)
        assertDate("напомни через полчаса проверить почту", 2026, 12, 7, 12, 30)
        assertDate("нагадай через 15 хвилин вимкнути плиту", 2026, 12, 7, 12, 15)
    }

    func testWeekday() {
        let r = parse("Зустріч з клієнтом у п'ятницю о 10")
        XCTAssertEqual(r.kind, .event)
        XCTAssertEqual(r.title, "Зустріч з клієнтом")
        assertDate("Зустріч з клієнтом у п'ятницю о 10", 2026, 12, 11, 10, 0)
        // Понеділок 10:00 вже минув — наступний понеділок
        assertDate("в понедельник в 10 планерка", 2026, 12, 14, 10, 0)
    }

    func testMonthName() {
        let r = parse("25 грудня о 18:00 день народження Олі")
        XCTAssertEqual(r.title, "День народження Олі")
        assertDate("25 грудня о 18:00 день народження Олі", 2026, 12, 25, 18, 0)
        // Минула дата без року — наступного року
        assertDate("нагадай 3 березня оплатити податки", 2027, 3, 3, 9, 0)
    }

    func testNumericDate() {
        assertDate("оплатити інтернет 15.01 о 9:30", 2027, 1, 15, 9, 30)
        assertDate("здати звіт 20.12.2026", 2026, 12, 20, 9, 0)
    }

    func testReminderOffset() {
        let r = parse("завтра о 14:00 зустріч, нагадай за 15 хвилин")
        XCTAssertEqual(r.reminderMinutesBefore, 15)
        XCTAssertEqual(r.title, "Зустріч")
        assertDate("завтра о 14:00 зустріч, нагадай за 15 хвилин", 2026, 12, 8, 14, 0)
    }

    func testTimeOnlyInPastMovesToTomorrow() {
        assertDate("о 9 полити квіти", 2026, 12, 8, 9, 0)
        assertDate("о 15 полити квіти", 2026, 12, 7, 15, 0)
    }

    func testPeriodWords() {
        assertDate("завтра ввечері погуляти з собакою", 2026, 12, 8, 19, 0)
        assertDate("сьогодні о 3 дня забрати посилку", 2026, 12, 7, 15, 0)
    }

    func testOrdinalHour() {
        assertDate("завтра о третій забрати дитину", 2026, 12, 8, 3, 0)
        assertDate("завтра о третій дня забрати дитину", 2026, 12, 8, 15, 0)
    }

    func testWeeklyRepeat() {
        let r = parse("кожного понеділка о 9 планірка")
        XCTAssertEqual(r.repeatRule, .weekly)
        XCTAssertEqual(r.title, "Планірка")
        assertDate("кожного понеділка о 9 планірка", 2026, 12, 14, 9, 0)
    }

    func testSettingsExamples() {
        let wd = parse("Будильник по буднях о 6:45")
        XCTAssertEqual(wd.kind, .alarm)
        XCTAssertEqual(wd.repeatRule, .weekdays)
        assertDate("Будильник по буднях о 6:45", 2026, 12, 8, 6, 45)

        let meeting = parse("Зустріч з клієнтом у п'ятницю о 10, нагадай за 30 хвилин")
        XCTAssertEqual(meeting.title, "Зустріч з клієнтом")
        XCTAssertEqual(meeting.reminderMinutesBefore, 30)
        assertDate("Зустріч з клієнтом у п'ятницю о 10, нагадай за 30 хвилин", 2026, 12, 11, 10, 0)

        let wake = parse("Розбуди мене завтра о 6")
        XCTAssertEqual(wake.kind, .alarm)
        XCTAssertEqual(wake.title, "Будильник")
        assertDate("Розбуди мене завтра о 6", 2026, 12, 8, 6, 0)

        let soon = parse("нагадай за годину забрати пральку")
        XCTAssertEqual(soon.title, "Забрати пральку")
        assertDate("нагадай за годину забрати пральку", 2026, 12, 7, 13, 0)
    }

    func testNoDate() {
        let r = parse("купити молоко")
        XCTAssertNil(r.date)
        XCTAssertEqual(r.title, "Купити молоко")
    }
}
