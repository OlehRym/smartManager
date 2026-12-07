import Foundation

/// Результат розбору фрази на кшталт «нагадай завтра о 15:30 подзвонити мамі».
struct ParsedCommand: Equatable {
    var title: String
    var date: Date?
    var hasExplicitTime: Bool
    var kind: TaskKind
    var reminderMinutesBefore: Int?
    var repeatRule: RepeatRule
}

/// Розбирає українські та російські фрази (як надиктовані, так і набрані вручну)
/// у задачу з датою, часом, типом і повторенням. Працює повністю офлайн.
struct CommandParser {
    var now: Date
    var calendar: Calendar
    /// Година за замовчуванням, коли сказано день, але не сказано час.
    var defaultHour: Int = 9

    init(now: Date = Date(), calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    // MARK: - Public

    func parse(_ raw: String) -> ParsedCommand {
        var buf = TextBuffer(raw)
        let kind = detectKind(buf.lower)

        // 1. Повторення
        var repeatRule = RepeatRule.none
        var repeatWeekday: Int?
        if let g = buf.take(#"\#(B)(?:кожн\p{L}*|кажд\p{L}*|щотижня)\s+(?:(?:в|у|во)\s+)?(\#(Self.weekdayAlt))\#(E)"#) {
            repeatRule = .weekly
            repeatWeekday = Self.weekdayNumber(g[1])
        } else if buf.take(#"\#(B)(?:щодня|щоденно|щоранку|щовечора|кожн\p{L}*\s+(?:день|дня|ранку|вечора)|кажд\p{L}*\s+(?:день|утро|вечер)|ежедневно)\#(E)"#) != nil {
            repeatRule = .daily
        } else if buf.take(#"\#(B)(?:по\s+буднях|по\s+будням|(?:в|у)\s+будні|в\s+будни|щобудня)\#(E)"#) != nil {
            repeatRule = .weekdays
        } else if buf.take(#"\#(B)(?:щотижня|кожного\s+тижня|кожен\s+тиждень|каждую\s+неделю|еженедельно)\#(E)"#) != nil {
            repeatRule = .weekly
        }

        // 2. «за 15 хвилин до» — попередження заздалегідь
        var pendingOffset: Int?
        var offsetHasDo = false
        if let g = buf.take(#"\#(B)за\s+(?:(\S+)\s+)?(\#(Self.unitAlt))(\s+до)?\#(E)"#,
                            where: { Self.minutes(amount: $0[1], unit: $0[2]) != nil }) {
            pendingOffset = Self.minutes(amount: g[1], unit: g[2])
            offsetHasDo = !g[3].isEmpty
        }

        // 3. Відносний час: «через 2 години», «через пів години»
        var result: Date?
        var hasTime = false
        if buf.take(#"\#(B)через\s+(?:півгодини|пів\s+години|полчаса|пол\s+часа)\#(E)"#) != nil {
            result = now.addingTimeInterval(30 * 60)
            hasTime = true
        } else if let g = buf.take(#"\#(B)через\s+(?:(\S+)\s+)?(\#(Self.unitAlt))\#(E)"#,
                                   where: { Self.minutes(amount: $0[1], unit: $0[2]) != nil }),
                  let m = Self.minutes(amount: g[1], unit: g[2]) {
            result = now.addingTimeInterval(TimeInterval(m * 60))
            hasTime = m < 24 * 60
        }

        if result == nil {
            let time = parseTime(&buf, kind: kind)
            let day = parseDay(&buf, repeatWeekday: repeatWeekday)

            if time.hour != nil || day != nil {
                let base = day?.date ?? calendar.startOfDay(for: now)
                var hour = time.hour ?? defaultHour
                var minute = time.minute
                hasTime = time.hour != nil

                // «сьогодні» без часу, а 9:00 вже минуло — ставимо через годину.
                if !hasTime, let d = day, d.kind == .relative,
                   calendar.isDate(d.date, inSameDayAs: now),
                   let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base),
                   candidate < now {
                    let inHour = now.addingTimeInterval(3600)
                    hour = calendar.component(.hour, from: inHour)
                    minute = 0
                }

                var date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
                if date <= now {
                    switch day?.kind {
                    case nil:
                        date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
                    case .weekday?:
                        date = calendar.date(byAdding: .day, value: 7, to: date) ?? date
                    case .monthDayNoYear?:
                        date = calendar.date(byAdding: .year, value: 1, to: date) ?? date
                    case .relative?, .fullDate?:
                        break
                    }
                }
                result = date
            }
        }

        var reminderOffset: Int?
        if let offset = pendingOffset {
            if result != nil || offsetHasDo {
                reminderOffset = offset
            } else {
                // «нагадай за годину» без іншого часу = через годину
                result = now.addingTimeInterval(TimeInterval(offset * 60))
                hasTime = true
            }
        }

        let title = cleanTitle(&buf, kind: kind)

        return ParsedCommand(
            title: title,
            date: result,
            hasExplicitTime: hasTime,
            kind: kind,
            reminderMinutesBefore: reminderOffset,
            repeatRule: repeatRule
        )
    }

