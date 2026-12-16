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
        if let g = buf.take(#"\#(B)за\s+(?:(\#(Self.amountAlt))\s+)?(\#(Self.unitAlt))(\s+до)?\#(E)"#,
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
        } else if let g = buf.take(#"\#(B)через\s+(?:(\#(Self.amountAlt))\s+)?(\#(Self.unitAlt))\#(E)"#,
                                   where: { Self.minutes(amount: $0[1], unit: $0[2]) != nil }),
                  let m = Self.minutes(amount: g[1], unit: g[2]) {
            result = now.addingTimeInterval(TimeInterval(m * 60))
            hasTime = m < 24 * 60
        }

        if result == nil {
            normalizeSpokenTime(&buf, kind: kind)
            let time = parseTime(&buf, kind: kind)
            let day = parseDay(&buf, repeatWeekday: repeatWeekday)

            if time.hour != nil || day != nil {
                let base = day?.date ?? calendar.startOfDay(for: now)
                var hour = time.hour ?? defaultHour
                var minute = time.minute
                hasTime = time.hour != nil

                // «о 3», «о дев'ятій» без «ранку/вечора»: обираємо розумніше з двох варіантів.
                if time.ambiguous, kind != .alarm, (1...11).contains(hour) {
                    if hour <= 6 {
                        // Нагадування на 1–6 ночі майже ніхто не ставить — це день.
                        hour += 12
                    } else if day == nil || (day?.kind == .relative && calendar.isDate(base, inSameDayAs: now)),
                              let am = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base),
                              let pm = calendar.date(bySettingHour: hour + 12, minute: minute, second: 0, of: base),
                              am <= now, pm > now {
                        // Опівдні «о 9» означає сьогодні о 21:00, а не завтра о 9:00.
                        hour += 12
                    }
                }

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
        /// Година 1–11 без «ранку/вечора» і без нуля попереду («09:00» — не двозначно).
        var ambiguous = false
    }

    private func parseTime(_ buf: inout TextBuffer, kind: TaskKind) -> TimeResult {
        var hour: Int?
        var minute = 0
        var period: Period?
        var leadingZero = false

        let validHM: ([String]) -> Bool = { g in
            guard let h = Int(g[1]), let m = Int(g[2]) else { return false }
            return (0...24).contains(h) && (0...59).contains(m)
        }
        let at = #"(?:(?:о|об|в|во|на|к|до)\s+)"#
        // Після числа не має йти місяць, одиниця чи «раз»: «в 10 грудня», «на 2 дні».
        let notQuantity = #"(?!\s*(?:-?(?:го|е|ого)\b|[./]\d|\#(Self.monthAlt)|\#(Self.unitAlt)|раз\p{L}*|числ\p{L}*|рок\p{L}*|лет|штук\p{L}*|шт)(?![\p{L}\d']))"#
        let P = Self.periodAfterNumberAlt

        // «о 15:30», «15:30», «в 7:05 вечора»
        if let g = buf.take(#"\#(B)\#(at)?(\d{1,2}):(\d{2})(?:\s+(\#(P)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3]); leadingZero = g[1].hasPrefix("0")
        }
        // «о 15 годині 30 хвилин», «в 9 часов 15 минут», «15 год 30 хв»
        else if let g = buf.take(#"\#(B)\#(at)?(\d{1,2})\s*(?:годин\p{L}*|год|час(?:а|ов)?)\s*(\d{1,2})(?:\s*(?:хвилин\p{L}*|хв|минут\p{L}*|мин))?(?:\s+(\#(P)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3]); leadingZero = g[1].hasPrefix("0")
        }
        // «о 10.30», «в 10-30»
        else if let g = buf.take(#"\#(B)\#(at)(\d{1,2})[.\-](\d{2})(?:\s+(\#(P)))?\#(E)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3]); leadingZero = g[1].hasPrefix("0")
        }
        // «о 15 30» (як іноді віддає розпізнавання мови)
        else if let g = buf.take(#"\#(B)\#(at)(\d{1,2})\s+(\d{2})(?:\s+(\#(P)))?\#(E)\#(notQuantity)"#, where: validHM) {
            hour = Int(g[1]); minute = Int(g[2]) ?? 0
            period = Self.period(g[3]); leadingZero = g[1].hasPrefix("0")
        }
        // «о 10», «в 7 вечора», «на 7 ранку», «о 10 годині», «в 9 часов»
        else if let g = buf.take(#"\#(B)(о|об|в|во|на|к|до)\s+(\d{1,2})(?:\s*(годин\p{L}*|год|час(?:а|ов)?))?(?:\s+(\#(P)))?\#(E)\#(notQuantity)"#,
                                 where: { g in
                                     guard let h = Int(g[2]), (0...24).contains(h) else { return false }
                                     let prefix = g[1]
                                     if ["о", "об", "в", "во", "к"].contains(prefix) { return true }
                                     // «на 7», «до 5» — тільки для будильника або з уточненням
                                     return !g[3].isEmpty || !g[4].isEmpty || (kind == .alarm && prefix == "на")
                                 }) {
            hour = Int(g[2])
            period = Self.period(g[4]); leadingZero = g[2].hasPrefix("0")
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
        let ambiguous = period == nil && !leadingZero && hour.map { (1...11).contains($0) } == true
        return TimeResult(hour: hour, minute: minute, ambiguous: ambiguous)
    }

    // MARK: - Spoken time → digits

    /// Перетворює час, сказаний словами, на цифри, які далі розбирає `parseTime`:
    /// «о пів на третю» → «о 2:30», «без чверті сім» → «о 6:45», «в половине девятого» → «о 8:30»,
    /// «о чотирнадцятій тридцять» → «о 14:30», «в пятнадцать ноль пять» → «о 15:05».
    private func normalizeSpokenTime(_ buf: inout TextBuffer, kind: TaskKind) {
        let at = #"(?:(?:о|об|в|во|на|к|до)\s+)?"#
        let clock: (Int, Int) -> String = { h, m in
            let hh = h == 0 ? 12 : h
            return " о \(hh):" + String(format: "%02d", m) + " "
        }
        let value: (String) -> Int? = { Self.spokenNumber($0) ?? Int($0) }

        // «(о) пів на третю», «пів на 3»
        buf.replaceAll(#"\#(B)\#(at)пів\s*на\s+(\#(Self.ukAccusativeAlt)|\d{1,2})\#(E)"#) { g in
            guard let h = value(g[1]), (1...12).contains(h) else { return nil }
            return clock(h - 1, 30)
        }
        // «в половине третьего», «полтретьего»
        buf.replaceAll(#"\#(B)(?:(?:в|во)\s+)?(?:половин[еуы]\s+|пол\s*)(\#(Self.ruGenitiveAlt))\#(E)"#) { g in
            guard let h = value(g[1]) else { return nil }
            return clock(h - 1, 30)
        }
        // «чверть на третю», «четверть третьего», «три четверти третьего»
        buf.replaceAll(#"\#(B)\#(at)(три\s+)?(?:чверть\s+на\s+(\#(Self.ukAccusativeAlt)|\d{1,2})|четверти?\s+(\#(Self.ruGenitiveAlt)))\#(E)"#) { g in
            guard let h = value(g[2].isEmpty ? g[3] : g[2]), (1...12).contains(h) else { return nil }
            return clock(h - 1, g[1].isEmpty ? 15 : 45)
        }
        // «без чверті сім», «без п'яти третя», «без 10 9», «без четверти час»
        buf.replaceAll(#"\#(B)\#(at)без\s+(\#(Self.minuteGenitiveAlt)|\d{1,2})(?:\s+(?:хвилин\p{L}*|хв|минут\p{L}*|мин))?\s+(\#(Self.hourWordAlt)|час|\d{1,2})\#(E)"#) { g in
            guard let n = Self.minuteGenitive(g[1]) ?? Int(g[1]), (1...30).contains(n) else { return nil }
            let h = g[2] == "час" ? 1 : value(g[2])
            guard let h, (1...24).contains(h) else { return nil }
            return clock(h - 1, 60 - n)
        }
        // «в час дня», «в час ночи»
        buf.replaceAll(#"\#(B)(?:в|во)\s+час\s+(дня|ночи)\#(E)"#) { g in " о 1 \(g[1]) " }

        // «о дев'ятій», «о чотирнадцятій тридцять», «в десять пятнадцать вечера», «о 9 тридцять»
        let units = #"(?:годин\p{L}*|год|час(?:а|ов)?)"#
        let minuteUnits = #"(?:хвилин\p{L}*|хв|минут\p{L}*|мин)"#
        buf.replaceAll(#"\#(B)(о|об|в|во|на|к|до)\s+(\#(Self.hourWordAlt)|\d{1,2})(?:\s+(\#(units)))?(?:\s+((?:нуль|ноль)\s+\#(Self.digitWordAlt)|\#(Self.numberPhraseAlt))(?:\s+\#(minuteUnits))?)?(?:\s+(\#(Self.periodAfterNumberAlt)))?\#(E)(?!\s+(?:\#(Self.unitAlt)|раз\p{L}*|рок\p{L}*|лет|штук\p{L}*)(?![\p{L}\d']))"#) { g in
            let isWord = Int(g[2]) == nil
            guard isWord || !g[4].isEmpty else { return nil }    // «о 9» без слів — і так розбереться
            guard let h = value(g[2]), (0...24).contains(h) else { return nil }
            let m = g[4].isEmpty ? nil : Self.spokenNumber(g[4])
            if !g[4].isEmpty { guard let m, (0...59).contains(m) else { return nil } }
            if ["на", "до"].contains(g[1]), g[3].isEmpty, g[5].isEmpty, kind != .alarm || g[1] == "до" { return nil }
            var out = " о \(h)"
            if let m { out += ":" + String(format: "%02d", m) }
            if !g[5].isEmpty { out += " " + g[5] }
            return out + " "
        }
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
        buf.removeAll(#"\#(B)(?:нагадай(?:те)?|нагадати|нагадуй|нагадування|напомни(?:те)?|напомнить|напоминание|напоминалку|будильник\p{L}*|розбуди|разбуди|збуди|мені|мне|рівно|ровно|будь\s+ласка|пожалуйста|(?:в|у|до)\s+календар(?:ь|і|я)?)\#(E)"#)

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

    static let numberWords: [String: Double] = [
        "пів": 0.5, "пол": 0.5, "півтори": 1.5, "полтора": 1.5, "півтора": 1.5,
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
        } else if let n = numberWords[amount] ?? numberWords[amount.replacingOccurrences(of: "'", with: "")] {
            value = n
        } else if let n = spokenNumber(amount) {
            value = Double(n)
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

    // MARK: Числа словами

    /// Кількісні числівники 0–19 (укр. і рос.). Ключі без апострофа.
    static let smallNumbers: [String: Int] = [
        "нуль": 0, "ноль": 0,
        "один": 1, "одна": 1, "одну": 1, "два": 2, "дві": 2, "две": 2, "три": 3,
        "чотири": 4, "четыре": 4, "пять": 5, "шість": 6, "шесть": 6, "сім": 7, "семь": 7,
        "вісім": 8, "восемь": 8, "девять": 9, "десять": 10,
        "одинадцять": 11, "одиннадцать": 11, "дванадцять": 12, "двенадцать": 12,
        "тринадцять": 13, "тринадцать": 13, "чотирнадцять": 14, "четырнадцать": 14,
        "пятнадцять": 15, "пятнадцать": 15, "шістнадцять": 16, "шестнадцать": 16,
        "сімнадцять": 17, "семнадцать": 17, "вісімнадцять": 18, "восемнадцать": 18,
        "девятнадцять": 19, "девятнадцать": 19,
    ]
    static let tensNumbers: [String: Int] = [
        "двадцять": 20, "двадцать": 20, "тридцять": 30, "тридцать": 30,
        "сорок": 40, "пятдесят": 50, "пятьдесят": 50,
    ]
    /// Година в місцевому відмінку: «о третій», «о двадцять першій».
    static let ukLocativeHours: [String: Int] = [
        "нульовій": 0, "першій": 1, "другій": 2, "третій": 3, "четвертій": 4, "пятій": 5,
        "шостій": 6, "сьомій": 7, "восьмій": 8, "девятій": 9, "десятій": 10,
        "одинадцятій": 11, "дванадцятій": 12, "тринадцятій": 13, "чотирнадцятій": 14,
        "пятнадцятій": 15, "шістнадцятій": 16, "сімнадцятій": 17, "вісімнадцятій": 18,
        "девятнадцятій": 19, "двадцятій": 20,
    ]
    /// «без чверті третя», «перша».
    static let ukNominativeHours: [String: Int] = [
        "перша": 1, "друга": 2, "третя": 3, "четверта": 4, "пята": 5, "шоста": 6,
        "сьома": 7, "восьма": 8, "девята": 9, "десята": 10, "одинадцята": 11, "дванадцята": 12,
    ]
    /// «пів на третю».
    static let ukAccusativeHours: [String: Int] = [
        "першу": 1, "другу": 2, "третю": 3, "четверту": 4, "пяту": 5, "шосту": 6,
        "сьому": 7, "восьму": 8, "девяту": 9, "десяту": 10, "одинадцяту": 11, "дванадцяту": 12,
    ]
    /// «в половине третьего».
    static let ruGenitiveHours: [String: Int] = [
        "первого": 1, "второго": 2, "третьего": 3, "четвертого": 4, "четвёртого": 4,
        "пятого": 5, "шестого": 6, "седьмого": 7, "восьмого": 8, "девятого": 9,
        "десятого": 10, "одиннадцатого": 11, "двенадцатого": 12,
    ]
    /// «без п'яти», «без четверти».
    static let minuteGenitives: [String: Int] = [
        "пяти": 5, "десяти": 10, "пятнадцяти": 15, "пятнадцати": 15,
        "двадцяти": 20, "двадцати": 20, "чверті": 15, "четверти": 15,
        "двадцяти пяти": 25, "двадцати пяти": 25,
    ]

    /// Регулярний вираз-альтернатива зі слів словника (ключі без апострофа).
    /// Апостроф необов'язковий: «пять» ловить і «п'ять», «девятій» — і «дев'ятій».
    private static func alternation(_ words: some Sequence<String>) -> String {
        let alts = Set(words).sorted { $0.count > $1.count }
            .map { $0.replacingOccurrences(of: "([бпвмфр])([яюєї])", with: "$1'?$2", options: .regularExpression) }
        return "(?:" + alts.joined(separator: "|") + ")"
    }

    private static func key(_ s: String) -> String {
        s.replacingOccurrences(of: "'", with: "")
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static let digitWordAlt = alternation(smallNumbers.filter { (1...9).contains($0.value) }.map(\.key))
    /// 0–59 словами: «п'ятнадцять», «двадцять п'ять», «сорок».
    static let numberPhraseAlt = "(?:(?:\(alternation(tensNumbers.keys))(?:\\s+(?:\(digitWordAlt)))?)|\(alternation(smallNumbers.keys)))"
    /// Година словами: «третій», «двадцять першій», «десять», «двадцать три».
    static let hourWordAlt = "(?:(?:двадцять|двадцать)\\s+(?:першій|другій|третій|четвертій)|\(alternation(ukLocativeHours.keys))|\(alternation(ukNominativeHours.keys))|(?:\(alternation(tensNumbers.keys))(?:\\s+(?:\(digitWordAlt)))?)|\(alternation(smallNumbers.filter { $0.value > 0 && !["одна", "одну", "дві", "две"].contains($0.key) }.map(\.key))))"
    static let ukAccusativeAlt = alternation(ukAccusativeHours.keys)
    static let ruGenitiveAlt = alternation(ruGenitiveHours.keys)
    static let minuteGenitiveAlt = "(?:(?:двадцяти|двадцати)\\s+п'?яти|\(alternation(minuteGenitives.keys.filter { !$0.contains(" ") })))"
    /// Кількість для «через …», «за …»: одне слово або «двадцять п'ять».
    static let amountAlt = "(?:\(numberPhraseAlt)|\\S+)"

    /// «двадцять п'ять» → 25, «третій» → 3, «двадцять першій» → 21, «нуль п'ять» → 5.
    static func spokenNumber(_ raw: String) -> Int? {
        let s = key(raw)
        for dict in [smallNumbers, tensNumbers, ukLocativeHours, ukNominativeHours, ukAccusativeHours, ruGenitiveHours] {
            if let v = dict[s] { return v }
        }
        let parts = s.split(separator: " ").map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0] == "нуль" || parts[0] == "ноль", let u = smallNumbers[parts[1]], u < 10 { return u }
        guard let t = tensNumbers[parts[0]] else { return nil }
        let ordinalUnits = ["першій": 1, "другій": 2, "третій": 3, "четвертій": 4]
        if let u = smallNumbers[parts[1]] ?? ordinalUnits[parts[1]], (1...9).contains(u) { return t + u }
        return nil
    }

    static func minuteGenitive(_ raw: String) -> Int? { minuteGenitives[key(raw)] }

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

    /// Замінює перший збіг, для якого `make` повернув рядок, на цей рядок (в обох копіях).
    @discardableResult
    mutating func replace(_ pattern: String, with make: ([String]) -> String?) -> Bool {
        guard let re = TextBuffer.regex(pattern) else { return false }
        let ns = lower as NSString
        for m in re.matches(in: lower, range: NSRange(location: 0, length: ns.length)) where m.range.length > 0 {
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                let r = m.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            if let replacement = make(groups)?.lowercased() {
                lower = ns.replacingCharacters(in: m.range, with: replacement)
                original = (original as NSString).replacingCharacters(in: m.range, with: replacement)
                return true
            }
        }
        return false
    }

    mutating func replaceAll(_ pattern: String, with make: ([String]) -> String?) {
        var guardCount = 0
        while guardCount < 8, replace(pattern, with: make) { guardCount += 1 }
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
