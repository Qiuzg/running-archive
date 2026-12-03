import Foundation

/// Presentation choices only; source summaries and analysis calculations are unchanged.
enum RunShareMetric: String, CaseIterable, Identifiable, Codable {
    case pace, duration, averageHeartRate, maximumHeartRate, cadence, power, elevation
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pace: "平均配速"
        case .duration: "运动用时"
        case .averageHeartRate: "平均心率"
        case .maximumHeartRate: "最高心率"
        case .cadence: "平均步频"
        case .power: "平均功率"
        case .elevation: "累计爬升"
        }
    }
    var unit: String {
        switch self {
        case .pace: "/km"
        case .duration: ""
        case .averageHeartRate, .maximumHeartRate: "bpm"
        case .cadence: "步/分"
        case .power: "W"
        case .elevation: "m"
        }
    }
}

struct RunShareMetricValue: Identifiable, Equatable {
    let metric: RunShareMetric
    let value: String
    var id: String { metric.id }
}

enum RunShareContent {
    static let maximumCount = 6 // Plus the fixed large distance, at most two metric rows.
    static func minimumCount(available: [RunShareMetric]) -> Int { min(2, available.count) }
    static func defaults(available: [RunShareMetric]) -> Set<RunShareMetric> {
        let choices = Set(available)
        var result: Set<RunShareMetric> = []
        for metric in [RunShareMetric.pace, .duration] where choices.contains(metric) { result.insert(metric) }
        if let extra = [RunShareMetric.averageHeartRate, .cadence, .power, .elevation, .maximumHeartRate]
            .first(where: choices.contains) { result.insert(extra) }
        return normalized(result, available: available)
    }
    static func normalized(_ requested: Set<RunShareMetric>, available: [RunShareMetric]) -> Set<RunShareMetric> {
        let available = RunShareMetric.allCases.filter(Set(available).contains)
        var result = Array(available.filter(requested.contains).prefix(maximumCount))
        for metric in available where result.count < minimumCount(available: available) && !result.contains(metric) {
            result.append(metric)
        }
        return Set(result)
    }
    static func values(pace: String, duration: String, averageHeartRate: Int?, maximumHeartRate: Int?,
                       cadence: Double?, power: Double?, elevation: Double?) -> [RunShareMetricValue] {
        var result: [RunShareMetricValue] = []
        if timingValue(pace) { result.append(.init(metric: .pace, value: pace)) }
        if timingValue(duration) { result.append(.init(metric: .duration, value: duration)) }
        if let value = averageHeartRate, value > 0 { result.append(.init(metric: .averageHeartRate, value: String(value))) }
        if let value = maximumHeartRate, value > 0 { result.append(.init(metric: .maximumHeartRate, value: String(value))) }
        for (metric, value) in [(RunShareMetric.cadence, cadence), (.power, power), (.elevation, elevation)] {
            if let value, value.isFinite, value > 0, value < 1_000_000 {
                result.append(.init(metric: metric, value: String(format: "%.0f", value)))
            }
        }
        return result
    }
    private static func timingValue(_ text: String) -> Bool {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil && $0!.isFinite && $0! >= 0 }),
              parts.dropFirst().allSatisfy({ $0! < 60 }) else { return false }
        let seconds = parts.reduce(0) { $0 * 60 + $1! }
        return seconds.isFinite && seconds > 0
    }
    static func metricRows(count: Int) -> Int { max(1, (min(maximumCount, max(0, count)) + 2) / 3) }
}

struct PeriodShareContent: Hashable, Codable {
    var summary = true
    var trend = true
    var metrics = true
    var details = false
    static let standard = Self()
    var enabledCount: Int { [summary, trend, metrics, details].filter { $0 }.count }
    func canDisable(_ value: Bool) -> Bool { !value || enabledCount > 1 }
}
