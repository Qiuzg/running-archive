import Foundation

@main
struct ActivityKilometerSplitsTests {
    static var checks = 0
    static let start = Date(timeIntervalSince1970: 1_700_000_000)

    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !value() { fatalError("FAILED: \(message)") }
    }
    static func near(_ actual: Double?, _ expected: Double, _ message: String) {
        check(actual.map { abs($0 - expected) < 0.00001 } == true, message)
    }
    static func sample(_ start: Double, _ end: Double, _ value: Double,
                       metric: ExportMetric = .speed, device: String = "watch", priority: Int = 2) -> ExportRawSample {
        ExportRawSample(metric: metric.rawValue, start: Self.start.addingTimeInterval(start),
            end: Self.start.addingTimeInterval(end), value: value, unit: metric.unit,
            source: "Fixture", sourceBundle: "fixture.only", device: device, deviceKey: device, sourcePriority: priority)
    }
    static func series(_ start: Double, _ end: Double, _ value: Double,
                       device: String = "watch", priority: Int = 2) -> [ExportRawSample] {
        stride(from: start, to: end, by: 5).map {
            sample($0, min($0 + 5, end), value, device: device, priority: priority)
        }
    }
    static func point(_ meters: Double, _ seconds: Double, speed: Double? = 5, accuracy: Double? = nil) -> RoutePointPayload {
        RoutePointPayload(timestamp: start.addingTimeInterval(seconds), latitude: 0,
            longitude: meters / 6_371_000 * 180 / .pi, altitude: 0, speedMps: speed, horizontalAccuracy: accuracy)
    }
    static func distance(_ start: Double, _ end: Double, _ meters: Double,
                         device: String = "watch", priority: Int = 2) -> ExportRawSample {
        ExportRawSample(metric: ActivityKilometerSplits.distanceMetric, start: Self.start.addingTimeInterval(start),
            end: Self.start.addingTimeInterval(end), value: meters, unit: "m", source: "Fixture",
            sourceBundle: "fixture.only", device: device, deviceKey: device, sourcePriority: priority)
    }
    static func distances(_ start: Double, _ end: Double, _ speed: Double,
                          device: String = "watch", priority: Int = 2) -> [ExportRawSample] {
        stride(from: start, to: end, by: 5).map {
            distance($0, min($0 + 5, end), (min($0 + 5, end) - $0) * speed, device: device, priority: priority)
        }
    }
    static func lap(_ index: Int, _ start: Double, _ end: Double, _ km: Double?, event: String = "lap") -> WorkoutIntervalPayload {
        WorkoutIntervalPayload(index: index, kind: "event", activityType: nil, startElapsedSeconds: start,
            endElapsedSeconds: end, durationSeconds: end - start, distanceKm: km, paceSecondsPerKm: nil,
            avgHeartRate: nil, maxHeartRate: nil, avgCadence: nil, avgPower: nil, eventType: event, label: nil)
    }
    static func workout(km: Double? = 2.5, elapsed: Double = 500, duration: Double = 500,
                        points: [RoutePointPayload] = [], samples: [ExportRawSample] = [],
                        pauses: [DateInterval] = [], issues: [String: String] = [:],
                        intervals: [WorkoutIntervalPayload] = [], distances: [ExportRawSample] = []) -> ExportWorkout {
        ExportWorkout(uuid: "kilometer-fixture", start: start, end: start.addingTimeInterval(elapsed),
            distanceKm: km, duration: duration, heartRate: 150, maxHeartRate: 180, power: nil,
            cadence: nil, energyKcal: nil, elevationGain: nil, indoor: false,
            source: "Fixture", sourceBundle: "fixture.only", device: "watch",
            points: points, samples: samples, intervals: intervals, pauses: pauses, readIssues: issues, distanceSamples: distances)
    }
    static func boundedGPSFixture() -> (points: [RoutePointPayload], km: Double) {
        var points: [RoutePointPayload] = [], meters = 0.0
        for second in 0...1000 {
            if second > 0 {
                meters += (201...237).contains(second) ? 130.12 / 37 : (501...545).contains(second) ? 0.61 / 45 : 5
            }
            if (201...236).contains(second) || (501...544).contains(second) { continue }
            let speed: Double
            switch second {
            case 200: speed = 3.754
            case 237: speed = 3.997
            case 500: speed = 0.2
            case 545: speed = 0.405
            default: speed = 5
            }
            points.append(point(meters, Double(second), speed: speed, accuracy: -1))
        }
        return (points, meters / 1000)
    }
    static func replacing(_ point: RoutePointPayload, speed: Double?, accuracy: Double?) -> RoutePointPayload {
        RoutePointPayload(timestamp: point.timestamp, latitude: point.latitude, longitude: point.longitude,
            altitude: point.altitude, speedMps: speed, horizontalAccuracy: accuracy)
    }

    static func main() throws {
        let gps = (0...250).map { point(Double($0) * 10, Double($0) * 2) }
        let original = ExportSplits.calculate(gps, start: start)
        let gpsWorkout = workout(points: gps, samples: series(0, 500, 7))
        let gpsResult = ActivityKilometerSplits(workout: gpsWorkout)
        check(gpsResult.source == .gps && gpsResult.rows.count == original.rows.count, "valid GPS remains the preferred source")
        for (actual, expected) in zip(gpsResult.rows, original.rows) {
            near(actual.kilometers, expected.km, "GPS distance is unchanged")
            near(actual.elapsedSeconds, expected.duration, "GPS elapsed split is unchanged")
        }
        check(gpsResult.isCurrent, "new kilometer results include compatible elapsed boundaries")
        near(gpsResult.intervals?.first?.startElapsedSeconds, original.rows.first!.start,
             "GPS kilometer boundaries preserve their real beginning")
        near(gpsResult.intervals?.last?.endElapsedSeconds, original.rows.last!.end,
             "GPS kilometer boundaries preserve the final sampled endpoint")
        let trimmedGPS = (0...240).map { point(Double($0) * 10, 10 + Double($0) * 2) }
        let trimmedResult = ActivityKilometerSplits(workout: workout(points: trimmedGPS))
        near(trimmedResult.intervals?.first?.startElapsedSeconds, 10, "unsampled workout head is not added to GPS kilometer one")
        near(trimmedResult.intervals?.last?.endElapsedSeconds, 490, "unsampled GPS tail is not stretched to the workout end")

        // Synthetic geometry reproduces the observed interval lengths and sensor
        // evidence, without embedding the real route or claiming identical results.
        let bounded = boundedGPSFixture()
        let boundedWorkout = workout(km: bounded.km, elapsed: 1000, duration: 1000, points: bounded.points)
        check(ExportSplits.calculate(bounded.points, start: start, end: boundedWorkout.end).rows.isEmpty,
              "training and export remain strict for the same 37- and 45-second GPS gaps")
        let boundedResult = ActivityKilometerSplits(workout: boundedWorkout)
        check(boundedResult.source == .gps && boundedResult.recoveredGPSGapCount == 2 && boundedResult.isPartial == false,
              "detail recovers the bounded 37-second moving and 45-second low-speed stationary gaps")
        near(boundedResult.rows.reduce(0) { $0 + $1.kilometers }, bounded.km,
             "bounded GPS recovery follows measured displacement without scaling to summary distance")
        near(boundedResult.intervals?.last?.endElapsedSeconds, 1000,
             "bounded GPS recovery preserves the real elapsed endpoint")
        check(boundedResult.intervals?.contains(where: { ($0.range?.contains(500) ?? false) && ($0.range?.contains(545) ?? false) }) == true,
              "the stationary interval remains inside the affected kilometer elapsed duration")
        let unknownMovementSpeed = bounded.points.map { sample -> RoutePointPayload in
            let elapsed = sample.timestamp.timeIntervalSince(start)
            return elapsed == 200 || elapsed == 237 ? replacing(sample, speed: nil, accuracy: nil) : sample
        }
        let neighborResult = ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000, points: unknownMovementSpeed))
        check(neighborResult.recoveredGPSGapCount == 2 && neighborResult.isPartial == false,
              "both short adjacent GPS neighborhoods can support a moving gap when native endpoint speed is unavailable")
        for quality in [Double.nan, .infinity, 100] {
            let invalidAccuracy = bounded.points.map {
                $0.timestamp.timeIntervalSince(start) == 237 ? replacing($0, speed: $0.speedMps, accuracy: quality) : $0
            }
            let rejected = ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000, points: invalidAccuracy))
            check(rejected.recoveredGPSGapCount == 0 && rejected.rows.count <= 1 && rejected.unavailableReason != nil,
                  "nonfinite or explicitly poor endpoint accuracy cannot support a gap")
        }
        for speed in [Double.nan, .infinity, 13] {
            let invalidSpeed = bounded.points.map {
                $0.timestamp.timeIntervalSince(start) == 237 ? replacing($0, speed: speed, accuracy: nil) : $0
            }
            let rejected = ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000, points: invalidSpeed))
            check(rejected.recoveredGPSGapCount == 0 && rejected.rows.count <= 1,
                  "invalid endpoint speed cannot be silently replaced by neighboring evidence")
        }
        let noStationaryEvidence = bounded.points.map {
            let elapsed = $0.timestamp.timeIntervalSince(start)
            return elapsed == 500 || elapsed == 545 ? replacing($0, speed: nil, accuracy: -1) : $0
        }
        let unsupportedStop = ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000, points: noStationaryEvidence))
        check(unsupportedStop.isPartial == true && unsupportedStop.recoveredGPSGapCount == 1,
              "nearby coordinates alone do not prove a stationary gap when surrounding motion contradicts it")
        check(unsupportedStop.rows.count == 2 && unsupportedStop.intervals!.last!.endElapsedSeconds < 500,
              "an unsupported second gap retains only complete prefix kilometers without restarting numbering afterward")
        let disagreeingSummary = ActivityKilometerSplits(workout: workout(km: bounded.km * 1.2, elapsed: 1000, duration: 1000, points: bounded.points))
        check(disagreeingSummary.rows.count <= 1 && disagreeingSummary.unavailableReason?.contains("总距离") == true,
              "a recovered whole route with a large total discrepancy cannot pass as complete")
        let measuredSpeed = series(0, 1000, bounded.km)
        check(ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000,
            points: bounded.points, samples: measuredSpeed)).source == .runningSpeed,
              "complete independent native speed data takes priority over additional GPS gap estimation")
        check(ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000,
            points: bounded.points, distances: distances(0, 1000, bounded.km))).source == .distanceSamples,
              "complete independent native distance data takes priority over GPS gap estimation")
        let measuredLaps = [lap(1, 0, 200, 1), lap(2, 200, 400, 1), lap(3, 400, 600, 1), lap(4, 600, 800, 1),
                            lap(5, 800, 1000, bounded.km - 4)]
        check(ActivityKilometerSplits(workout: workout(km: bounded.km, elapsed: 1000, duration: 1000,
            points: bounded.points, intervals: measuredLaps)).source == .nativeLaps,
              "verified native kilometer boundaries take priority over GPS recovery")
        var longPrefix: [RoutePointPayload] = (0...210).map { point(Double($0) * 5, Double($0)) }
        longPrefix.append(point(1400, 310, speed: 3.5))
        longPrefix += (311...600).map { point(1400 + Double($0 - 310) * 5, Double($0)) }
        let partialGPS = ActivityKilometerSplits(workout: workout(km: 2.85, elapsed: 600, duration: 600, points: longPrefix))
        check(partialGPS.source == .gps && partialGPS.isPartial == true && partialGPS.rows.count == 1,
              "a long unsupported gap does not erase a complete measured prefix kilometer")
        near(partialGPS.intervals?.last?.endElapsedSeconds, 200, "partial GPS never spans the unobserved gap or invents a new origin after it")
        let unsupportedEarly = [point(0, 0), point(500, 100), point(700, 200)]
        check(ActivityKilometerSplits(workout: workout(km: 0.7, elapsed: 200, duration: 200, points: unsupportedEarly)).rows.isEmpty,
              "a long gap before any complete kilometer still remains unavailable")
        let longPause = DateInterval(start: start.addingTimeInterval(100), end: start.addingTimeInterval(220))
        var pausedGPS: [RoutePointPayload] = []
        for second in 0...620 where !(101...219).contains(second) {
            let meters: Double
            if second <= 100 { meters = Double(second) * 5 }
            else if second <= 220 { meters = 500 }
            else { meters = 500 + Double(second - 220) * 5 }
            let speed: Double? = second == 100 || second == 220 ? nil : 5
            pausedGPS.append(point(meters, Double(second), speed: speed))
        }
        let verifiedPause = ActivityKilometerSplits(workout: workout(elapsed: 620, points: pausedGPS, pauses: [longPause]))
        check(verifiedPause.source == .gps && verifiedPause.recoveredGPSGapCount == 1 && verifiedPause.isPartial == false,
              "a fully verified pause supports its long GPS absence without inventing travel")
        near(verifiedPause.rows.first?.activeSeconds, 200, "verified GPS pause is removed from active pace exactly once")
        near(verifiedPause.intervals?.first?.endElapsedSeconds, 320, "verified GPS pause stays in the stored elapsed boundary")

        let brokenGPS = [point(0, 0), point(2600, 500)]
        let variable = workout(km: 2.6, points: brokenGPS, samples: series(0, 200, 4) + series(200, 500, 6) + [
            sample(0, 250, 140, metric: .heartRate), sample(250, 500, 160, metric: .heartRate)
        ])
        let recovered = ActivityKilometerSplits(workout: variable, analysis: ExportObjectiveAnalysis(workout: variable))
        check(recovered.source == .runningSpeed && recovered.rows.count == 3, "native speed recovers all kilometer rows after GPS interruption")
        near(recovered.rows[0].activeSeconds, 200 + 200.0 / 6, "boundary follows measured changing speed, not workout average")
        near(recovered.rows[1].activeSeconds, 1000.0 / 6, "second kilometer uses its own sensor interval")
        near(recovered.rows[2].kilometers, 0.6, "partial final kilometer is retained")
        near(recovered.rows[2].activeSeconds, 100, "partial final kilometer keeps its own time")
        near(recovered.rows[0].heartRate, 140, "heart rate follows the split boundary")
        near(recovered.rows[1].heartRate, 158, "heart rate is duration weighted within the split")
        near(recovered.intervals?.first?.endElapsedSeconds, 200 + 200.0 / 6,
             "speed-derived kilometer stores its measured local boundary")
        near(recovered.intervals?[1].startElapsedSeconds, recovered.intervals?[0].endElapsedSeconds ?? -1,
             "adjacent speed kilometers share an exact boundary")
        near(recovered.intervals?.last?.distanceKm, 0.6, "the selected tail retains its actual partial distance")
        check(ExportSplits.calculate(brokenGPS, start: start).rows.isEmpty, "detail recovery does not alter global GPS split rules")

        let pause = DateInterval(start: start.addingTimeInterval(100), end: start.addingTimeInterval(160))
        let paused = workout(elapsed: 560, points: [point(0, 0), point(2500, 560)],
            samples: series(0, 100, 5) + series(160, 560, 5), pauses: [pause, pause])
        let pausedResult = ActivityKilometerSplits(workout: paused)
        check(pausedResult.source == .runningSpeed, "a verified long pause does not require speed samples during the pause")
        near(pausedResult.rows[0].elapsedSeconds, 260, "elapsed split contains the pause once")
        near(pausedResult.rows[0].activeSeconds, 200, "active split removes the verified pause")
        near(pausedResult.rows.reduce(0) { $0 + ($1.activeSeconds ?? 0) }, 500, "all active time is retained")
        near(pausedResult.intervals?.first?.endElapsedSeconds, 260,
             "selected kilometer time boundaries include the pause rather than using active seconds")
        check(pausedResult.rows.allSatisfy { $0.heartRate == nil }, "summary heart rate is not copied into unmeasured kilometer rows")

        let missingPause = workout(elapsed: 560, samples: series(0, 560, 2500.0 / 560))
        let unknownTimer = ActivityKilometerSplits(workout: missingPause)
        check(unknownTimer.source == .runningSpeed && unknownTimer.rows.allSatisfy { $0.activeSeconds == nil },
              "unknown pause timing keeps independently measured elapsed kilometers without inventing active time")
        near(unknownTimer.rows.first?.elapsedSeconds, 224, "unknown timer speed kilometers use full elapsed sensor intervals")
        let inconsistentPause = workout(samples: series(0, 500, 5), pauses: [pause])
        let inconsistentTimer = ActivityKilometerSplits(workout: inconsistentPause)
        check(inconsistentTimer.rows.allSatisfy { $0.activeSeconds == nil } && inconsistentTimer.rows.count == 3,
              "unreconciled pause events are not subtracted from complete elapsed sensor coverage")
        near(inconsistentTimer.rows.first?.elapsedSeconds, 200, "an untrusted pause cannot shift an otherwise measured elapsed boundary")

        for samples in [series(0, 200, 5) + series(201, 500, 5), series(1, 500, 5), series(0, 499, 5)] {
            check(ActivityKilometerSplits(workout: workout(samples: samples)).rows.isEmpty,
                  "even a short uncovered active interval must not be bridged")
        }
        check(ActivityKilometerSplits(workout: workout(samples: series(0, 500, 4))).rows.isEmpty,
              "sensor distance must agree with the workout distance")
        check(ActivityKilometerSplits(workout: workout(km: nil, samples: series(0, 500, 5))).rows.isEmpty,
              "missing total distance cannot validate a speed fallback")
        check(ActivityKilometerSplits(workout: workout(samples: series(0, 500, 5), issues: ["running_speed": "failed"])).rows.isEmpty,
              "failed speed read cannot be treated as complete")
        check(ActivityKilometerSplits(workout: workout(samples: [sample(0, 1, 13)] + series(1, 500, 5))).rows.isEmpty,
              "implausible speed spikes are rejected even when total distance agrees")
        check(ActivityKilometerSplits(workout: workout(samples: series(0, 500, 5) + [sample(250, 251, .nan)])).rows.isEmpty,
              "invalid readings in the selected series prevent fallback")

        let unknown = series(0, 500, 5).map {
            ExportRawSample(metric: "running_speed", start: $0.start, end: $0.end, value: 5, unit: "m/s")
        }
        check(ActivityKilometerSplits(workout: workout(samples: unknown)).rows.isEmpty, "unidentified speed source is rejected")
        let wrongUnit = series(0, 500, 5).map {
            ExportRawSample(metric: "running_speed", start: $0.start, end: $0.end, value: 5,
                unit: "km/h", sourceBundle: "fixture.only", device: "watch")
        }
        check(ActivityKilometerSplits(workout: workout(samples: wrongUnit)).rows.isEmpty, "incorrect native speed units are rejected")
        let duplicateSources = workout(km: 2.6, samples: series(0, 300, 4) + series(200, 500, 6)
            + series(0, 500, 8, device: "phone", priority: 0))
        let deduplicated = ActivityKilometerSplits(workout: duplicateSources)
        near(deduplicated.rows.first?.activeSeconds, 200 + 200.0 / 6, "overlapping source samples are neither summed nor mixed")

        let densePoints = stride(from: 0.0, to: 500, by: 5).map { sample($0, $0, 5) }
        check(ActivityKilometerSplits(workout: workout(samples: densePoints)).source == .runningSpeed,
              "continuous native point measurements use the existing bounded support intervals")
        check(ActivityKilometerSplits(workout: workout(samples: [sample(0, 0, 5), sample(490, 490, 5)])).rows.isEmpty,
              "sparse instantaneous readings do not bridge gaps")
        let short = ActivityKilometerSplits(workout: workout(km: 0.5, elapsed: 100, duration: 100, samples: series(0, 100, 5)))
        check(short.rows.count == 1, "runs under one kilometer retain a partial row")
        near(short.rows.first?.kilometers, 0.5, "short-run distance is not rounded to a kilometer")
        let finish = ActivityKilometerSplits(workout: workout(km: 2, samples: series(0, 400, 5) + series(400, 500, 0)))
        near(finish.rows.last?.activeSeconds, 300, "recorded stationary finish remains in the final split")
        check(ActivityKilometerSplits(workout: workout(samples: [sample(0, 500, 5)])).rows.isEmpty,
              "one whole-workout average speed cannot determine actual kilometer splits")
        check(ActivityKilometerSplits(workout: workout(samples: [sample(0, 31, 5)] + series(31, 500, 5))).rows.isEmpty,
              "a coarse native interval over 30 seconds cannot hide unknown pace changes")
        check(ActivityKilometerSplits(workout: workout(samples: [sample(0, 30, 5)] + series(30, 500, 5))).source == .runningSpeed,
              "continuous native intervals at the 30-second limit remain usable")

        let device = WorkoutIntervalPayload(index: 1, kind: "segment", activityType: nil, startElapsedSeconds: 0,
            endElapsedSeconds: 500, durationSeconds: 500, distanceKm: 2.5, paceSecondsPerKm: 200,
            avgHeartRate: 150, maxHeartRate: 180, avgCadence: nil, avgPower: nil, eventType: nil, label: nil)
        check(ActivityKilometerSplits(workout: workout(intervals: [device])).source == .unavailable,
              "device segment distance and average pace are never fabricated into kilometer splits")
        check(ActivityKilometerSplits(workout: workout(points: brokenGPS)).source == .unavailable,
              "GPS speeds and summary duration do not substitute for a native running-speed series")

        // Distance quantities expanded from a condensed HealthKit sample retain
        // their individual increments and boundaries, even without running_speed.
        let increments = distances(0, 200, 4) + distances(200, 500, 6)
        let distanceWorkout = workout(km: 2.6, samples: [sample(0, 500, 145, metric: .heartRate)], distances: increments)
        let measured = ActivityKilometerSplits(workout: distanceWorkout)
        check(measured.source == .distanceSamples && measured.rows.count == 3, "native distance increments recover kilometer rows without speed or GPS")
        near(measured.rows[0].activeSeconds, 200 + 200.0 / 6, "distance boundary follows local changing increments")
        near(measured.rows[1].activeSeconds, 1000.0 / 6, "second measured kilometer has its own duration")
        near(measured.rows[2].kilometers, 0.6, "measured distance keeps the partial kilometer")
        near(measured.rows[0].heartRate, 145, "measured split heart rate comes from its own sampled interval")
        let unknownDistanceTimer = ActivityKilometerSplits(workout: workout(elapsed: 560,
            distances: distances(0, 560, 2500.0 / 560)))
        check(unknownDistanceTimer.source == .distanceSamples && unknownDistanceTimer.rows.allSatisfy { $0.activeSeconds == nil },
              "independent continuous distance intervals retain elapsed kilometers when pause events cannot be verified")
        near(unknownDistanceTimer.rows.first?.elapsedSeconds, 224, "unknown distance timer does not shorten the measured elapsed interval")
        let inconsistentDistanceTimer = ActivityKilometerSplits(workout: workout(pauses: [pause], distances: distances(0, 500, 5)))
        near(inconsistentDistanceTimer.rows.first?.elapsedSeconds, 200,
             "inconsistent pause records are not subtracted from complete native distance quantities")
        check(inconsistentDistanceTimer.rows.allSatisfy { $0.activeSeconds == nil }, "distance timer uncertainty remains explicit on every row")
        check(measured.sourceIdentity == increments[0].sourceKey && measured.sourceLabel == increments[0].sourceLabel,
              "measured distance keeps source provenance in the cached presentation")
        let encodedMeasured = try JSONDecoder().decode(ActivityKilometerSplits.self, from: JSONEncoder().encode(measured))
        check(encodedMeasured.source == .distanceSamples && encodedMeasured.sourceIdentity == measured.sourceIdentity,
              "native distance provenance survives cache serialization")
        let incrementsAreNotCounters = ActivityKilometerSplits(workout: workout(km: 0.3, elapsed: 45, duration: 45,
            distances: [distance(0, 15, 50), distance(15, 30, 100), distance(30, 45, 150)]))
        check(incrementsAreNotCounters.rows.count == 1, "distance values are summed increments rather than differences of counters")
        near(incrementsAreNotCounters.rows[0].kilometers, 0.3, "cumulative quantity sample values are not cumulatively differenced")
        let duplicates = ActivityKilometerSplits(workout: workout(km: 2.6, distances: increments + [increments[0]]))
        near(duplicates.rows.first?.activeSeconds, measured.rows[0].activeSeconds!, "exact duplicate distance samples count once")
        let twoSources = ActivityKilometerSplits(workout: workout(km: 2.6, distances: increments
            + distances(0, 300, 6, device: "phone", priority: 0) + distances(300, 500, 4, device: "phone", priority: 0)))
        near(twoSources.rows.first?.activeSeconds, measured.rows[0].activeSeconds!, "overlapping devices use one complete source without summing")
        check(twoSources.sourceIdentity == increments[0].sourceKey, "workout-device source priority is retained")
        let mixedOnly = distances(0, 200, 4) + distances(200, 500, 6, device: "phone", priority: 0)
        check(ActivityKilometerSplits(workout: workout(km: 2.6, distances: mixedOnly)).rows.isEmpty,
              "two incomplete devices cannot be joined to manufacture complete distance")
        for invalid in [distances(1, 500, 5), distances(0, 499, 5), distances(0, 200, 5) + distances(201, 500, 5)] {
            check(ActivityKilometerSplits(workout: workout(distances: invalid)).rows.isEmpty,
                  "unmeasured active start, finish, and interior gaps cannot be filled")
        }
        check(ActivityKilometerSplits(workout: workout(distances: [distance(0, 500, 2500)])).rows.isEmpty,
              "one aggregate distance sample cannot manufacture kilometer pace changes")
        check(ActivityKilometerSplits(workout: workout(distances: [distance(0, 300, 1500)] + distances(300, 500, 5))).rows.isEmpty,
              "a kilometer boundary inside a coarse native distance interval is not guessed")
        let coarseEndpoints = ActivityKilometerSplits(workout: workout(km: 2.5,
            distances: [distance(0, 100, 500), distance(100, 200, 500), distance(200, 400, 1000), distance(400, 500, 500)]))
        check(coarseEndpoints.source == .distanceSamples && coarseEndpoints.rows.count == 3,
              "coarse distance quantities are usable when kilometer boundaries coincide with measured endpoints")
        near(coarseEndpoints.rows[0].activeSeconds, 200, "coarse endpoint uses its recorded time without uniform-pace fabrication")
        near(coarseEndpoints.rows[2].kilometers, 0.5, "one coarse partial tail has a known distance and duration")
        near(coarseEndpoints.intervals?[1].startElapsedSeconds, 200, "native distance endpoint starts the next selected kilometer")
        near(coarseEndpoints.intervals?.last?.endElapsedSeconds, 500, "distance-derived partial tail ends at the actual workout end")
        let oneKilometer = ActivityKilometerSplits(workout: workout(km: 1, elapsed: 300, duration: 300,
            distances: [distance(0, 300, 1000)]))
        check(oneKilometer.rows.count == 1, "a measured exact one-kilometer workout has one known split without inferred internal boundaries")
        check(ActivityKilometerSplits(workout: workout(distances: distances(0, 500, 4))).rows.isEmpty,
              "distance source total must reconcile with the workout")
        check(ActivityKilometerSplits(workout: workout(km: nil, distances: distances(0, 500, 5))).rows.isEmpty,
              "distance fallback needs an independent workout total")
        check(ActivityKilometerSplits(workout: workout(distances: distances(0, 500, 5) + [distance(10, 15, 30)])).rows.isEmpty,
              "conflicting overlapping distance increments are not clipped or summed")
        check(ActivityKilometerSplits(workout: workout(distances: [distance(0, 0, 20)] + distances(1, 500, 5))).rows.isEmpty,
              "instantaneous increments cannot be spread across unmeasured time")
        check(ActivityKilometerSplits(workout: workout(distances: distances(0, 500, 5) + [distance(500, 500, 20)])).rows.isEmpty,
              "positive instantaneous finish quantities are not silently discarded inside distance tolerance")
        check(ActivityKilometerSplits(workout: workout(distances: [distance(-1, 4, 25)] + distances(4, 500, 5))).rows.isEmpty,
              "cumulative quantities crossing workout bounds are not proportionally guessed")
        check(ActivityKilometerSplits(workout: workout(issues: [ActivityKilometerSplits.distanceMetric: "failed"], distances: distances(0, 500, 5))).rows.isEmpty,
              "a partial failed native distance read remains retryable")
        let noDistanceSource = increments.map { ExportRawSample(metric: $0.metric, start: $0.start, end: $0.end, value: $0.value, unit: "m") }
        check(ActivityKilometerSplits(workout: workout(km: 2.6, distances: noDistanceSource)).rows.isEmpty,
              "anonymous distance samples are not treated as a reliable single sensor")
        let wrongDistanceUnit = increments.map { ExportRawSample(metric: $0.metric, start: $0.start, end: $0.end, value: $0.value,
            unit: "km", sourceBundle: "fixture.only", device: "watch") }
        check(ActivityKilometerSplits(workout: workout(km: 2.6, distances: wrongDistanceUnit)).rows.isEmpty,
              "distance fallback validates meter units")
        check(ActivityKilometerSplits(workout: workout(distances: distances(0, 500, 5) + [distance(200, 201, .nan)])).rows.isEmpty,
              "invalid readings invalidate their selected distance source")
        let longPauseDistance = ActivityKilometerSplits(workout: workout(elapsed: 560, pauses: [pause],
            distances: distances(0, 100, 5) + distances(160, 560, 5)))
        near(longPauseDistance.rows.first?.activeSeconds, 200, "known long pause gaps do not require distance increments")
        near(longPauseDistance.rows.first?.elapsedSeconds, 260, "distance split preserves paused elapsed time")
        let edgePause = DateInterval(start: start.addingTimeInterval(100), end: start.addingTimeInterval(110))
        let crossingPause = ActivityKilometerSplits(workout: workout(elapsed: 510, pauses: [edgePause],
            distances: distances(0, 95, 5) + [distance(95, 115, 50)] + distances(115, 510, 5)))
        near(crossingPause.rows.first?.activeSeconds, 200, "short measured increments spanning a known pause allocate distance only over active time")
        check(ActivityKilometerSplits(workout: workout(elapsed: 560, pauses: [pause],
            distances: distances(0, 100, 5) + [distance(100, 105, 1)] + distances(160, 560, 5))).rows.isEmpty,
              "positive distance entirely within a pause is contradictory")
        let distanceStationary = ActivityKilometerSplits(workout: workout(km: 2,
            distances: distances(0, 400, 5) + distances(400, 500, 0)))
        near(distanceStationary.rows.last?.activeSeconds, 300, "measured zero-distance finish stays in the last kilometer")

        let lapWorkout = workout(km: 2.5, elapsed: 600, duration: 600,
            intervals: [lap(1, 0, 300, 1), lap(2, 300, 500, 1), lap(3, 500, 600, 0.5)])
        let native = ActivityKilometerSplits(workout: lapWorkout)
        check(native.source == .nativeLaps && native.rows.count == 3, "verified native one-kilometer laps are retained")
        near(native.rows[0].activeSeconds, 300, "native lap duration is not averaged across the workout")
        near(native.rows[2].kilometers, 0.5, "native measured final partial lap remains partial")
        let unknownNativeTimer = ActivityKilometerSplits(workout: workout(elapsed: 560,
            intervals: [lap(1, 0, 200, 1), lap(2, 200, 400, 1), lap(3, 400, 560, 0.5)]))
        check(unknownNativeTimer.source == .nativeLaps && unknownNativeTimer.rows.allSatisfy { $0.activeSeconds == nil },
              "verified native kilometer boundaries do not require invented active timing")
        near(unknownNativeTimer.rows.last?.elapsedSeconds, 160, "unknown native timer keeps each actual lap duration")
        check(ActivityKilometerSplits(workout: workout(elapsed: 560,
            intervals: [lap(1, 0, 200, 1), lap(2, 201, 400, 1), lap(3, 400, 560, 0.5)])).rows.isEmpty,
              "unverified time gaps between laps are not declared pauses")
        let oldLapWorkout = workout(km: 2, intervals: [lap(1, 300, 300, 1), lap(2, 500, 500, 1)])
        let legacyLaps = ActivityKilometerSplits(workout: oldLapWorkout)
        check(legacyLaps.source == .nativeLaps && legacyLaps.rows.count == 2, "legacy zero-duration lap end markers use known distance and prior boundary")
        near(legacyLaps.rows[1].activeSeconds, 200, "legacy lap markers retain each measured boundary")
        near(legacyLaps.intervals?[1].startElapsedSeconds, 300, "old lap end markers recover the true next-kilometer start")
        let noFinalLap = ActivityKilometerSplits(workout: workout(km: 2.5, elapsed: 600, duration: 600,
            intervals: [lap(1, 0, 300, 1), lap(2, 300, 500, 1)]))
        check(noFinalLap.rows.count == 3, "known final kilometer boundary and workout total define one partial tail")
        near(noFinalLap.rows.last?.kilometers, 0.5, "partial tail distance is the measured total remainder")
        for invalidLaps in [
            [lap(1, 0, 200, nil), lap(2, 200, 500, nil)],
            [lap(1, 0, 200, 0.5), lap(2, 200, 500, 1)],
            [lap(1, 0, 300, 1), lap(2, 250, 500, 1)],
            [lap(1, 0, 200, 1), lap(2, 201, 500, 1)],
            [lap(1, 1, 250, 1), lap(2, 250, 500, 1)],
            [lap(1, 0, 250, 1, event: "segment"), lap(2, 250, 500, 1, event: "segment")]
        ] {
            check(ActivityKilometerSplits(workout: workout(km: 2, intervals: invalidLaps)).rows.isEmpty,
                  "unknown lengths, nonkilometer laps, overlap, gaps, and arbitrary device segments cannot replace kilometer rows")
        }
        check(ActivityKilometerSplits(workout: workout(km: 4, intervals: [lap(1, 0, 200, 1)])).rows.isEmpty,
              "one native boundary cannot manufacture several missing kilometer laps")
        let pausedLaps = ActivityKilometerSplits(workout: workout(km: 2, elapsed: 560, pauses: [pause],
            intervals: [lap(1, 0, 100, 1), lap(2, 160, 560, 1)]))
        check(pausedLaps.source == .nativeLaps, "verified pause-only spaces between native laps are accepted")
        near(pausedLaps.rows.last?.activeSeconds, 400, "native lap pause is subtracted exactly once")
        let decoded = try JSONDecoder().decode(ActivityKilometerSplits.self, from: JSONEncoder().encode(recovered))
        check(decoded.version == ActivityKilometerSplits.currentVersion && decoded.source == recovered.source,
              "cached detail split provenance and version survive encoding")
        near(decoded.rows.last?.kilometers, 0.6, "cached detail rows retain the partial kilometer")
        check(decoded.intervals == recovered.intervals && decoded.isCurrent,
              "kilometer selection boundaries survive a detail-cache roundtrip")

        let presentation = WorkoutMetricPresentation(workout: variable)
        near(presentation.elapsedSeconds, 500, "detail cache preserves actual elapsed duration independently of activity summaries")
        let presentationData = try JSONEncoder().encode(presentation)
        let restored = try JSONDecoder().decode(WorkoutMetricPresentation.self, from: presentationData)
        check(restored.isCurrentPresentation && restored.kilometerSplits?.source == .runningSpeed,
              "current detail cache preserves kilometer data and validity")
        near(restored.kilometerSplits?.rows.last?.kilometers, 0.6, "detail-cache roundtrip retains every partial kilometer")
        var legacyObject = try JSONSerialization.jsonObject(with: presentationData) as! [String: Any]
        legacyObject.removeValue(forKey: "kilometerSplits")
        legacyObject.removeValue(forKey: "deviceIntervals")
        let legacy = try JSONDecoder().decode(WorkoutMetricPresentation.self,
            from: JSONSerialization.data(withJSONObject: legacyObject))
        check(legacy.kilometerSplits == nil && legacy.deviceIntervals == nil, "pre-upgrade detail cache remains decodable")
        check(!legacy.isCurrentPresentation, "pre-upgrade cache must rebuild instead of retaining empty analysis splits for 30 days")
        near(legacy.averages[.speed], presentation.averages[.speed]!, "legacy cache decoding preserves existing chart data")
        var oldVersion = try JSONSerialization.jsonObject(with: presentationData) as! [String: Any]
        var oldSplits = oldVersion["kilometerSplits"] as! [String: Any]
        oldSplits["version"] = ActivityKilometerSplits.currentVersion - 1
        oldVersion["kilometerSplits"] = oldSplits
        let obsolete = try JSONDecoder().decode(WorkoutMetricPresentation.self,
            from: JSONSerialization.data(withJSONObject: oldVersion))
        check(!obsolete.isCurrentPresentation, "a previous kilometer algorithm version requires one cache refresh")
        var withoutBoundaries = try JSONSerialization.jsonObject(with: presentationData) as! [String: Any]
        var previousSplits = withoutBoundaries["kilometerSplits"] as! [String: Any]
        previousSplits["version"] = 2
        previousSplits.removeValue(forKey: "intervals")
        withoutBoundaries["kilometerSplits"] = previousSplits
        let previousPresentation = try JSONDecoder().decode(WorkoutMetricPresentation.self,
            from: JSONSerialization.data(withJSONObject: withoutBoundaries))
        check(previousPresentation.kilometerSplits?.intervals == nil && !previousPresentation.isCurrentPresentation,
              "v2 charts remain decodable but are rebuilt once to obtain real kilometer boundaries")
        var v3Object = try JSONSerialization.jsonObject(with: presentationData) as! [String: Any]
        var v3Splits = v3Object["kilometerSplits"] as! [String: Any]
        v3Splits["version"] = 3
        v3Splits.removeValue(forKey: "recoveredGPSGapCount"); v3Splits.removeValue(forKey: "isPartial"); v3Splits.removeValue(forKey: "unavailableReason")
        v3Object["kilometerSplits"] = v3Splits
        let v3 = try JSONDecoder().decode(WorkoutMetricPresentation.self, from: JSONSerialization.data(withJSONObject: v3Object))
        check(v3.kilometerSplits?.intervals == presentation.kilometerSplits?.intervals && !v3.isCurrentPresentation,
              "v3 boundaries remain readable but the prior unavailable GPS result is recomputed for v4")
        let recoveredCache = try JSONDecoder().decode(ActivityKilometerSplits.self, from: JSONEncoder().encode(boundedResult))
        check(recoveredCache.recoveredGPSGapCount == 2 && recoveredCache.isPartial == false && recoveredCache.isCurrent,
              "bounded GPS provenance survives detail-cache persistence")
        let partialCache = try JSONDecoder().decode(ActivityKilometerSplits.self, from: JSONEncoder().encode(partialGPS))
        check(partialCache.isPartial == true && partialCache.rows.count == 1 && partialCache.unavailableReason != nil && partialCache.isCurrent,
              "verified prefix coverage and diagnostic reason survive persistence without implying a full route")
        var malformed = presentation
        malformed.kilometerSplits?.intervals?[0] = ActivityKilometerInterval(index: 1,
            startElapsedSeconds: 0, endElapsedSeconds: 200, distanceKm: 1)
        check(!malformed.isCurrentPresentation, "inconsistent cached elapsed boundaries cannot drive a misleading kilometer selection")
        let unavailable = WorkoutMetricPresentation(workout: workout(intervals: [device]))
        let unavailableReloaded = try JSONDecoder().decode(WorkoutMetricPresentation.self,
            from: JSONEncoder().encode(unavailable))
        check(unavailableReloaded.isCurrentPresentation && unavailableReloaded.kilometerSplits?.source == .unavailable,
              "verified unavailable splits remain a valid cache and do not trigger repeated HealthKit queries")
        check(unavailableReloaded.deviceIntervals?.count == 1,
              "device records are retained independently without substituting for kilometer rows")
        print("Activity kilometer splits: \(checks) checks passed")
    }
}