    // MARK: - Kind

    private func detectKind(_ text: String) -> TaskKind {
        if TextBuffer.matches(text, #"\#(B)(?:будильник\p{L}*|розбуди\p{L}*|разбуди\p{L}*|збуди\p{L}*|підйом|подъ[её]м)\#(E)"#) {
            return .alarm
        }
        if TextBuffer.matches(text, #"\#(B)(?:зустріч\p{L}*|встреч\p{L}*|поді[яюї]|событи\p{L}*|мітинг\p{L}*|митинг\p{L}*|созвон\p{L}*|нарад\p{L}*|совещани\p{L}*|календар\p{L}*)\#(E)"#) {
            return .event
        }
        return .reminder
    }

    // MARK: - Time of day

    private enum Period { case morning, day, evening, night }

    private struct TimeResult {
        var hour: Int?
        var minute: Int = 0
    }

    private func parseTime(_ buf: inout TextBuffer, kind: TaskKind) -> TimeResult {
        var hour: Int?
        var minute = 0
        var period: Period?

        let validHM: ([String]) -> Bool = { g in
            guard let h = Int(g[1]), let m = Int(g[2]) else { return false }
            return (0...24).contains(h) && (0...59).contains(m)
        }

        // «о 15:30», «15:30», «в 7:05 вечора»
        if let g = buf.take(#"\#(B)(?:(?:о|об|в|во|на)\s+)?(\d{1,2}):(\d{2})(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3])
        }
        // «о 10.30», «в 10.30»
        else if let g = buf.take(#"\#(B)(?:о|об|в|во)\s+(\d{1,2})\.(\d{2})(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3])
        }
        // «о 15 30» (як іноді віддає розпізнавання мови)
        else if let g = buf.take(#"\#(B)(?:о|об|в|во|на)\s+(\d{1,2})\s+(\d{2})(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3])
        }
        // «о третій», «о пів на третю» не підтримуємо, лише цілі години словами
        else if let g = buf.take(#"\#(B)(?:о|об)\s+(\#(Self.ordinalHourAlt))(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)"#) {
            hour = Self.ordinalHours[g[1]]
            period = Self.period(g[2])
        }
        // «о 10», «в 7 вечора», «на 7 ранку», «о 10 годині», «в 9 часов»
        else if let g = buf.take(#"\#(B)(о|об|в|во|на)\s+(\d{1,2})(?:\s*(годин\p{L}*|год|час(?:а|ов)?))?(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)"#,
                                 where: { g in
                                     guard let h = Int(g[2]), (0...24).contains(h) else { return false }
                                     let prefix = g[1]
                                     if ["о", "об", "в", "во"].contains(prefix) { return true }
                                     // «на 7» — тільки для будильника або з уточненням
                                     return !g[3].isEmpty || !g[4].isEmpty || kind == .alarm
                                 }) {
            hour = Int(g[2])
            period = Self.period(g[4])
        }

        // Окремі слова: «ввечері», «вранці», «опівдні»...
        if let g = buf.take(#"\#(B)(?:(?:в|у)\s+)?(опівдні|опівдень|полдень|опівночі|опівніч|полночь)\#(E)"#) {
            if hour == nil {
                hour = g[1].hasPrefix("опівдн") || g[1].hasPrefix("опівден") || g[1] == "полдень" ? 12 : 0
                minute = 0
            }
        }
        if let g = buf.take(#"\#(B)(вранці|уранці|зранку|утром|вдень|удень|днем|днём|ввечері|увечері|вечером|ввечеру|вночі|уночі|ночью|(?:з|с)\s+ранку|(?:з|с)\s+утра)\#(E)"#) {
            let p = Self.period(g[1])
            if period == nil { period = p }
            if hour == nil {
                switch p {
                case .morning?: hour = 9
                case .day?: hour = 13
                case .evening?: hour = 19
                case .night?: hour = 23
                case nil: break
                }
                minute = 0
            }
        }

        if var h = hour {
            switch period {
            case .evening?: if h < 12 { h += 12 }
            case .day?: if (1...7).contains(h) { h += 12 }
            case .night?: if h == 12 { h = 0 } else if (9...11).contains(h) { h += 12 }
            case .morning?: if h == 12 { h = 0 }
            case nil: break
            }
            if h == 24 { h = 0 }
            hour = h
        }
        return TimeResult(hour: hour, minute: minute)
    }

