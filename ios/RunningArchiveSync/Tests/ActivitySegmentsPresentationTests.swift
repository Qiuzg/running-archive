import Foundation

@main struct ActivitySegmentsPresentationTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { fatalError("FAIL: " + message) }
    }
    static func interval(_ index: Int, _ start: Double, _ end: Double, kind: String = "event", type: String? = "segment", label: String? = nil, heart: Int? = nil) -> WorkoutIntervalPayload {
        WorkoutIntervalPayload(index: index, kind: kind, activityType: nil, startElapsedSeconds: start,
            endElapsedSeconds: end, durationSeconds: end - start, distanceKm: nil, paceSecondsPerKm: nil,
            avgHeartRate: heart, maxHeartRate: nil, avgCadence: nil, avgPower: nil, eventType: type, label: label)
    }
    static func main() {
        let overlap = ActivityDeviceSegments([
            interval(1, 0, 266), interval(2, 0, 427), interval(3, 266, 532), interval(4, 427, 847)
        ])
        check(overlap.hasOverlappingRanges, "screenshot's interleaved native intervals are identified as overlapping")
        check(overlap.count == 4 && overlap.groups.count == 1, "overlapping segments are all preserved without guessing distance series")
        check(overlap.groups[0].rows.map(\.interval.durationSeconds) == [266, 427, 266, 420], "native durations are not merged, subtracted or replaced")
        check(overlap.groups[0].rows.allSatisfy { !$0.hasDetails }, "time-only device events have no empty disclosure")

        let adjacent = ActivityDeviceSegments([interval(2, 60, 120), interval(1, 0, 60), interval(3, 120, 120)])
        check(!adjacent.hasOverlappingRanges, "touching endpoints and point markers are not overlapping ranges")
        check(adjacent.groups[0].rows.map(\.interval.index) == [1, 2, 3], "rows sort chronologically while original indexes are retained")
        check(adjacent.groups[0].rows.last?.isMarker == true, "zero-duration event is displayed as a marker")
        check(adjacent.groups[0].rows.map(\.title) == ["片段 1", "片段 2", "片段 3"], "fallback numbering follows each displayed group")

        let mixed = ActivityDeviceSegments([
            interval(12, 50, 60, type: "lap"), interval(7, 0, 20, type: "segment"),
            interval(3, 0, 50, kind: "activity", type: nil, label: " 热身 ", heart: 132),
            interval(11, 0, 50, type: "lap"), interval(8, 20, 40, type: "segment", label: " "),
            interval(99, 90, 100, type: "future")
        ])
        check(mixed.groups.map(\.kind) == [.activity, .lap, .segment, .other], "different native record types do not share a misleading numbered list")
        check(mixed.groups[0].rows[0].title == "热身", "provided native label takes priority")
        check(mixed.groups[0].rows[0].hasDetails, "measured metrics still expose detail")
        check(mixed.groups[1].rows.map(\.title) == ["圈 1", "圈 2"], "lap numbering is independent of segment numbering")
        check(mixed.groups[2].rows.map(\.title) == ["片段 1", "片段 2"], "empty labels receive local fallback titles")
        check(Set(mixed.groups.flatMap(\.rows).map(\.id)).count == mixed.count, "row identity remains unique across groups")
        check(mixed.groups.last?.rows[0].interval.eventType == "future", "unknown event types remain inspectable data")
        let identical = ActivityDeviceSegments([interval(5, 0, 10), interval(5, 0, 10)])
        check(identical.count == 2 && identical.hasOverlappingRanges, "identical native intervals are not silently deduplicated")
        check(identical.groups[0].rows.map(\.id) == [0, 1], "duplicate indexes still have stable unique row identity")
        let empty = ActivityDeviceSegments([])
        check(empty.groups.isEmpty && empty.count == 0 && !empty.hasOverlappingRanges, "empty device history stays empty")
        print("Activity segment presentation: \(checks) checks passed")
    }
}
