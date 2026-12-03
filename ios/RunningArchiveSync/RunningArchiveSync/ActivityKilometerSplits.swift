import Foundation

struct ActivityKilometerInterval: Codable, Equatable, Identifiable {
    let index: Int
    let startElapsedSeconds: Double
    let endElapsedSeconds: Double
    let distanceKm: Double
    var id: Int { index }
    var range: ClosedRange<Double>? {
        guard startElapsedSeconds.isFinite, endElapsedSeconds.isFinite,
              startElapsedSeconds >= 0, endElapsedSeconds > startElapsedSeconds else { return nil }
        return startElapsedSeconds...endElapsedSeconds
    }
}

/// Detail-page splits are independent of the training and export calculation rules.
struct ActivityKilometerSplits: Codable {
    static let currentVersion = 4
    static let distanceMetric = "walking_running_distance"

    enum Source: String, Codable {
        case gps, nativeLaps, distanceSamples, runningSpeed, unavailable
    }

    let version: Int
    let rows: [AnalysisSplit]
    let source: Source
    var sourceIdentity: String? = nil
    var sourceLabel: String? = nil
    var intervals: [ActivityKilometerInterval]? = nil
    var recoveredGPSGapCount: Int? = nil
    var isPartial: Bool? = nil
    var unavailableReason: String? = nil

    var isCurrent: Bool {
        guard version == Self.currentVersion, let intervals, intervals.count == rows.count else { return false }
        if isPartial == true, source != .gps || rows.isEmpty || rows.contains(where: { abs($0.kilometers - 1) > 0.000001 }) { return false }
        return zip(rows, intervals).allSatisfy { row, interval in
            interval.range != nil && row.index == interval.index && interval.index > 0 && interval.distanceKm.isFinite
                && interval.distanceKm > 0 && abs(row.kilometers - interval.distanceKm) < 0.000001
                && abs(row.elapsedSeconds - (interval.endElapsedSeconds - interval.startElapsedSeconds)) < 0.000001
        }
    }

    init(workout: ExportWorkout, analysis suppliedAnalysis: ExportObjectiveAnalysis? = nil) {
        version = Self.currentVersion
        let analysis = suppliedAnalysis ?? ExportObjectiveAnalysis(workout: workout)
        let gps = ExportSplits.calculate(workout.points, start: workout.start, end: workout.end)
        let recovery = gps.rows.isEmpty ? Self.detailGPS(workout: workout, analysis: analysis) : nil
        recoveredGPSGapCount = 0
        isPartial = false
        if !gps.rows.isEmpty {
            rows = Self.present(gps.rows, analysis: analysis)
            intervals = Self.intervals(gps.rows)
            source = .gps
        } else if let laps = Self.nativeLaps(workout: workout, analysis: analysis) {
            rows = Self.present(laps, analysis: analysis)
            intervals = Self.intervals(laps)
            source = .nativeLaps
            sourceIdentity = workout.sourceBundle.isEmpty ? nil : workout.sourceBundle
            sourceLabel = workout.source.isEmpty ? nil : workout.source
        } else if let distance = Self.distanceSplits(workout: workout, analysis: analysis) {
            rows = Self.present(distance.rows, analysis: analysis)
            intervals = Self.intervals(distance.rows)
            source = .distanceSamples
            sourceIdentity = distance.identity
            sourceLabel = distance.label
        } else if let integrated = Self.integratedSplits(workout: workout, analysis: analysis) {
            rows = Self.present(integrated, analysis: analysis)
            intervals = Self.intervals(integrated)
            source = .runningSpeed
            sourceIdentity = analysis.series[.speed]?.sourceIdentity
            sourceLabel = analysis.series[.speed]?.source
        } else if let recovery, !recovery.partial, !recovery.rows.isEmpty {
            rows = Self.present(recovery.rows, analysis: analysis)
            intervals = Self.intervals(recovery.rows)
            source = .gps
            recoveredGPSGapCount = recovery.gaps
        } else if let recovery, recovery.partial, !recovery.rows.isEmpty {
            rows = Self.present(recovery.rows, analysis: analysis)
            intervals = Self.intervals(recovery.rows)
            source = .gps
            recoveredGPSGapCount = recovery.gaps
            isPartial = true
            unavailableReason = recovery.reason
        } else {
            rows = []
            intervals = []
            source = .unavailable
            unavailableReason = recovery?.reason ?? "缺少可核对的逐段距离数据。"
        }
    }

