import Foundation

@main
struct ShareContentTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        count += 1
        guard condition() else { fatalError(message) }
    }
    static func main() throws {
        let full = RunShareContent.values(pace: "05:32", duration: "01:12:05", averageHeartRate: 145,
            maximumHeartRate: 175, cadence: 178.4, power: 243.8, elevation: 48.7)
        expect(full.count == 7, "All supported metrics with source values are available")
        expect(full.first?.value == "05:32", "Share preserves source pace formatting")
        expect(full.first(where: { $0.metric == .duration })?.value == "01:12:05", "Share preserves source duration")
        expect(full.first(where: { $0.metric == .cadence })?.value == "178", "Cadence remains total steps per minute")
        expect(RunShareMetric.cadence.unit == "步/分", "Cadence unit is explicit")
        expect(RunShareMetric.pace.unit == "/km", "Pace unit is explicit")
        let defaults = RunShareContent.defaults(available: full.map(\.metric))
        expect(defaults == [.pace, .duration, .averageHeartRate], "Default lower section retains the original metrics")
        expect(RunShareContent.defaults(available: [.pace, .duration, .cadence, .power]) == [.pace, .duration, .cadence], "Missing heart rate falls back to cadence")
        expect(RunShareContent.defaults(available: [.pace, .duration, .power, .elevation]) == [.pace, .duration, .power], "Missing cadence falls back to power")
        expect(RunShareContent.defaults(available: [.pace, .duration, .elevation]) == [.pace, .duration, .elevation], "Elevation fallback remains available")
        expect(RunShareContent.normalized([.averageHeartRate, .power, .maximumHeartRate], available: [.pace, .duration, .power]) == [.pace, .power], "Unavailable selections are removed and minimum filled deterministically")
        expect(RunShareContent.normalized(Set(RunShareMetric.allCases), available: RunShareMetric.allCases).count == 6, "Selection cannot exceed two rows")
        expect(RunShareContent.normalized([], available: [.pace, .duration]) == [.pace, .duration], "Empty selection cannot hide all supporting metrics")
        expect(RunShareContent.normalized([.power], available: [.power]) == [.power], "Sparse source can show its one available metric")
        expect(RunShareContent.normalized([.power], available: []).isEmpty, "Absent source never invents metrics")
        expect(RunShareContent.minimumCount(available: []) == 0, "No data does not require imaginary metrics")
        expect(RunShareContent.metricRows(count: 3) == 1, "Default has one row")
        expect(RunShareContent.metricRows(count: 4) == 2, "Fourth metric gets a second row")
        expect(RunShareContent.metricRows(count: 100) == 2, "Source count cannot grow an unbounded footer")
        let absent = RunShareContent.values(pace: "—", duration: "00:00", averageHeartRate: nil,
            maximumHeartRate: 0, cadence: .nan, power: .infinity, elevation: -1)
        expect(absent.isEmpty, "Missing, zero, nonfinite and negative data are not selectable")
        let malformed = RunShareContent.values(pace: "4:99", duration: "1e308:00:00", averageHeartRate: -1,
            maximumHeartRate: nil, cadence: 1_000_000, power: nil, elevation: nil)
        expect(malformed.isEmpty, "Malformed timing, overflow and extreme invalid source are omitted")
        var content = PeriodShareContent.standard
        expect(content.enabledCount == 3 && !content.details, "Default period poster preserves existing sections")
        expect(content.canDisable(true), "Multiple sections can be reduced")
        content.summary = false; content.trend = false
        expect(content.enabledCount == 1 && !content.canDisable(true), "Last section cannot be disabled")
        expect(content.canDisable(false), "Disabled sections remain available to enable")
        content.details = true
        expect(content.canDisable(true), "Enabling detail permits removing the other last section")
        let data = try JSONEncoder().encode(content)
        let restored = try JSONDecoder().decode(PeriodShareContent.self, from: data)
        expect(restored == content, "Period choices round trip independently of source data")
        expect(content != .standard, "Custom rendering has a different identity")
        print("Share content tests passed: \(count)")
    }
}
