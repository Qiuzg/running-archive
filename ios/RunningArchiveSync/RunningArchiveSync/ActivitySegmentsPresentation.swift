import Foundation

/// Organizes native device records for display only. Overlapping ranges are
/// preserved, never merged or treated as successive distance splits.
struct ActivityDeviceSegments {
    enum Kind: Int, CaseIterable, Identifiable {
        case activity, lap, segment, other
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .activity: "运动阶段"
            case .lap: "计圈记录"
            case .segment: "设备片段"
            case .other: "其他设备记录"
            }
        }
        var rowTitle: String {
            switch self {
            case .activity: "阶段"
            case .lap: "圈"
            case .segment: "片段"
            case .other: "记录"
            }
        }
    }

    struct Row: Identifiable {
        let id: Int
        let number: Int
        let kind: Kind
        let interval: WorkoutIntervalPayload
        var title: String {
            let label = interval.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            return label?.isEmpty == false ? label! : "\(kind.rowTitle) \(number)"
        }
        var isMarker: Bool { interval.startElapsedSeconds == interval.endElapsedSeconds }
        var hasDetails: Bool {
            interval.distanceKm != nil || interval.paceSecondsPerKm != nil || interval.avgHeartRate != nil
                || interval.maxHeartRate != nil || interval.avgCadence != nil || interval.avgPower != nil
        }
    }

    struct Group: Identifiable {
        let kind: Kind
        let rows: [Row]
        var id: Kind { kind }
    }

    let groups: [Group]
    let hasOverlappingRanges: Bool
    var count: Int { groups.reduce(0) { $0 + $1.rows.count } }

    init(_ intervals: [WorkoutIntervalPayload]) {
        func kind(_ interval: WorkoutIntervalPayload) -> Kind {
            if interval.kind == "activity" { return .activity }
            switch interval.eventType {
            case "lap": return .lap
            case "segment": return .segment
            default: return .other
            }
        }
        let sorted = intervals.enumerated().sorted { lhs, rhs in
            if lhs.element.startElapsedSeconds != rhs.element.startElapsedSeconds {
                return lhs.element.startElapsedSeconds < rhs.element.startElapsedSeconds
            }
            if lhs.element.endElapsedSeconds != rhs.element.endElapsedSeconds {
                return lhs.element.endElapsedSeconds < rhs.element.endElapsedSeconds
            }
            return lhs.offset < rhs.offset
        }
        groups = Kind.allCases.compactMap { groupKind in
            let rows = sorted.filter { kind($0.element) == groupKind }.enumerated().map { number, item in
                Row(id: item.offset, number: number + 1, kind: groupKind, interval: item.element)
            }
            return rows.isEmpty ? nil : Group(kind: groupKind, rows: rows)
        }
        var furthestEnd = -Double.infinity
        var overlapping = false
        for item in sorted {
            let start = item.element.startElapsedSeconds, end = item.element.endElapsedSeconds
            guard start.isFinite, end.isFinite, start >= 0, end > start else { continue }
            if start < furthestEnd { overlapping = true }
            furthestEnd = max(furthestEnd, end)
        }
        hasOverlappingRanges = overlapping
    }
}
