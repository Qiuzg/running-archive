import Foundation

@main struct HistoryExplorationTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { fatalError("FAIL: " + message) }
    }
    static func near(_ value: Double?, _ expected: Double, _ message: String, tolerance: Double = 0.02) {
        check(value != nil && abs(value! - expected) <= tolerance, message)
    }
    static func main() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let end = date(2027, 1, 1)
        let leap = TrainingYearHeatmap(year: 2024, records: [], now: end, calendar: utc)
        check(leap.days.count == 366 && leap.months[1].days.count == 29, "leap year includes February 29")
        check(leap.months.count == 12 && leap.days.first?.date == date(2024, 1, 1), "all twelve months include year start")
        check(leap.days.last?.date == date(2024, 12, 31), "calendar includes final day")
        check(leap.months[0].leadingDays == 0, "Monday month starts first column")
        let sunday = TrainingYearHeatmap(year: 2023, records: [], now: end, calendar: utc)
        check(sunday.months[0].leadingDays == 6, "Sunday starts seventh column")
        check(sunday.days.count == 365, "non leap year 365 dates")
        check(Set(sunday.days.map(\.date)).count == 365, "no repeated calendar day")
        let records: [YearHeatmapRecord] = [
            .init(id: "a", date: date(2024, 2, 29, 7), kilometers: 5),
            .init(id: "b", date: date(2024, 2, 29, 18), kilometers: 8),
            .init(id: "c", date: date(2024, 3, 1), kilometers: 10),
            .init(id: "nan", date: date(2024, 3, 2), kilometers: .nan),
            .init(id: "negative", date: date(2024, 3, 3), kilometers: -3),
            .init(id: "old", date: date(2023, 12, 31), kilometers: 100),
            .init(id: "future", date: date(2024, 4, 1), kilometers: 100)
        ]
        let year = TrainingYearHeatmap(year: 2024, records: records, now: date(2024, 3, 31), calendar: utc)
        check(year.count == 5 && year.activeDays == 4, "multiple runs share day; out of year and future excluded")
        near(year.kilometers, 23, "invalid distances cannot poison total")
        let feb29 = year.months[1].days.last!
        check(feb29.activityIDs == ["a", "b"] && feb29.count == 2, "day drilldown retains original record IDs in start order")
        near(feb29.kilometers, 13, "daily running distance sum")
        check(year.level(for: feb29, metric: .distance) == 4, "distance intensity references full-year maximum")
        check(year.level(for: feb29, metric: .count) == 4, "run count intensity uses run count rather than active day count")
        check(year.level(for: year.months[0].days[0], metric: .count) == 0, "empty day has zero intensity")
        check(year.level(for: year.months[2].days[1], metric: .distance) == 1, "zero-distance actual record remains visibly active")
        var la = utc; la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let dst = TrainingYearHeatmap(year: 2024, records: [], now: end, calendar: la)
        let march = dst.months[2].days
        check(march.count == 31 && Set(march.map(\.date)).count == 31, "DST month preserves each local day")
        near(march[10].date.timeIntervalSince(march[9].date), 23 * 3600, "DST date arithmetic respects 23-hour day")
        var shanghai = utc; shanghai.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let boundary = TrainingYearHeatmap(year: 2024, records: [.init(id: "local-new-year", date: date(2023, 12, 31, 18), kilometers: 4)], now: end, calendar: shanghai)
        check(boundary.months[0].days[0].activityIDs == ["local-new-year"], "year assignment follows local start date")

        func record(_ id: String, _ date: Date, _ kilometers: Double = 5, _ duration: String = "30:00") -> ArchiveActivity {
            ArchiveActivity(run: ArchiveRun(id: id, name: "跑步", date: date, city: nil, distanceKm: kilometers,
                duration: duration, pace: "6:00", routeId: nil, avgHeartRate: nil, avgPower: nil))
        }
        let oldRecord = record("old", date(2023, 12, 31, 18))
        let firstRecord = record("first", date(2024, 1, 1), 5, "30:00")
        let lastRecord = record("last", date(2024, 1, 31, 23), 10, "1:00:00")
        let febRecord = record("feb", date(2024, 2, 1), 15, "1:30:00")
        let unknownRecord = record("unknown", date(2024, 2, 2), 0, "—")
        let listRecords = [firstRecord, unknownRecord, lastRecord, oldRecord, febRecord]
        let allRecords = ActivityRecordListing(activities: listRecords, filter: ActivityRecordFilter(), year: nil, calendar: utc)
        check(allRecords.count == 5, "unrestricted list preserves every original record including missing duration")
        check(allRecords.months.map(\.key) == [202402, 202401, 202312], "months grouped once in descending year/month order")
        check(allRecords.months[1].activities.map(\.id) == ["last", "first"], "records sorted newest first inside each month")
        near(allRecords.months[1].kilometers, 15, "month summary uses just the selected records")
        let yearList = ActivityRecordListing(activities: listRecords, filter: ActivityRecordFilter(), year: 2024, calendar: utc)
        check(yearList.count == 4, "existing year selection remains active")
        check(ActivityRecordFilter().matches(oldRecord, year: 2024, calendar: shanghai), "year filter uses local calendar")
        let dates = ActivityRecordFilter(startDate: date(2024, 1, 1, 12), endDate: date(2024, 1, 31, 12))
        check(dates.matches(firstRecord, calendar: utc) && dates.matches(lastRecord, calendar: utc), "date range includes entire start and end days")
        check(!dates.matches(oldRecord, calendar: utc) && !dates.matches(febRecord, calendar: utc), "date range excludes preceding day and following midnight")
        check(!dates.matches(firstRecord, year: 2023, calendar: utc), "year and custom date ranges intersect")
        let dstStart = la.date(from: DateComponents(year: 2024, month: 3, day: 10))!
        let dstEnd = la.date(byAdding: .day, value: 1, to: dstStart)!
        let dstFilter = ActivityRecordFilter(startDate: dstStart, endDate: dstStart)
        check(dstFilter.matches(record("dst-last", dstEnd.addingTimeInterval(-1)), calendar: la) && !dstFilter.matches(record("dst-next", dstEnd), calendar: la), "inclusive date range handles DST without adding 86400 seconds")
        let combined = ActivityRecordFilter(minimumKilometers: 5, maximumKilometers: 10, minimumMinutes: 30, maximumMinutes: 60)
        let combinedList = ActivityRecordListing(activities: listRecords, filter: combined, year: 2024, calendar: utc)
        check(combinedList.count == 2 && combinedList.months.first?.activities.map(\.id) == ["last", "first"], "distance and duration bounds are inclusive and combined")
        check(!ActivityRecordFilter(minimumMinutes: 0).matches(unknownRecord, calendar: utc), "missing duration is unknown rather than zero when filtering time")
        check(ActivityRecordFilter(maximumKilometers: 0).matches(unknownRecord, calendar: utc), "zero distance remains selectable without duration filter")
        check(ActivityRecordFilter(minimumKilometers: 10, maximumKilometers: 5).validationError() != nil, "reversed distance bounds rejected")
        check(ActivityRecordFilter(minimumMinutes: 60, maximumMinutes: 30).validationError() != nil, "reversed duration bounds rejected")
        check(ActivityRecordFilter(startDate: date(2024, 2, 1), endDate: date(2024, 1, 31)).validationError(calendar: utc) != nil, "reversed date range rejected")
        check(ActivityRecordFilter(minimumKilometers: .nan).validationError() != nil && ActivityRecordFilter(maximumMinutes: -1).validationError() != nil, "invalid numeric bounds rejected")
        check(ActivityRecordFilter.number(" 5,5 ") == 5.5 && ActivityRecordFilter.number("5.5") == 5.5, "decimal comma and point inputs accepted")
        check(["", "-1", "nan", "inf", "1,2,3"].allSatisfy { ActivityRecordFilter.number($0) == nil }, "empty or invalid numeric inputs do not create a limit")
        near(ActivityRecordFilter.durationSeconds("90:00"), 5400, "long minute-only duration parsed")
        near(ActivityRecordFilter.durationSeconds("1:30:05"), 5405, "hour minute second duration parsed")
        check(["—", "", "30", "1::00", "1:60:00", "30:60", "-1:00"].allSatisfy { ActivityRecordFilter.durationSeconds($0) == nil }, "malformed durations not silently interpreted as zero")
        check(!ActivityRecordFilter().isActive && combined.isActive, "filter badge matches active optional conditions")

        let start = date(2026, 10, 1, 7)
        func workout(seconds: Double = 1800, speed: Double = 10.0 / 3, heartGap: ClosedRange<Double>? = nil,
                     gpsGap: ClosedRange<Double>? = nil, noHeart: Bool = false, active: Double? = nil,
                     pauses: [DateInterval] = [], issue: [String: String] = [:], duplicate: Bool = false,
                     invalidCoordinates: Bool = false) -> ExportWorkout {
            var points: [RoutePointPayload] = [], samples: [ExportRawSample] = []
            for t in stride(from: 0.0, through: seconds, by: 5) where !(gpsGap?.contains(t) ?? false) {
                points.append(RoutePointPayload(timestamp: start.addingTimeInterval(t), latitude: invalidCoordinates ? 100 : 31,
                    longitude: 121 + t * speed / (111195 * cos(31 * .pi / 180)), altitude: 0, speedMps: speed))
            }
            if duplicate, !points.isEmpty { points.insert(points[0], at: 1) }
            for t in stride(from: 0.0, to: seconds, by: 5) where !noHeart && !(heartGap?.contains(t) ?? false) {
                samples.append(ExportRawSample(metric: "heart_rate", start: start.addingTimeInterval(t), end: start.addingTimeInterval(t + 5), value: 150, unit: "bpm", source: "Synthetic", sourceBundle: "test", deviceKey: "fixture"))
            }
            return ExportWorkout(uuid: "fixture", start: start, end: start.addingTimeInterval(seconds), distanceKm: seconds * speed / 1000,
                duration: active ?? seconds, heartRate: noHeart ? nil : 150, maxHeartRate: noHeart ? nil : 150,
                power: nil, cadence: nil, energyKcal: nil, elevationGain: nil, indoor: false,
                source: "Synthetic", sourceBundle: "test", device: "fixture", points: points, samples: samples, intervals: [], pauses: pauses, readIssues: issue)
        }
        let normal = RouteRunComparisonData(workout: workout())
        near(normal.kilometers, 6, "GPS distance remains measured route distance")
        check(normal.activeTiming, "matching timer enables active pace")
        check((normal.series[.pace]?.count ?? 0) >= 59, "100m comparison bins are generated")
        near(normal.series[.pace]?.first?.value, 300, "constant 3.333m/s is five minute kilometer")
        near(normal.series[.heartRate]?.first?.value, 150, "time weighted heart rate retained")
        check(normal.series[.pace]?.allSatisfy { $0.value.isFinite && $0.value > 0 } == true, "comparison never emits nonfinite pace")
        check(normal.samples(.pace, through: 3).allSatisfy { $0.endKm <= 3.000001 }, "shared distance clips without extending longer run")
        check(normal.samples(.pace, through: 0).isEmpty, "no shared distance yields no curve")
        let missing = RouteRunComparisonData(workout: workout(noHeart: true))
        check(missing.series[.heartRate]?.isEmpty == true && missing.series[.pace]?.isEmpty == false, "missing heart is not zero and does not erase pace")
        let heartGap = RouteRunComparisonData(workout: workout(heartGap: 300...600))
        check(Set(heartGap.series[.heartRate]?.map(\.segment) ?? []).count == 2, "missing heart period splits line into separate segments")
        check((heartGap.series[.heartRate]?.count ?? 0) < (normal.series[.heartRate]?.count ?? 0), "unknown heart periods not interpolated")
        let gpsGap = RouteRunComparisonData(workout: workout(gpsGap: 300...340))
        check(gpsGap.series.isEmpty && gpsGap.splits.isEmpty, "GPS gap falls back to summaries")
        let invalid = RouteRunComparisonData(workout: workout(invalidCoordinates: true))
        check(invalid.series.isEmpty && invalid.kilometers == 0, "invalid GPS cannot enter distance alignment")
        let readIssue = RouteRunComparisonData(workout: workout(issue: ["gps": "retry"]))
        check(readIssue.series.isEmpty, "transient GPS failure cannot look like complete curve")
        let heartIssue = RouteRunComparisonData(workout: workout(issue: ["heart_rate": "retry"]))
        check(heartIssue.series[.heartRate]?.isEmpty == true && heartIssue.series[.pace]?.isEmpty == false, "heart read failure preserves available pace")
        let duplicated = RouteRunComparisonData(workout: workout(duplicate: true))
        near(duplicated.kilometers, normal.kilometers, "duplicate stationary timestamp does not add distance")
        let unknownPause = RouteRunComparisonData(workout: workout(active: 1700))
        check(!unknownPause.activeTiming && unknownPause.status.contains("含暂停"), "unknown pause timing is explicitly elapsed pace")
        near(unknownPause.series[.pace]?.first?.value, 300, "unknown pause is not distributed arbitrarily")
        let knownPause = RouteRunComparisonData(workout: workout(active: 1700, pauses: [DateInterval(start: start.addingTimeInterval(100), end: start.addingTimeInterval(200))]))
        check(knownPause.activeTiming, "known pause events align with timer")
        let splitReference = ExportSplits.calculate(workout().points, start: start, end: start.addingTimeInterval(1800)).rows
        check(normal.splits.count == splitReference.count, "kilometer rows use existing split calculation")
        near(normal.splits.first?.pace, splitReference[0].duration / splitReference[0].km, "unpaused split pace agrees with existing definition")
        check(missing.splits.allSatisfy { $0.heartRate == nil }, "missing split heart never synthesized from summary")
        let tail = RouteRunComparisonData(workout: workout(seconds: 1900))
        check(tail.splits.last?.isFull == false, "incomplete final kilometer remains separately identifiable")
        check(RouteComparisonMetric.pace.format(.nan) == "—", "invalid values never formatted as performance")
        print("History exploration tests passed: \(checks)")
    }
}
