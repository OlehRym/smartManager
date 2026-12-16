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

    func testTimeOnlyPicksNearestSensibleHour() {
        // Зараз 12:00: «о 9» — це сьогодні о 21:00, а не завтра о 9:00.
        assertDate("о 9 полити квіти", 2026, 12, 7, 21, 0)
        assertDate("о 15 полити квіти", 2026, 12, 7, 15, 0)
        assertDate("о 09:00 полити квіти", 2026, 12, 8, 9, 0)
        assertDate("о 9 ранку полити квіти", 2026, 12, 8, 9, 0)
        // 1–6 без уточнення — це день
        assertDate("о 3 подзвонити мамі", 2026, 12, 7, 15, 0)
        assertDate("завтра о 4:30 забрати посилку", 2026, 12, 8, 16, 30)
        // Будильник — як сказано
        assertDate("будильник на 6", 2026, 12, 8, 6, 0)
    }

    func testPeriodWords() {
        assertDate("завтра ввечері погуляти з собакою", 2026, 12, 8, 19, 0)
        assertDate("сьогодні о 3 дня забрати посилку", 2026, 12, 7, 15, 0)
    }

    func testOrdinalHour() {
        assertDate("завтра о третій забрати дитину", 2026, 12, 8, 15, 0)
        assertDate("завтра о третій ночі забрати дитину", 2026, 12, 8, 3, 0)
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

    func testSpokenTimeUkrainian() {
        assertDate("завтра о чотирнадцятій тридцять дзвінок", 2026, 12, 8, 14, 30)
        assertDate("завтра о дев'ятій ранку зарядка", 2026, 12, 8, 9, 0)
        assertDate("завтра о дев’ятнадцятій вечеря", 2026, 12, 8, 19, 0)
        assertDate("завтра о двадцять першій серіал", 2026, 12, 8, 21, 0)
        assertDate("завтра о десятій п'ятнадцять нарада", 2026, 12, 8, 10, 15)
        assertDate("завтра о восьмій нуль п'ять автобус", 2026, 12, 8, 8, 5)
        assertDate("завтра о 9 тридцять зустріч", 2026, 12, 8, 9, 30)
        let r = parse("нагадай завтра о десятій годині купити хліб")
        XCTAssertEqual(r.title, "Купити хліб")
        assertDate("нагадай завтра о десятій годині купити хліб", 2026, 12, 8, 10, 0)
    }

    func testHalfAndQuarterUkrainian() {
        let r = parse("нагадай завтра о пів на третю забрати дитину")
        XCTAssertEqual(r.title, "Забрати дитину")
        assertDate("нагадай завтра о пів на третю забрати дитину", 2026, 12, 8, 14, 30)
        assertDate("завтра пів на дев'яту ранку пробіжка", 2026, 12, 8, 8, 30)
        assertDate("завтра без чверті сім вечеря", 2026, 12, 8, 18, 45)
        assertDate("завтра без п'яти третя дзвінок", 2026, 12, 8, 14, 55)
        assertDate("завтра чверть на дев'яту ранку", 2026, 12, 8, 8, 15)
    }

    func testSpokenTimeRussian() {
        assertDate("напомни завтра в половине девятого утра позвонить", 2026, 12, 8, 8, 30)
        assertDate("завтра в полтретьего встреча", 2026, 12, 8, 14, 30)
        assertDate("завтра без четверти семь ужин", 2026, 12, 8, 18, 45)
        assertDate("завтра в пятнадцать тридцать созвон", 2026, 12, 8, 15, 30)
        assertDate("завтра в десять утра планерка", 2026, 12, 8, 10, 0)
        assertDate("завтра в час дня обед", 2026, 12, 8, 13, 0)
        assertDate("завтра в 15 часов 30 минут созвон", 2026, 12, 8, 15, 30)
        let r = parse("напомни завтра в семь вечера купить хлеб")
        XCTAssertEqual(r.title, "Купить хлеб")
        assertDate("напомни завтра в семь вечера купить хлеб", 2026, 12, 8, 19, 0)
    }

    func testDigitFormatsFromRecognizer() {
        assertDate("завтра о 15 годині 30 хвилин нарада", 2026, 12, 8, 15, 30)
        assertDate("завтра о 10-30 нарада", 2026, 12, 8, 10, 30)
        assertDate("до 18:00 здати звіт", 2026, 12, 7, 18, 0)
    }

    func testNumbersThatAreNotTime() {
        // «в 10 грудня» — це дата, а не 10:00
        assertDate("нагадай в 10 грудня оплатити", 2026, 12, 10, 9, 0)
        let r = parse("купити в два рази більше води")
        XCTAssertNil(r.date)
        assertDate("через двадцять п'ять хвилин вимкнути плиту", 2026, 12, 7, 12, 25)
        assertDate("через півтори години забрати", 2026, 12, 7, 13, 30)
    }
}
