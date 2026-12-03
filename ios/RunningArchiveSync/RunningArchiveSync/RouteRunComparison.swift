import Foundation

enum RouteComparisonMetric: String, CaseIterable, Identifiable {
    case pace = "配速", heartRate = "心率"
    var id: Self { self }
    var unit: String { self == .pace ? "/km" : "bpm" }
    func format(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        return self == .pace ? TrainingFormat.pace(value) : String(format: "%.0f", value)
    }
}

struct RouteComparisonSample: Identifiable {
    let index: Int
    let startKm: Double
    let endKm: Double
    let value: Double
    let segment: Int
    var id: Int { index }
    var kilometer: Double { (startKm + endKm) / 2 }
}

struct RouteComparisonKilometer: Identifiable {
    let index: Int
    let kilometers: Double
    let pace: Double
    let heartRate: Double?
    var id: Int { index }
    var isFull: Bool { kilometers >= 0.999 }
    func value(_ metric: RouteComparisonMetric) -> Double? { metric == .pace ? pace : heartRate }
}

/// A display projection of the same GPS split and time-weighted sample rules used by analysis.
/// It never scales GPS distance to the summary distance or extends samples across missing periods.
struct RouteRunComparisonData {
    let kilometers: Double
    let series: [RouteComparisonMetric: [RouteComparisonSample]]
    let splits: [RouteComparisonKilometer]
    let activeTiming: Bool
    let status: String
    let heartRateSource: String

    init(workout: ExportWorkout) {
        let objective = ExportObjectiveAnalysis(workout: workout)
        activeTiming = objective.pauseTimingKnown
        heartRateSource = objective.series[.heartRate]?.source ?? ""
        let calculated = ExportSplits.calculate(workout.points, start: workout.start, end: workout.end)
        guard !calculated.rows.isEmpty, workout.readIssues["gps"] == nil else {
            kilometers = 0; series = [:]; splits = []
            status = workout.readIssues["gps"] == nil ? calculated.status : "GPS读取不完整，仅比较摘要"
            return
        }
        let ordered = workout.points.filter { $0.timestamp >= workout.start && $0.timestamp <= workout.end }.sorted { $0.timestamp < $1.timestamp }
        var axis: [(meters: Double, seconds: Double)] = []
        var distance = 0.0
        if let first = ordered.first { axis.append((0, first.timestamp.timeIntervalSince(workout.start))) }
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            let meters = GeoPoint(latitude: a.latitude, longitude: a.longitude).meters(to: GeoPoint(latitude: b.latitude, longitude: b.longitude))
            let seconds = b.timestamp.timeIntervalSince(workout.start)
            if b.timestamp == a.timestamp && meters < 1 { continue }
            distance += meters
            axis.append((distance, seconds))
        }
        kilometers = distance / 1000
        guard distance.isFinite, distance > 1 else {
            series = [:]; splits = []; status = "GPS距离不足，仅比较摘要"; return
        }
        func seconds(at meters: Double) -> Double? {
            guard let first = axis.first, let last = axis.last, meters >= first.meters, meters <= last.meters else { return nil }
            if meters == first.meters { return first.seconds }
            if meters == last.meters { return last.seconds }
            var low = 1, high = axis.count - 1
            while low < high {
                let middle = (low + high) / 2
                if axis[middle].meters < meters { low = middle + 1 } else { high = middle }
            }
            let a = axis[low - 1], b = axis[low]
            guard b.meters > a.meters else { return b.seconds }
            return a.seconds + (b.seconds - a.seconds) * (meters - a.meters) / (b.meters - a.meters)
        }
        let heart = workout.readIssues[ExportMetric.heartRate.rawValue] == nil ? objective.series[.heartRate] : nil
        func heartRate(start: Double, end: Double) -> Double? {
            guard let statistic = heart?.statistic(start: start, end: end),
                  (statistic.fraction ?? 0) >= 0.9, let value = statistic.average,
                  value.isFinite, (20...260).contains(value) else { return nil }
            return value
        }
        var values: [RouteComparisonMetric: [RouteComparisonSample]] = [.pace: [], .heartRate: []]
        var segment: [RouteComparisonMetric: Int] = [.pace: 0, .heartRate: 0]
        var lastIndex: [RouteComparisonMetric: Int] = [:]
        for (index, startMeters) in stride(from: 0.0, to: distance, by: 100).enumerated() {
            let endMeters = min(distance, startMeters + 100)
            guard endMeters - startMeters > 1, let start = seconds(at: startMeters), let end = seconds(at: endMeters), end > start else { continue }
            let timer = objective.activeSeconds(start: start, end: end) ?? end - start
            let pace = timer / ((endMeters - startMeters) / 1000)
            let candidates: [(RouteComparisonMetric, Double?)] = [(.pace, pace > 0 && pace.isFinite ? pace : nil), (.heartRate, heartRate(start: start, end: end))]
            for (metric, value) in candidates {
                guard let value else { continue }
                if let last = lastIndex[metric], index != last + 1 { segment[metric, default: 0] += 1 }
                values[metric, default: []].append(RouteComparisonSample(index: index, startKm: startMeters / 1000,
                    endKm: endMeters / 1000, value: value, segment: segment[metric, default: 0]))
                lastIndex[metric] = index
            }
        }
        series = values
        splits = calculated.rows.compactMap { row in
            guard row.km > 0 else { return nil }
            let timer = objective.activeSeconds(start: row.start, end: row.end) ?? row.duration
            return RouteComparisonKilometer(index: row.index, kilometers: row.km, pace: timer / row.km,
                heartRate: heartRate(start: row.start, end: row.end))
        }
        status = objective.pauseTimingKnown ? "GPS距离估算 · 已扣除已知暂停" : "GPS距离估算 · 经过时间配速（含暂停）"
    }

    func samples(_ metric: RouteComparisonMetric, through limit: Double) -> [RouteComparisonSample] {
        (series[metric] ?? []).filter { $0.startKm < limit && $0.endKm <= limit + 0.000001 }
    }
}
