import Foundation

@main struct ActivityAnalysisPresentationTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { fatalError("FAIL: " + message) }
    }
    static func near(_ actual: Double?, _ expected: Double, _ message: String) {
        check(actual != nil && abs(actual! - expected) < 1e-9, message)
    }

    static func main() {
        sessionLoadComparisonChecks()
        let partial = HeartRateZoneDistribution(seconds: [60, 180, 0], coverage: 0.4)
        near(partial.knownSeconds, 240, "denominator preserves only recorded zone durations")
        near(partial.fraction(at: 0), 0.25, "zone share uses known time, not extrapolated workout duration")
        near(partial.fraction(at: 1), 0.75, "zone shares may total 100% while overall coverage is partial")
        near(partial.fraction(at: 2), 0, "observed zero duration is distinct from missing duration")
        near(partial.uncoveredFraction, 0.6, "missing coverage remains outside all zones")
        check(!partial.hasMissingDurations, "partial workout coverage does not invent missing zone rows")

        let missing = HeartRateZoneDistribution(seconds: [nil, 100, 0], coverage: nil)
        check(missing.hasMissingDurations, "missing zone duration is explicitly detectable")
        check(missing.fraction(at: 0) == nil, "missing zone is never presented as zero-percent low intensity")
        near(missing.fraction(at: 1), 1, "available zone share is relative to known time only")
        check(missing.coverage == nil && missing.uncoveredFraction == nil, "unknown coverage is not silently full coverage")
        check(missing.fraction(at: -1) == nil && missing.fraction(at: 3) == nil, "invalid row safely has no share")

        let zero = HeartRateZoneDistribution(seconds: [0, 0], coverage: 0)
        near(zero.knownSeconds, 0, "recorded zero remains recorded zero")
        check(zero.fraction(at: 0) == nil && zero.fraction(at: 1) == nil, "zero denominator does not manufacture a distribution")
        near(zero.uncoveredFraction, 1, "zero coverage retains fully unknown workout time")
        let absent = HeartRateZoneDistribution(seconds: [nil, nil], coverage: nil)
        check(absent.knownSeconds == nil, "all-missing time is distinct from measured zero")
        let empty = HeartRateZoneDistribution(seconds: [], coverage: nil)
        check(empty.knownSeconds == nil && empty.fraction(at: 0) == nil, "empty zone configuration is safe")

        let invalid = HeartRateZoneDistribution(seconds: [.nan, .infinity, -1, 60], coverage: .nan)
        check(invalid.seconds.prefix(3).allSatisfy { $0 == nil }, "invalid durations remain missing")
        near(invalid.knownSeconds, 60, "invalid durations cannot contaminate known denominator")
        near(invalid.fraction(at: 3), 1, "valid duration still displays beside invalid durations")
        check(invalid.coverage == nil, "non-finite coverage is unknown")
        for value in [-0.01, 1.01, Double.infinity] {
            check(HeartRateZoneDistribution(seconds: [10], coverage: value).coverage == nil,
                  "out-of-range coverage must not be clamped into apparent completeness")
        }
        let overflow = HeartRateZoneDistribution(seconds: [.greatestFiniteMagnitude, .greatestFiniteMagnitude], coverage: 1)
        check(overflow.knownSeconds == nil && overflow.fraction(at: 0) == nil, "overflow cannot reach chart geometry")
        let full = HeartRateZoneDistribution(seconds: [60], coverage: 1)
        near(full.uncoveredFraction, 0, "complete coverage remains complete")
        print("Activity analysis presentation: \(checks) checks passed")
    }

    static func sessionLoadComparisonChecks() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        func record(_ id: String, daysBefore: Double = 0, load: Double? = 280,
                    complete: Bool = true, estimated: Bool = false) -> RunTrainingAnalysis {
            let timestamp = date.addingTimeInterval(-daysBefore * 86400)
            let missing = AnalysisValue(unit: "", method: "")
            return RunTrainingAnalysis(id: id, date: timestamp, end: timestamp.addingTimeInterval(3600),
                distanceKm: 10, activeSeconds: 3600, elapsedSeconds: 3600, calculatedAt: date,
                version: "test-method", calibrationKey: "same-reference", timeZone: "UTC", inputSignature: id,
                sources: [:], sourceGroups: [:],
                load: AnalysisValue(value: load, unit: "AU", method: "edwards", coverage: complete ? 1 : 0.5,
                                    complete: complete, estimated: estimated),
                loadParts: [], zones: [], efficiency: missing, drift: missing, speedVariation: missing,
                recordedIntervals: [], form: [], stableForm: [], splits: [], structure: "", notes: [])
        }
        let current = record("current")
        let six = [80.0, 90, 100, 100, 110, 120].enumerated().map {
            record("history-\($0.offset)", daysBefore: Double($0.offset + 1), load: $0.element)
        }
        let comparison = SessionLoadComparison(run: current, history: six)
        near(comparison.currentLoad, 280, "comparison preserves stored load")
        near(comparison.typicalLoad, 100, "reference uses existing median rather than mean or total")
        near(comparison.ratio, 2.8, "180 percent higher is 2.8 times, not 1.8 times")
        near(comparison.currentFraction, 1, "larger load fills shared bar scale")
        near(comparison.typicalFraction, 100.0 / 280, "reference bar uses same scale")
        check(comparison.headline.contains("2.8 倍"), "headline explicitly expresses multiplier")
        check(comparison.context.contains("42 天 6 次") && comparison.context.contains("中位数"), "reference scope visible")

        var otherCalibration = record("other-calibration", daysBefore: 1, load: 999)
        otherCalibration.calibrationKey = "different"
        var otherMethod = record("other-method", daysBefore: 1, load: 999)
        otherMethod.version = "different"
        let excluded = [current, record("same-time"), record("future", daysBefore: -1),
            record("too-old", daysBefore: 42.00001), record("partial", daysBefore: 1, complete: false),
            record("missing", daysBefore: 1, load: nil), record("nan", daysBefore: 1, load: .nan),
            record("infinity", daysBefore: 1, load: .infinity), otherCalibration, otherMethod]
        let filtered = SessionLoadComparison(run: current, history: six + excluded)
        check(filtered.sampleCount == 6, "reference excludes current, future, old, incompatible and unusable loads")
        near(filtered.typicalLoad, 100, "excluded outliers cannot alter displayed reference")
        let boundary = SessionLoadComparison(run: current, history: Array(six.prefix(5)) + [record("cutoff", daysBefore: 42, load: 100)])
        check(boundary.sampleCount == 6 && boundary.ratio != nil, "42-day cutoff is inclusive")

        let insufficient = SessionLoadComparison(run: current, history: Array(six.prefix(5)))
        check(insufficient.currentLoad == 280 && insufficient.typicalLoad == nil && insufficient.ratio == nil,
              "five samples preserve current load without inventing baseline")
        check(insufficient.currentFraction == nil && insufficient.typicalFraction == nil,
              "insufficient history draws no comparison bars")
        check(insufficient.context.contains("5 次") && insufficient.context.contains("6 次"), "short history explains missing comparison")
        for value: Double? in [nil, .nan, .infinity, -1] {
            let unavailable = SessionLoadComparison(run: record("bad", load: value), history: six)
            check(unavailable.currentLoad == nil && unavailable.ratio == nil && unavailable.currentFraction == nil,
                  "invalid current values do not reach comparison or geometry")
        }
        let partial = SessionLoadComparison(run: record("partial", complete: false), history: six)
        check(partial.currentLoad == nil && partial.ratio == nil, "incomplete load is not treated as complete session load")
        let estimated = SessionLoadComparison(run: record("estimated", estimated: true), history: six)
        check(estimated.note.contains("年龄估算"), "estimated heart reference remains explicit")
        check(!comparison.note.contains("年龄估算"), "measured reference is not relabelled as estimated")
        check(comparison.note.contains("不是体能或恢复评分"), "comparison never becomes a fitness or recovery score")
        for value in [96.0, 100, 104] {
            let similar = SessionLoadComparison(run: record("similar", load: value), history: six)
            check(similar.headline == "本次接近近期典型值", "rounded 1.0 multiplier cannot claim higher or lower load")
        }
        let lower = SessionLoadComparison(run: record("lower", load: 50), history: six)
        near(lower.currentFraction, 0.5, "lower current load uses reference as bar maximum")
        near(lower.typicalFraction, 1, "reference maximum is visible when current load is lower")
        let zero = SessionLoadComparison(run: record("zero", load: 0), history: six)
        near(zero.ratio, 0, "valid zero load remains zero")
        near(zero.currentFraction, 0, "zero load bar is not missing")
        let tiny = SessionLoadComparison(run: record("tiny", load: 1), history: six)
        check(tiny.headline.contains("低于") && !tiny.headline.contains("0.0"), "positive tiny load is not rounded into false zero")
        let zeroHistory = (0..<6).map { record("zero-\($0)", daysBefore: Double($0 + 1), load: 0) }
        let zeroReference = SessionLoadComparison(run: current, history: zeroHistory)
        check(zeroReference.typicalLoad == nil && zeroReference.ratio == nil, "zero reference cannot create infinite multiplier")
        let enormousHistory = (0..<6).map { record("huge-\($0)", daysBefore: Double($0 + 1), load: .greatestFiniteMagnitude) }
        let overflow = SessionLoadComparison(run: current, history: enormousHistory)
        check(overflow.ratio == nil && overflow.currentFraction == nil, "median overflow cannot reach chart geometry")
    }
}