    private static func period(_ word: String) -> Period? {
        let w = word.replacingOccurrences(of: " ", with: "")
        if w.isEmpty { return nil }
        if ["ранку", "утра", "вранці", "уранці", "зранку", "утром", "зранку", "сранку", "сутра", "зутра"].contains(w) { return .morning }
        if ["дня", "вдень", "удень", "днем", "днём"].contains(w) { return .day }
        if ["вечора", "вечера", "ввечері", "увечері", "вечером", "ввечеру"].contains(w) { return .evening }
        if ["ночі", "ночи", "вночі", "уночі", "ночью"].contains(w) { return .night }
        return nil
    }

    // MARK: - Day

    private enum DayKind { case relative, weekday, fullDate, monthDayNoYear }
    private struct DayResult { var date: Date; var kind: DayKind }

    private func parseDay(_ buf: inout TextBuffer, repeatWeekday: Int?) -> DayResult? {
        let today = calendar.startOfDay(for: now)
        let prep = #"(?:(?:на|до|у|в|во|к)\s+)?"#

        // «25 грудня», «25-го декабря 2027»
        if let g = buf.take(#"\#(B)\#(prep)(\d{1,2})(?:-?(?:го|е|ого|ое))?\s+(\#(Self.monthAlt))(?:\s+(\d{4})(?:\s*(?:року|роки|года|г\.?|р\.?))?)?\#(E)"#,
                            where: { Int($0[1]).map { (1...31).contains($0) } ?? false }),
           let d = Int(g[1]), let m = Self.monthNumber(g[2]) {
            if let y = Int(g[3]), let date = makeDate(y, m, d) {
                return DayResult(date: date, kind: .fullDate)
            }
            if let date = makeDate(calendar.component(.year, from: now), m, d) {
                return DayResult(date: date, kind: .monthDayNoYear)
            }
        }

        // «25.12», «25/12/2026», «на 01.01.27»
        if let g = buf.take(#"\#(B)\#(prep)(\d{1,2})[./](\d{1,2})(?:[./](\d{2,4}))?\#(E)"#,
                            where: { g in
                                guard let d = Int(g[1]), let m = Int(g[2]) else { return false }
                                return (1...31).contains(d) && (1...12).contains(m)
                            }),
           let d = Int(g[1]), let m = Int(g[2]) {
            if var y = Int(g[3]) {
                if y < 100 { y += 2000 }
                if let date = makeDate(y, m, d) { return DayResult(date: date, kind: .fullDate) }
            } else if let date = makeDate(calendar.component(.year, from: now), m, d) {
                return DayResult(date: date, kind: .monthDayNoYear)
            }
        }

        // «післязавтра», «завтра», «сьогодні»
        if let g = buf.take(#"\#(B)(?:на\s+)?(післязавтра|послезавтра|завтра|сьогодні|сегодня)\#(E)"#) {
            let offset: Int
            switch g[1] {
            case "післязавтра", "послезавтра": offset = 2
            case "завтра": offset = 1
            default: offset = 0
            }
            let date = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return DayResult(date: date, kind: .relative)
        }

        // «у п'ятницю», «наступного понеділка», «в субботу»
        if let g = buf.take(#"\#(B)(?:(?:у|в|во|на|до)\s+)?(?:(?:наступн\p{L}*|следующ\p{L}*|цю|цей|цього|эту|этот)\s+)?(\#(Self.weekdayAlt))\#(E)"#),
           let wd = Self.weekdayNumber(g[1]) {
            return DayResult(date: nextWeekday(wd, from: today), kind: .weekday)
        }

        if let wd = repeatWeekday {
            return DayResult(date: nextWeekday(wd, from: today), kind: .weekday)
        }
        return nil
    }

    private func nextWeekday(_ weekday: Int, from today: Date) -> Date {
        let current = calendar.component(.weekday, from: today)
        let diff = (weekday - current + 7) % 7
        return calendar.date(byAdding: .day, value: diff, to: today) ?? today
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day
        guard let date = calendar.date(from: c),
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }

    // MARK: - Title

    private func cleanTitle(_ buf: inout TextBuffer, kind: TaskKind) -> String {
        // Службові слова будь-де у фразі
        buf.removeAll(#"\#(B)(?:нагадай(?:те)?|нагадати|нагадуй|нагадування|напомни(?:те)?|напомнить|напоминание|напоминалку|будильник\p{L}*|розбуди|разбуди|збуди|мені|мне|будь\s+ласка|пожалуйста|(?:в|у|до)\s+календар(?:ь|і|я)?)\#(E)"#)

        // Службові слова на початку / в кінці
        let leading = #"^[\s,.:;!?\-—]*(?:постав\p{L}*|встанови|установи|створи|создай|додай|добавь|запиши|що|что|щоб|чтобы|треба|надо|потрібно|нужно|про|о|об|на|в|у|и|і|й|та|задачу|задача|нову|новую|нове|новое|мене|меня)(?![\p{L}\d'])"#
        while buf.take(leading) != nil {}
        let trailing = #"(?<![\p{L}\d'])(?:о|об|в|во|на|у|і|и|й|та|до|за|через|о\s+пів|що|что)[\s,.:;!?\-—]*$"#
        while buf.take(trailing) != nil {}

        var title = buf.original
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;!?-—"))
        title = title.replacingOccurrences(of: " ,", with: ",")

        if title.isEmpty {
            return kind == .alarm ? "Будильник" : "Нагадування"
        }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    // MARK: - Dictionaries

    private var B: String { #"(?<![\p{L}\d'])"# }
    private var E: String { #"(?![\p{L}\d'])"# }

    static let unitAlt = #"хвилин[уиі]?|хв|минут[уы]?|мин|годин[уи]?|год|час(?:а|ов)?|день|дні|днів|дня|дней|тиждень|тижні|тижнів|неделю|недели|недель"#

    static let periodAfterNumberAlt = #"ранку|утра|дня|вечора|вечера|ночі|ночи"#

    static let weekdayAlt = #"понеділ(?:ок|ка)|понедельник(?:а)?|вівтор(?:ок|ка)|вторник(?:а)?|серед[уаи]|сред[уаы]|четвер(?:га|г|а)?|п'?ятниц[юяі]|пятниц[уаы]|субб?от[уаиы]|неділ[юяі]|воскресень[ея]"#

    static let monthAlt = #"січня|лютого|березня|квітня|травня|червня|липня|серпня|вересня|жовтня|листопада|грудня|января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря"#

    static let ordinalHourAlt = #"першій|другій|третій|четвертій|п'ятій|пятій|шостій|сьомій|восьмій|дев'ятій|девятій|десятій|одинадцятій|дванадцятій"#

    static let ordinalHours: [String: Int] = [
        "першій": 1, "другій": 2, "третій": 3, "четвертій": 4, "п'ятій": 5, "пятій": 5,
        "шостій": 6, "сьомій": 7, "восьмій": 8, "дев'ятій": 9, "девятій": 9,
        "десятій": 10, "одинадцятій": 11, "дванадцятій": 12,
    ]

    static let numberWords: [String: Double] = [
        "пів": 0.5, "пол": 0.5,
        "один": 1, "одну": 1, "одна": 1, "одного": 1,
        "два": 2, "дві": 2, "две": 2, "пару": 2, "пара": 2,
        "три": 3, "кілька": 3, "несколько": 3,
        "чотири": 4, "четыре": 4,
        "п'ять": 5, "пять": 5,
        "шість": 6, "шесть": 6,
        "сім": 7, "семь": 7,
        "вісім": 8, "восемь": 8,
        "дев'ять": 9, "девять": 9,
        "десять": 10,
        "п'ятнадцять": 15, "пятнадцать": 15,
        "двадцять": 20, "двадцать": 20,
        "тридцять": 30, "тридцать": 30,
        "сорок": 40,
        "п'ятдесят": 50, "пятьдесят": 50,
    ]

    static func minutes(amount: String, unit: String) -> Int? {
        let value: Double
        if amount.isEmpty {
            value = 1
        } else if let n = Double(amount.replacingOccurrences(of: ",", with: ".")) {
            value = n
        } else if let n = numberWords[amount] {
            value = n
        } else {
            return nil
        }
        let perUnit: Double
        if unit.hasPrefix("хв") || unit.hasPrefix("мин") {
            perUnit = 1
        } else if unit.hasPrefix("год") || unit.hasPrefix("час") {
            perUnit = 60
        } else if unit.hasPrefix("д") {
            perUnit = 24 * 60
        } else if unit.hasPrefix("тиж") || unit.hasPrefix("нед") {
            perUnit = 7 * 24 * 60
        } else {
            return nil
        }
        let total = Int((value * perUnit).rounded())
        return total > 0 ? total : nil
    }

    /// Calendar.weekday: 1 — неділя, 2 — понеділок ... 7 — субота.
    static func weekdayNumber(_ word: String) -> Int? {
        let w = word.replacingOccurrences(of: "'", with: "")
        if w.hasPrefix("понед") { return 2 }
        if w.hasPrefix("вівтор") || w.hasPrefix("вторн") { return 3 }
        if w.hasPrefix("серед") || w.hasPrefix("сред") { return 4 }
        if w.hasPrefix("четвер") { return 5 }
        if w.hasPrefix("пятниц") { return 6 }
        if w.hasPrefix("субот") || w.hasPrefix("суббот") { return 7 }
        if w.hasPrefix("неділ") || w.hasPrefix("воскрес") { return 1 }
        return nil
    }

    static func monthNumber(_ word: String) -> Int? {
        let months: [[String]] = [
            ["січня", "января"], ["лютого", "февраля"], ["березня", "марта"],
            ["квітня", "апреля"], ["травня", "мая"], ["червня", "июня"],
            ["липня", "июля"], ["серпня", "августа"], ["вересня", "сентября"],
            ["жовтня", "октября"], ["листопада", "ноября"], ["грудня", "декабря"],
        ]
        return months.firstIndex { $0.contains(word) }.map { $0 + 1 }
    }
}

// MARK: - TextBuffer

/// Тримає рядок у нижньому регістрі (для пошуку) і оригінал (для назви задачі),
/// вирізаючи знайдені фрагменти з обох одночасно.
struct TextBuffer {
    private(set) var lower: String
    private(set) var original: String

    init(_ raw: String) {
        var s = raw
        for ch in ["’", "ʼ", "`", "´", "‘", "′"] {
            s = s.replacingOccurrences(of: ch, with: "'")
        }
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        let l = s.lowercased()
        lower = l
        // Діапазони NSRange мають збігатися в обох рядках.
        original = l.utf16.count == s.utf16.count ? s : l
    }

    /// Знаходить перший збіг, що проходить перевірку `accept`, вирізає його і повертає групи.
    @discardableResult
    mutating func take(_ pattern: String, where accept: ([String]) -> Bool = { _ in true }) -> [String]? {
        guard let re = TextBuffer.regex(pattern) else { return nil }
        let ns = lower as NSString
        for m in re.matches(in: lower, range: NSRange(location: 0, length: ns.length)) where m.range.length > 0 {
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                let r = m.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            if accept(groups) {
                lower = ns.replacingCharacters(in: m.range, with: " ")
                original = (original as NSString).replacingCharacters(in: m.range, with: " ")
                return groups
            }
        }
        return nil
    }

    mutating func removeAll(_ pattern: String) {
        while take(pattern) != nil {}
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        guard let re = regex(pattern) else { return false }
        return re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        if let re = cache[pattern] { return re }
        guard let re = try? NSRegularExpression(pattern: pattern) else {
            assertionFailure("Invalid regex: \(pattern)")
            return nil
        }
        cache[pattern] = re
        return re
    }
}
