import Foundation

struct YearHeatmapRecord {
    let id: String
    let date: Date
    let kilometers: Double
}

enum YearHeatmapMetric: String, CaseIterable, Identifiable {
    case distance = "跑量", count = "次数"
    var id: Self { self }
}

struct YearHeatmapDay: Identifiable {
    let date: Date
    let activityIDs: [String]
    let kilometers: Double
    var id: Date { date }
    var count: Int { activityIDs.count }
    func value(_ metric: YearHeatmapMetric) -> Double { metric == .distance ? kilometers : Double(count) }
}

struct YearHeatmapMonth: Identifiable {
    let number: Int
    let start: Date
    let leadingDays: Int
    let days: [YearHeatmapDay]
    var id: Int { number }
    var kilometers: Double { days.reduce(0) { $0 + $1.kilometers } }
    var count: Int { days.reduce(0) { $0 + $1.count } }
    var activeDays: Int { days.filter { $0.count > 0 }.count }
}

/// Summary-only projection. A workout belongs to its local start day, including DST transitions.
struct TrainingYearHeatmap {
    let year: Int
    let calendar: Calendar
    let months: [YearHeatmapMonth]
    private let maximumDistance: Double
    private let maximumCount: Int
    var days: [YearHeatmapDay] { months.flatMap(\.days) }
    var count: Int { months.reduce(0) { $0 + $1.count } }
    var kilometers: Double { months.reduce(0) { $0 + $1.kilometers } }
    var activeDays: Int { months.reduce(0) { $0 + $1.activeDays } }

    init(year: Int, records: [YearHeatmapRecord], now: Date = .now, calendar: Calendar = .current) {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        civil.firstWeekday = 2
        civil.minimumDaysInFirstWeek = 4
        let boundedYear = min(9998, max(1, year))
        self.calendar = civil
        self.year = boundedYear
        let valid = records.filter { $0.date.timeIntervalSince1970.isFinite && $0.date <= now && civil.component(.year, from: $0.date) == boundedYear }
        let grouped = Dictionary(grouping: valid, by: { civil.startOfDay(for: $0.date) })
        let builtMonths: [YearHeatmapMonth] = (1...12).compactMap { month in
            guard let start = civil.date(from: DateComponents(year: boundedYear, month: month, day: 1)),
                  let range = civil.range(of: .day, in: .month, for: start) else { return nil }
            let days = range.compactMap { number -> YearHeatmapDay? in
                guard let date = civil.date(byAdding: .day, value: number - 1, to: start) else { return nil }
                let entries = (grouped[date] ?? []).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
                let distance = entries.reduce(0.0) { $0 + ($1.kilometers.isFinite && $1.kilometers > 0 ? $1.kilometers : 0) }
                return YearHeatmapDay(date: date, activityIDs: entries.map(\.id), kilometers: distance.isFinite ? distance : 0)
            }
            return YearHeatmapMonth(number: month, start: start, leadingDays: (civil.component(.weekday, from: start) + 5) % 7, days: days)
        }
        months = builtMonths
        maximumDistance = builtMonths.flatMap(\.days).map(\.kilometers).max() ?? 0
        maximumCount = builtMonths.flatMap(\.days).map(\.count).max() ?? 0
    }

    func level(for day: YearHeatmapDay, metric: YearHeatmapMetric) -> Int {
        guard day.count > 0 else { return 0 }
        let maximum = metric == .distance ? maximumDistance : Double(maximumCount)
        guard maximum > 0 else { return 1 }
        return min(4, max(1, Int(ceil(day.value(metric) / maximum * 4))))
    }
}

/// Local list filters only; they never change record inclusion, source data, or analysis caches.
struct ActivityRecordFilter: Equatable {
    var startDate: Date?
    var endDate: Date?
    var minimumKilometers: Double?
    var maximumKilometers: Double?
    var minimumMinutes: Double?
    var maximumMinutes: Double?

    var isActive: Bool {
        startDate != nil || endDate != nil || minimumKilometers != nil || maximumKilometers != nil || minimumMinutes != nil || maximumMinutes != nil
    }

    func validationError(calendar: Calendar = .current) -> String? {
        let numbers = [minimumKilometers, maximumKilometers, minimumMinutes, maximumMinutes].compactMap { $0 }
        if numbers.contains(where: { !$0.isFinite || $0 < 0 }) { return "距离和用时请输入不小于0的有效数字。" }
        if let minimumKilometers, let maximumKilometers, minimumKilometers > maximumKilometers { return "最短距离不能大于最长距离。" }
        if let minimumMinutes, let maximumMinutes, minimumMinutes > maximumMinutes { return "最短用时不能大于最长用时。" }
        if let startDate, !startDate.timeIntervalSince1970.isFinite { return "开始日期无效。" }
        if let endDate, !endDate.timeIntervalSince1970.isFinite { return "结束日期无效。" }
        if let startDate, let endDate, calendar.startOfDay(for: startDate) > calendar.startOfDay(for: endDate) { return "开始日期不能晚于结束日期。" }
        return nil
    }

    func matches(_ activity: ArchiveActivity, year: Int? = nil, calendar: Calendar = .current) -> Bool {
        guard validationError(calendar: calendar) == nil else { return false }
        if let year, calendar.component(.year, from: activity.date) != year { return false }
        if let startDate, activity.date < calendar.startOfDay(for: startDate) { return false }
        if let endDate {
            guard let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDate)), activity.date < exclusiveEnd else { return false }
        }
        if minimumKilometers != nil || maximumKilometers != nil {
            guard activity.distanceKm.isFinite, activity.distanceKm >= 0 else { return false }
            if let minimumKilometers, activity.distanceKm < minimumKilometers { return false }
            if let maximumKilometers, activity.distanceKm > maximumKilometers { return false }
        }
        if minimumMinutes != nil || maximumMinutes != nil {
            guard let seconds = Self.durationSeconds(activity.duration) else { return false }
            let minutes = seconds / 60
            if let minimumMinutes, minutes < minimumMinutes { return false }
            if let maximumMinutes, minutes > maximumMinutes { return false }
        }
        return true
    }

    static func number(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func durationSeconds(_ raw: String) -> Double? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let last = Double(parts[parts.count - 1]), last < 60 else { return nil }
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        if values.count == 3 && values[1] >= 60 { return nil }
        let seconds = values.reduce(0) { $0 * 60 + $1 }
        return seconds.isFinite ? seconds : nil
    }
}

struct ActivityRecordMonth: Identifiable {
    let key: Int
    let activities: [ArchiveActivity]
    let kilometers: Double
    var id: Int { key }
}

struct ActivityRecordListing {
    let months: [ActivityRecordMonth]
    let count: Int

    init(activities: [ArchiveActivity], filter: ActivityRecordFilter, year: Int?, calendar: Calendar = .current) {
        let matched = activities.filter { filter.matches($0, year: year, calendar: calendar) }
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        count = matched.count
        let groups = Dictionary(grouping: matched) { calendar.component(.year, from: $0.date) * 100 + calendar.component(.month, from: $0.date) }
        months = groups.keys.sorted(by: >).map { key in
            let records = groups[key] ?? []
            return ActivityRecordMonth(key: key, activities: records,
                kilometers: records.reduce(0) { $0 + ($1.distanceKm.isFinite && $1.distanceKm > 0 ? $1.distanceKm : 0) })
        }
    }
}