    private static func intervals(_ splits: [ExportKilometerSplit]) -> [ActivityKilometerInterval] {
        splits.map { ActivityKilometerInterval(index: $0.index, startElapsedSeconds: $0.start,
            endElapsedSeconds: $0.end, distanceKm: $0.km) }
    }

    private struct GPSRecovery {
        let rows: [ExportKilometerSplit]
        let gaps: Int
        let partial: Bool
        let reason: String?
    }

    /// A detail-only estimate. Export/training GPS rules remain deliberately unchanged.
    private static func detailGPS(workout: ExportWorkout, analysis: ExportObjectiveAnalysis) -> GPSRecovery? {
        let points = workout.points.filter { $0.timestamp >= workout.start && $0.timestamp <= workout.end }
            .sorted { $0.timestamp < $1.timestamp }
        guard points.count > 1, analysis.elapsed.isFinite, analysis.elapsed > 0 else { return nil }
        var rows: [ExportKilometerSplit] = [], beforeRecovery: [ExportKilometerSplit]?
        var meters = 0.0, next = 1000.0, previous = points[0].timestamp.timeIntervalSince(workout.start), gaps = 0
        func stopped(_ reason: String, prefix: [ExportKilometerSplit]? = nil) -> GPSRecovery {
            let retained = prefix ?? rows
            return GPSRecovery(rows: retained, gaps: gaps, partial: !retained.isEmpty, reason: reason)
        }
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            guard GeoPoint(latitude: a.latitude, longitude: a.longitude).valid,
                  GeoPoint(latitude: b.latitude, longitude: b.longitude).valid else {
                return stopped("部分轨迹坐标无效，后续公里暂无法还原。")
            }
            let start = a.timestamp.timeIntervalSince(workout.start), end = b.timestamp.timeIntervalSince(workout.start)
            let seconds = end - start
            var distance = GeoPoint(latitude: a.latitude, longitude: a.longitude)
                .meters(to: GeoPoint(latitude: b.latitude, longitude: b.longitude))
            if seconds == 0, distance < 1 { continue }
            guard seconds.isFinite, seconds > 0, distance.isFinite else {
                return stopped("轨迹时间不连续，后续公里暂无法还原。")
            }
            let activeSeconds = analysis.activeSeconds(start: start, end: end)
            if let activeSeconds, activeSeconds < 0.001 {
                // A verified pause contributes elapsed time, never artificial distance.
                distance = 0
                if seconds > 30 {
                    if beforeRecovery == nil { beforeRecovery = rows }
                    gaps += 1
                }
            } else {
                guard distance / (activeSeconds ?? seconds) <= 12 else {
                    return stopped("轨迹出现异常跳点，后续公里暂无法还原。")
                }
                if seconds > 30 {
                    guard seconds <= 60 else { return stopped("路线中断较长，后续公里暂无法还原。") }
                    guard supportsGap(points, at: index, seconds: activeSeconds ?? seconds, meters: distance) else {
                        return stopped("缺口处的速度证据不足，后续公里暂无法还原。")
                    }
                    if beforeRecovery == nil { beforeRecovery = rows }
                    gaps += 1
                }
            }
            while meters + distance >= next, distance > 0 {
                let fraction = (next - meters) / distance
                let boundary: Double
                if analysis.pauseTimingKnown {
                    let active = TrainingAnalysisMath.subtractPauses(
                        [ExportMetricInterval(start: start, end: end, value: 0)], pauses: analysis.pauses)
                    var remaining = active.reduce(0) { $0 + $1.end - $1.start } * fraction
                    var selected = end
                    for span in active {
                        if remaining <= span.end - span.start { selected = span.start + remaining; break }
                        remaining -= span.end - span.start
                    }
                    boundary = selected
                } else { boundary = start + fraction * seconds }
                rows.append(ExportKilometerSplit(index: rows.count + 1, km: 1, start: previous, end: boundary))
                previous = boundary; next += 1000
            }
            meters += distance
        }
        // Local evidence does not justify excusing a large whole-route discrepancy.
        guard let km = workout.distanceKm, km.isFinite, km > 0,
              abs(meters - km * 1000) / (km * 1000) <= 0.03 else {
            return stopped("轨迹距离与记录总距离差异较大。", prefix: beforeRecovery ?? [])
        }
        let remainder = meters - Double(rows.count) * 1000
        let end = points.last!.timestamp.timeIntervalSince(workout.start)
        if remainder > 1 {
            rows.append(ExportKilometerSplit(index: rows.count + 1, km: remainder / 1000, start: previous, end: end))
        } else if let last = rows.last, last.end < end {
            rows[rows.count - 1] = ExportKilometerSplit(index: last.index, km: last.km, start: last.start, end: end)
        }
        return GPSRecovery(rows: rows, gaps: gaps, partial: false, reason: rows.isEmpty ? "轨迹距离不足，暂时无法还原公里分段。" : nil)
    }

    private static func supportsGap(_ points: [RoutePointPayload], at index: Int, seconds: Double, meters: Double) -> Bool {
        let a = points[index - 1], b = points[index]
        for point in [a, b] {
            if let accuracy = point.horizontalAccuracy, !accuracy.isFinite || accuracy > 50 { return false }
            if let speed = point.speedMps, !speed.isFinite || speed > 12 { return false }
        }
        func native(_ point: RoutePointPayload) -> Double? {
            point.speedMps.flatMap { $0.isFinite && (0...12).contains($0) ? $0 : nil }
        }
        let endpoints = [native(a), native(b)].compactMap { $0 }
        if meters <= 5, endpoints.contains(where: { $0 <= 0.75 }), endpoints.allSatisfy({ $0 <= 1.5 }) { return true }
        func neighborSpeed(_ indices: Range<Int>) -> Double? {
            let values = indices.compactMap { i -> Double? in
                let p = points[i - 1], q = points[i], dt = q.timestamp.timeIntervalSince(p.timestamp)
                guard dt > 0, dt <= 10,
                      GeoPoint(latitude: p.latitude, longitude: p.longitude).valid,
                      GeoPoint(latitude: q.latitude, longitude: q.longitude).valid else { return nil }
                let speed = GeoPoint(latitude: p.latitude, longitude: p.longitude)
                    .meters(to: GeoPoint(latitude: q.latitude, longitude: q.longitude)) / dt
                return speed.isFinite && speed <= 12 ? speed : nil
            }.sorted()
            guard values.count >= 3 else { return nil }
            return values[values.count / 2]
        }
        let left = native(a) ?? neighborSpeed(max(1, index - 6)..<index)
        let right = native(b) ?? neighborSpeed((index + 1)..<min(points.count, index + 7))
        guard let left, let right else { return false }
        if meters <= 5, left <= 0.75, right <= 0.75 { return true }
        let average = meters / seconds, reference = (left + right) / 2
        return meters <= 300 && average <= 8 && left >= 0.75 && right >= 0.75
            && max(left, right) <= min(left, right) * 2
            && abs(average - reference) <= reference * 0.35 + 0.3
    }

    private static func nativeLaps(workout: ExportWorkout, analysis: ExportObjectiveAnalysis) -> [ExportKilometerSplit]? {
        guard analysis.elapsed > 0, analysis.elapsed.isFinite,
              let recordedKm = workout.distanceKm, recordedKm.isFinite, recordedKm > 0 else { return nil }
        let laps = workout.intervals.filter { $0.eventType == "lap" }
            .sorted { $0.endElapsedSeconds < $1.endElapsedSeconds }
        guard !laps.isEmpty else { return nil }
        var rows: [ExportKilometerSplit] = [], previous = 0.0, totalKm = 0.0
        for (offset, lap) in laps.enumerated() {
            guard let km = lap.distanceKm, km.isFinite, km > 0, km <= 1.000001,
                  offset == laps.count - 1 || abs(km - 1) < 0.000001,
                  lap.startElapsedSeconds.isFinite, lap.endElapsedSeconds.isFinite,
                  lap.startElapsedSeconds >= 0, lap.endElapsedSeconds <= analysis.elapsed,
                  lap.endElapsedSeconds > previous else { return nil }
            // Pre-iOS 11 lap events mark only the end. Their known distance and
            // previous boundary are sufficient; an unmeasured lap is never inferred.
            let start = lap.startElapsedSeconds == lap.endElapsedSeconds ? previous : lap.startElapsedSeconds
            guard start >= previous - 0.001, start < lap.endElapsedSeconds,
                  (analysis.activeSeconds(start: previous, end: start) ?? max(0, start - previous)) < 0.001 else { return nil }
            let active = analysis.activeSeconds(start: start, end: lap.endElapsedSeconds) ?? (lap.endElapsedSeconds - start)
            guard active > 0, km * 1000 / active <= 12 else { return nil }
            rows.append(ExportKilometerSplit(index: rows.count + 1, km: km, start: previous, end: lap.endElapsedSeconds))
            previous = lap.endElapsedSeconds
            totalKm += km
        }
        let remainder = recordedKm - totalKm
        let tailActive = analysis.activeSeconds(start: previous, end: analysis.elapsed) ?? (analysis.elapsed - previous)
        if remainder > 0.001 {
            // A measured last kilometer boundary plus the workout end can define
            // one final partial kilometer. It cannot define multiple missing rows.
            guard abs(rows.last!.km - 1) < 0.000001, remainder <= 1,
                  tailActive > 0, remainder * 1000 / tailActive <= 12 else { return nil }
            rows.append(ExportKilometerSplit(index: rows.count + 1, km: remainder,
                start: previous, end: analysis.elapsed))
        } else {
            guard abs(remainder) <= 0.001 else { return nil }
            if analysis.pauseTimingKnown {
                guard tailActive < 0.001 else { return nil }
                let last = rows.removeLast()
                rows.append(ExportKilometerSplit(index: last.index, km: last.km,
                    start: last.start, end: analysis.elapsed))
            }
        }
        return rows
    }

    private static func distanceSplits(workout: ExportWorkout, analysis: ExportObjectiveAnalysis)
        -> (rows: [ExportKilometerSplit], identity: String, label: String)? {
        guard analysis.elapsed.isFinite, analysis.elapsed > 0,
              workout.readIssues[distanceMetric] == nil,
              let km = workout.distanceKm, km.isFinite, km > 0 else { return nil }
        // Quantities are distance increments, not monotonically increasing counters.
        // Keep one complete source; adding Watch and iPhone samples would double distance.
        let candidates = workout.distanceSamples.filter {
            let overlaps = $0.end > workout.start && $0.start < workout.end
            let boundaryQuantity = $0.start == $0.end && $0.start >= workout.start
                && $0.start <= workout.end && $0.value != 0
            return $0.metric == distanceMetric && (overlaps || boundaryQuantity)
        }
        let groups = Dictionary(grouping: candidates, by: \.sourceKey)
        let identities = groups.keys.sorted {
            let a = groups[$0]!.map(\.sourcePriority).max() ?? 0
            let b = groups[$1]!.map(\.sourcePriority).max() ?? 0
            return a == b ? $0 < $1 : a > b
        }
        for identity in identities {
            let samples = groups[identity]!.sorted {
                if $0.start != $1.start { return $0.start < $1.start }
                if $0.end != $1.end { return $0.end < $1.end }
                return $0.value < $1.value
            }
            guard let first = samples.first,
                  !first.sourceBundle.isEmpty || !first.deviceKey.isEmpty || !first.device.isEmpty else { continue }
            var intervals: [ExportMetricInterval] = [], valid = true
            var rows: [ExportKilometerSplit] = []
            var meters = 0.0, nextBoundary = 1000.0, previousBoundary = 0.0
            var last: ExportRawSample?
            for sample in samples {
                if let last, last.start == sample.start, last.end == sample.end, last.value == sample.value { continue }
                let start = sample.start.timeIntervalSince(workout.start)
                let end = sample.end.timeIntervalSince(workout.start)
                guard start.isFinite, end.isFinite, start >= 0, end <= analysis.elapsed,
                      end > start, sample.unit == "m",
                      sample.value.isFinite, sample.value >= 0,
                      last == nil || start >= last!.end.timeIntervalSince(workout.start) - 0.000001 else {
                    valid = false; break
                }
                let spans = TrainingAnalysisMath.subtractPauses(
                    [ExportMetricInterval(start: start, end: end, value: 0)],
                    pauses: analysis.pauseTimingKnown ? analysis.pauses : [])
                let active = spans.reduce(0) { $0 + $1.end - $1.start }
                guard active > 0 || sample.value == 0 else { valid = false; break }
                let rate = active > 0 ? sample.value / active : 0
                guard rate <= 12 else { valid = false; break }
                intervals += spans.map { ExportMetricInterval(start: $0.start, end: $0.end, value: rate) }
                while meters + sample.value + 0.000001 >= nextBoundary {
                    let remaining = max(0, nextBoundary - meters)
                    let boundary: Double
                    if abs(remaining - sample.value) < 0.000001 {
                        // A long cumulative quantity can still identify a real
                        // kilometer endpoint; no within-sample pace is invented.
                        boundary = end
                    } else {
                        guard end - start <= 30, rate > 0 else { valid = false; break }
                        var seconds = remaining / rate, selected: Double?
                        for span in spans {
                            if seconds <= span.end - span.start {
                                selected = span.start + seconds; break
                            }
                            seconds -= span.end - span.start
                        }
                        guard let selected else { valid = false; break }
                        boundary = selected
                    }
                    rows.append(ExportKilometerSplit(index: rows.count + 1, km: 1,
                        start: previousBoundary, end: boundary))
                    previousBoundary = boundary
                    nextBoundary += 1000
                }
                if !valid { break }
                meters += sample.value
                last = sample
            }
            guard valid, !intervals.isEmpty else { continue }
            let expected = analysis.activeSeconds(start: 0, end: analysis.elapsed) ?? analysis.elapsed
            let covered = intervals.reduce(0) { $0 + $1.end - $1.start }
            guard expected > 0, abs(covered - expected) < 0.001, meters > 1,
                  abs(meters - km * 1000) / (km * 1000) <= 0.03 else { continue }
            let remainder = meters - Double(rows.count) * 1000
            if remainder > 1 {
                rows.append(ExportKilometerSplit(index: rows.count + 1, km: remainder / 1000,
                    start: previousBoundary, end: analysis.elapsed))
            } else if let last = rows.last, last.end < analysis.elapsed {
                rows[rows.count - 1] = ExportKilometerSplit(index: last.index, km: last.km,
                    start: last.start, end: analysis.elapsed)
            }
            if !rows.isEmpty { return (rows, identity, first.sourceLabel) }
        }
        return nil
    }

    private static func present(_ splits: [ExportKilometerSplit], analysis: ExportObjectiveAnalysis) -> [AnalysisSplit] {
        splits.map { split in
            AnalysisSplit(index: split.index, kilometers: split.km, elapsedSeconds: split.duration,
                activeSeconds: analysis.activeSeconds(start: split.start, end: split.end),
                heartRate: analysis.series[.heartRate]?.statistic(start: split.start, end: split.end).average)
        }
    }

    private static func integratedSplits(workout: ExportWorkout, analysis: ExportObjectiveAnalysis) -> [ExportKilometerSplit]? {
        guard analysis.elapsed.isFinite, analysis.elapsed > 0, workout.duration.isFinite, workout.duration > 0,
              workout.readIssues[ExportMetric.speed.rawValue] == nil,
              let kilometers = workout.distanceKm, kilometers.isFinite, kilometers > 0,
              let speed = analysis.series[.speed], !speed.sourceIdentity.isEmpty, speed.invalidCount == 0,
              !speed.intervals.isEmpty else { return nil }

        // Use the original sensor series, never the chart's downsampled or GPS-derived values.
        let samples = workout.samples.filter {
            $0.metric == ExportMetric.speed.rawValue && $0.sourceKey == speed.sourceIdentity
                && $0.end >= workout.start && $0.start < workout.end
        }
        guard !samples.isEmpty, samples.allSatisfy({
            let duration = $0.end.timeIntervalSince($0.start)
            return $0.unit == "m/s" && duration.isFinite && (0...30).contains(duration)
        }) else { return nil }
        let active = TrainingAnalysisMath.subtractPauses(speed.intervals,
            pauses: analysis.pauseTimingKnown ? analysis.pauses : [])
        guard !active.isEmpty,
              active.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end > $0.start
                  && $0.start >= 0 && $0.end <= analysis.elapsed
                  && $0.value.isFinite && (0...12).contains($0.value) }) else { return nil }
        let expectedSeconds = analysis.activeSeconds(start: 0, end: analysis.elapsed) ?? analysis.elapsed
        let coveredSeconds = active.reduce(0) { $0 + $1.end - $1.start }
        // The normalized sensor intervals are disjoint; equal duration proves full active-time coverage.
        guard expectedSeconds > 0, abs(coveredSeconds - expectedSeconds) < 0.001 else { return nil }

        let totalMeters = active.reduce(0) { $0 + ($1.end - $1.start) * $1.value }
        let recordedMeters = kilometers * 1000
        guard totalMeters.isFinite, totalMeters > 1,
              abs(totalMeters - recordedMeters) / recordedMeters <= 0.03 else { return nil }

        let result = makeSplits(intervals: active.map { ExportMetricInterval(start: $0.start, end: $0.end, value: $0.value) },
            elapsed: analysis.elapsed)
        return result.isEmpty ? nil : result
    }

    private static func makeSplits(intervals: [ExportMetricInterval], elapsed: Double) -> [ExportKilometerSplit] {
        let totalMeters = intervals.reduce(0) { $0 + ($1.end - $1.start) * $1.value }
        var result: [ExportKilometerSplit] = []
        var meters = 0.0, nextBoundary = 1000.0, previousTime = 0.0
        for interval in intervals {
            let intervalMeters = (interval.end - interval.start) * interval.value
            if interval.value > 0 {
                while meters + intervalMeters + 0.000001 >= nextBoundary {
                    let time = min(interval.end, interval.start + max(0, nextBoundary - meters) / interval.value)
                    result.append(ExportKilometerSplit(index: result.count + 1, km: 1, start: previousTime, end: time))
                    previousTime = time
                    nextBoundary += 1000
                }
            }
            meters += intervalMeters
        }
        let remainder = totalMeters - Double(result.count) * 1000
        if remainder > 1 {
            result.append(ExportKilometerSplit(index: result.count + 1, km: remainder / 1000,
                start: previousTime, end: elapsed))
        } else if let last = result.last, last.end < elapsed {
            // Keep a recorded stationary finish in the final split's time.
            result[result.count - 1] = ExportKilometerSplit(index: last.index, km: last.km,
                start: last.start, end: elapsed)
        }
        return result
    }
}
