import Foundation

/// 法定节假日和调休。没有配置的年份按周一到周五算工作日。
enum WorkCalendar {
    struct Day: Sendable {
        let workday: Bool
        let label: String
        let isHoliday: Bool
    }

    private static let holidays: [(String, String, String)] = [
        ("2026-01-01", "2026-01-03", "元旦"),
        ("2026-02-15", "2026-02-23", "春节"),
        ("2026-04-04", "2026-04-06", "清明节"),
        ("2026-05-01", "2026-05-05", "劳动节"),
        ("2026-06-19", "2026-06-21", "端午节"),
        ("2026-09-25", "2026-09-27", "中秋节"),
        ("2026-10-01", "2026-10-07", "国庆节"),
        // 国办发明电〔2026〕10号
        ("2027-01-01", "2027-01-03", "元旦"),
        ("2027-02-05", "2027-02-13", "春节"),
        ("2027-04-03", "2027-04-05", "清明节"),
        ("2027-05-01", "2027-05-05", "劳动节"),
        ("2027-06-09", "2027-06-09", "端午节"),
        ("2027-09-15", "2027-09-15", "中秋节"),
        ("2027-10-01", "2027-10-07", "国庆节"),
    ]
    private static let makeupWorkdays: Set<String> = ["2026-01-04", "2026-02-14", "2026-02-28", "2026-05-09", "2026-09-20", "2026-10-10",
        "2027-01-31", "2027-02-14", "2027-05-08", "2027-09-26", "2027-10-09"]
    static let configuredYears: Set<Int> = [2026, 2027]

    static func day(_ key: String) -> Day {
        if makeupWorkdays.contains(key) { return Day(workday: true, label: "调休上班", isHoliday: false) }
        if let holiday = holidays.first(where: { key >= $0.0 && key <= $0.1 }) {
            return Day(workday: false, label: "\(holiday.2)假期", isHoliday: true)
        }
        guard let date = Clock.date(fromKey: key) else { return Day(workday: true, label: "工作日", isHoliday: false) }
        let weekday = Clock.calendar.component(.weekday, from: date)
        return weekday == 1 || weekday == 7
            ? Day(workday: false, label: "周末", isHoliday: false)
            : Day(workday: true, label: "工作日", isHoliday: false)
    }

    static func isWorkday(_ key: String) -> Bool { day(key).workday }

    static func canRelease(on date: Date) -> Bool {
        let weekday = Clock.calendar.component(.weekday, from: date)
        return (2...6).contains(weekday) && !day(Clock.dayKey(date)).isHoliday
    }

    static func validateRelease(_ key: String) throws {
        guard let date = Clock.date(fromKey: key), Clock.dayKey(date) == key else {
            throw UserError("上线日期格式不对")
        }
        guard canRelease(on: date) else { throw UserError("周六、周日和节假日不能安排上线") }
    }

    static func suggestedRelease(afterDays days: Int) -> Date {
        var date = Clock.calendar.date(byAdding: .day, value: days, to: Date())!
        while !canRelease(on: date) {
            date = Clock.calendar.date(byAdding: .day, value: 1, to: date)!
        }
        return date
    }

    /// 某月从 fromDay 到月底（含）的工作日数。
    static func workdays(year: Int, month: Int, from fromDay: Int, through lastDay: Int) -> Int {
        guard fromDay <= lastDay else { return 0 }
        return (fromDay...lastDay).filter { isWorkday(String(format: "%04d-%02d-%02d", year, month, $0)) }.count
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        let date = Clock.calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        return Clock.calendar.range(of: .day, in: .month, for: date)!.count
    }
}
