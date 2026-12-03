import Foundation

struct ActivityChartSelection: Equatable {
    private(set) var intervalIndex: Int?
    private(set) var intervalDistanceKm: Double?
    private(set) var interval: ClosedRange<Double>?
    private(set) var selectedSeconds: Double?

    mutating func selectInterval(index: Int, start: Double, end: Double, distanceKm: Double) {
        guard index > 0, start.isFinite, end.isFinite, start >= 0, end > start,
              distanceKm.isFinite, distanceKm > 0 else { return }
        intervalIndex = index; intervalDistanceKm = distanceKm
        interval = start...end; selectedSeconds = nil
    }
    mutating func selectTime(_ seconds: Double?) {
        selectedSeconds = seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
    mutating func clearTime() { selectedSeconds = nil }
    mutating func clear() { self = ActivityChartSelection() }
}

/// Display-only elapsed-time alignment; active duration is deliberately not an input.
enum ActivityChartTimeline {
    static func displayRange(seriesElapsed: [Double], dataEnds: [Double], workoutElapsed: Double?,
                             presentationElapsed: Double? = nil) -> ClosedRange<Double> {
        var end = 1.0
        func include(_ value: Double) {
            if value.isFinite && value >= 0 { end = max(end, value) }
        }
        seriesElapsed.forEach(include)
        dataEnds.forEach(include)
        if let workoutElapsed { include(workoutElapsed) }
        if let presentationElapsed { include(presentationElapsed) }
        return 0...end
    }

    static func focusRange(interval: ClosedRange<Double>?, fullRange: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let interval, interval.lowerBound.isFinite, interval.upperBound.isFinite,
              interval.upperBound > interval.lowerBound,
              interval.lowerBound >= fullRange.lowerBound, interval.upperBound <= fullRange.upperBound else { return fullRange }
        let context = (interval.upperBound - interval.lowerBound) * 0.15
        return max(fullRange.lowerBound, interval.lowerBound - context)...min(fullRange.upperBound, interval.upperBound + context)
    }

    static func axisTicks(in range: ClosedRange<Double>) -> [Double] {
        let steps: [Double] = [1, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1200, 1800, 3600, 7200, 14400]
        let interval = steps.first { $0 >= (range.upperBound - range.lowerBound) / 4 } ?? 14400
        let first = (range.lowerBound / interval).rounded(.up) * interval
        return Array(stride(from: first, through: range.upperBound, by: interval))
    }

    /// Points must be ordered by elapsed time and carry the chart's existing continuity IDs.
    /// A missing head/tail or gap must not acquire a nearby value merely because axes align.
    static func selectionIndex<Sample>(at seconds: Double, in points: [Sample],
                                       time: (Sample) -> Double, segment: (Sample) -> Int) -> Int? {
        guard seconds.isFinite, seconds >= 0, let first = points.first, let last = points.last,
              time(first).isFinite, time(last).isFinite,
              seconds >= time(first), seconds <= time(last) else { return nil }

        var low = 0, high = points.count
        while low < high {
            let middle = low + (high - low) / 2
            let value = time(points[middle])
            guard value.isFinite else { return nil }
            if value < seconds { low = middle + 1 } else { high = middle }
        }
        if low < points.count, time(points[low]) == seconds { return low }
        guard low > 0, low < points.count else { return nil }
        let earlier = low - 1, later = low
        guard segment(points[earlier]) == segment(points[later]) else { return nil }
        return seconds - time(points[earlier]) <= time(points[later]) - seconds ? earlier : later
    }
}
