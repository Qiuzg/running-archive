import Foundation

// Only operating-system IO is replaced. ArchiveStore and ArchiveRequestPool
// are compiled from the production files by test-ios-detail-loading.sh.
struct AIRecoveryContext {}

@MainActor final class DetailReadGate {
    private var continuation: CheckedContinuation<Void, Error>?
    private(set) var started = false
    private(set) var cancellations = 0
    let ignoresCancellation: Bool
    init(ignoresCancellation: Bool = false) { self.ignoresCancellation = ignoresCancellation }
    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation = $0; started = true }
        } onCancel: {
            Task { @MainActor in
                self.cancellations += 1
                if !self.ignoresCancellation { self.finish(.failure(CancellationError())) }
            }
        }
    }
    func release() { finish(.success(())) }
    private func finish(_ result: Result<Void, Error>) {
        let pending = continuation; continuation = nil
        pending?.resume(with: result)
    }
}

@MainActor final class HealthKitService {
    static var latest: HealthKitService?
    var workouts: [String: ExportWorkout] = [:]
    var distances: [String: [ExportRawSample]] = [:]
    var previews: [WorkoutPreview] = []
    var exportGates: [String: [DetailReadGate]] = [:]
    var payloadGates: [String: DetailReadGate] = [:]
    var routeGates: [String: DetailReadGate] = [:]
    var exportErrors: Set<String> = []
    var distanceErrors: Set<String> = []
    var exportCounts: [String: Int] = [:]
    var distanceCounts: [String: Int] = [:]
    var payloadCounts: [String: Int] = [:]
    init() { Self.latest = self }
    func exportWorkout(id: String) async throws -> ExportWorkout {
        exportCounts[id, default: 0] += 1
        let snapshot = workouts[id], fails = exportErrors.contains(id)
        if var gates = exportGates[id], !gates.isEmpty {
            let gate = gates.removeFirst(); exportGates[id] = gates
            try await gate.wait()
        }
        if fails { throw CocoaError(.fileReadUnknown) }
        guard let snapshot else { throw LocalArchiveError.workoutUnavailable }
        return snapshot
    }
    func distanceSamples(forWorkoutID id: String) async throws -> [ExportRawSample] {
        distanceCounts[id, default: 0] += 1
        if distanceErrors.contains(id) { throw CocoaError(.fileReadUnknown) }
        return distances[id] ?? []
    }
    func payload(forWorkoutID id: String) async throws -> WorkoutPayload? {
        payloadCounts[id, default: 0] += 1
        let snapshot = workouts[id].map(ActivityDetailLoadingTests.payload)
        if let gate = payloadGates.removeValue(forKey: id) { try await gate.wait() }
        return snapshot
    }
    func requestAuthorization(includeExportMetrics: Bool = false, includeHeartRateProfile: Bool = false,
                              includeTrainingContext: Bool = false) async throws {}
    func runningWorkoutPreviews() async throws -> [WorkoutPreview] { previews }
    func routePoints(forWorkoutID id: String) async throws -> [RoutePointPayload]? {
        let snapshot = workouts[id]?.points
        if let gate = routeGates.removeValue(forKey: id) { try await gate.wait() }
        return snapshot
    }
    func heartRateProfile() async -> AnalysisHeartRateProfile {
        AnalysisHeartRateProfile(age: 40, preferredZones: nil, ageStatus: "fixture", zoneStatus: "fixture", fetchedAt: .now)
    }
    func trainingContext(now: Date, calendar: Calendar, days: Int) async -> AIRecoveryContext { AIRecoveryContext() }
    func exportReferences(start: Date, end: Date) async throws -> ExportReferenceData { ExportReferenceData() }
}

final class ModelContainer: @unchecked Sendable { let disk = DetailDiskFixture() }
final class ModelContext {
    let container: ModelContainer
    init(_ container: ModelContainer) { self.container = container }
}

actor DetailDiskFixture {
    struct MetricEntry { let value: WorkoutMetricPresentation; let date: Date }
    struct PayloadEntry { let value: WorkoutPayload; let date: Date }
    var metricEntries: [String: MetricEntry] = [:]
    var payloadEntries: [String: PayloadEntry] = [:]
    var invalidated: [String: Date] = [:]
    var routes: [String: ArchiveRouteSummary] = [:]
    var snapshot: ArchiveOverviewSnapshot?
    var presentationSaves = 0
    var invalidationCalls = 0
    var metricsGate: DetailReadGate?

    func seed(payload: WorkoutPayload, metrics: WorkoutMetricPresentation, date: Date = .now) {
        payloadEntries[payload.id] = PayloadEntry(value: payload, date: date)
        metricEntries[payload.id] = MetricEntry(value: metrics, date: date)
    }
    func setMetricsGate(_ gate: DetailReadGate?) { metricsGate = gate }
    func metricsEntry(id: String, newerThan cutoff: Date?) async throws -> (metrics: WorkoutMetricPresentation, cachedAt: Date)? {
        let entry = metricEntries[id], marker = invalidated[id]
        if let gate = metricsGate { metricsGate = nil; try await gate.wait() }
        guard let entry, cutoff == nil || entry.date >= cutoff!, marker == nil || entry.date >= marker! else { return nil }
        return (entry.value, entry.date)
    }
    func payloadEntry(id: String, newerThan cutoff: Date?) -> (payload: WorkoutPayload, cachedAt: Date)? {
        guard let entry = payloadEntries[id], cutoff == nil || entry.date >= cutoff!,
              invalidated[id] == nil || entry.date >= invalidated[id]! else { return nil }
        return (entry.value, entry.date)
    }
    func savePayload(_ payload: WorkoutPayload, started: Date) {
        guard invalidated[payload.id] == nil || started >= invalidated[payload.id]! else { return }
        payloadEntries[payload.id] = PayloadEntry(value: payload, date: .now)
    }
    func saveMetrics(_ metrics: WorkoutMetricPresentation, id: String, started: Date) {
        guard invalidated[id] == nil || started >= invalidated[id]! else { return }
        metricEntries[id] = MetricEntry(value: metrics, date: .now)
    }
    func savePresentation(payload: WorkoutPayload, metrics: WorkoutMetricPresentation, started: Date) {
        presentationSaves += 1
        savePayload(payload, started: started); saveMetrics(metrics, id: payload.id, started: started)
    }
    func invalidate(_ id: String, at date: Date) {
        invalidationCalls += 1
        invalidated[id] = max(date, invalidated[id] ?? .distantPast)
    }
    func overview() -> ArchiveOverviewSnapshot? { snapshot }
    func saveOverview(_ value: ArchiveOverviewSnapshot) { snapshot = value }
    func saveRoute(id: String, summary: ArchiveRouteSummary?) { routes[id] = summary }
    func allRoutes() -> [ArchiveRouteSummary] { Array(routes.values) }
    func counts() -> (saves: Int, invalidations: Int) { (presentationSaves, invalidationCalls) }
    var pruneCalls = 0
    var prunedActiveIDs: Set<String> = []
    func prune(activeWorkoutIDs: Set<String>) {
        pruneCalls += 1
        prunedActiveIDs = activeWorkoutIDs
        payloadEntries = payloadEntries.filter { activeWorkoutIDs.contains($0.key) }
        metricEntries = metricEntries.filter { activeWorkoutIDs.contains($0.key) }
        routes = routes.filter { activeWorkoutIDs.contains($0.key) }
        invalidated = invalidated.filter { activeWorkoutIDs.contains($0.key) }
    }
}

final class HealthArchiveCache: @unchecked Sendable {
    let disk: DetailDiskFixture
    init(modelContainer: ModelContainer) { disk = modelContainer.disk }
    func configure() async {}
    func overview() async throws -> ArchiveOverviewSnapshot? { await disk.overview() }
    func save(overview: ArchiveOverviewSnapshot) async throws { await disk.saveOverview(overview) }
    func metricsEntry(id: String, newerThan cutoff: Date?) async throws -> (metrics: WorkoutMetricPresentation, cachedAt: Date)? {
        try await disk.metricsEntry(id: id, newerThan: cutoff)
    }
    func metrics(id: String, newerThan cutoff: Date?) async throws -> WorkoutMetricPresentation? {
        try await metricsEntry(id: id, newerThan: cutoff)?.metrics
    }
    func workoutPayloadEntry(id: String, newerThan cutoff: Date? = nil) async throws -> (payload: WorkoutPayload, cachedAt: Date)? {
        await disk.payloadEntry(id: id, newerThan: cutoff)
    }
    func workoutPayload(id: String, newerThan cutoff: Date? = nil) async throws -> WorkoutPayload? {
        try await workoutPayloadEntry(id: id, newerThan: cutoff)?.payload
    }
    func save(payload: WorkoutPayload, readStartedAt: Date = .now) async throws { await disk.savePayload(payload, started: readStartedAt) }
    func save(metrics: WorkoutMetricPresentation, id: String, readStartedAt: Date = .now) async throws {
        await disk.saveMetrics(metrics, id: id, started: readStartedAt)
    }
    func savePresentation(payload: WorkoutPayload, metrics: WorkoutMetricPresentation, readStartedAt: Date) async throws {
        await disk.savePresentation(payload: payload, metrics: metrics, started: readStartedAt)
    }
    func invalidatePresentation(id: String, at date: Date) async throws { await disk.invalidate(id, at: date) }
    func saveRoute(id: String, summary: ArchiveRouteSummary?) async throws { await disk.saveRoute(id: id, summary: summary) }
    func allRouteSummaries() async throws -> [ArchiveRouteSummary] { await disk.allRoutes() }
    func scannedRouteIDs() async throws -> Set<String> { Set(await disk.allRoutes().map(\.id)) }
    func prune(activeWorkoutIDs: Set<String>) async throws { await disk.prune(activeWorkoutIDs: activeWorkoutIDs) }
}

@main @MainActor struct ActivityDetailLoadingTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !value() { fatalError("FAIL: " + message) }
    }
    static func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(5)
        while !condition(), Date.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        check(condition(), "controlled IO gate was reached before timeout")
    }
    static func workout(_ id: String, date: Date = .now.addingTimeInterval(-3600), heart: Double = 140,
                        points: [RoutePointPayload] = [],
                        issues: [String: String] = [:]) -> ExportWorkout {
        let duration = 500.0
        var samples = stride(from: 0.0, to: duration, by: 5).map {
            ExportRawSample(metric: "running_speed", start: date.addingTimeInterval($0), end: date.addingTimeInterval($0 + 5),
                value: 5, unit: "m/s", source: "Fixture", sourceBundle: "fixture", deviceKey: "watch")
        }
        samples.append(ExportRawSample(metric: "heart_rate", start: date, end: date.addingTimeInterval(duration),
            value: heart, unit: "bpm", source: "Fixture", sourceBundle: "fixture", deviceKey: "watch"))
        return ExportWorkout(uuid: id, start: date, end: date.addingTimeInterval(duration), distanceKm: 2.5,
            duration: duration, heartRate: heart, maxHeartRate: heart, power: nil, cadence: nil, energyKcal: nil,
            elevationGain: nil, indoor: false, source: "Fixture", sourceBundle: "fixture", device: "Watch",
            points: points, samples: samples, intervals: [], readIssues: issues)
    }
    static func payload(_ workout: ExportWorkout) -> WorkoutPayload {
        WorkoutPayload(id: workout.uuid, name: "Fixture", startDate: workout.start, distanceKm: workout.distanceKm ?? 0,
            durationSeconds: workout.duration, city: "", avgHeartRate: workout.heartRate.map { Int($0) },
            maxHeartRate: workout.maxHeartRate.map { Int($0) }, avgCadence: nil, avgPower: nil,
            routePoints: workout.points, heartRateSamples: [], runningSpeedSamples: [], intervals: workout.intervals)
    }
    static func preview(_ workout: ExportWorkout) -> WorkoutPreview {
        WorkoutPreview(id: workout.uuid, date: workout.start, distanceKm: workout.distanceKm ?? 0, duration: workout.duration,
            avgHeartRate: workout.heartRate.map { Int($0) }, maxHeartRate: workout.maxHeartRate.map { Int($0) }, avgPower: nil,
            endDate: workout.end)
    }
    static func fixture(_ id: String = "fixture", container: ModelContainer? = nil,
                        date: Date = .now.addingTimeInterval(-3600)) async -> (ArchiveStore, HealthKitService, ModelContainer) {
        let store = ArchiveStore(), health = HealthKitService.latest!, disk = container ?? ModelContainer()
        let run = workout(id, date: date)
        health.workouts[id] = run; health.previews = [preview(run)]
        store.activities = [ArchiveActivity(preview: preview(run))]
        await store.configureCache(ModelContext(disk))
        return (store, health, disk)
    }
    static func isCancelled<Value>(_ task: Task<Value, Error>) async -> Bool {
        do { _ = try await task.value; return false }
        catch is CancellationError { return true }
        catch { return false }
    }
    static func coalescing() async throws {
        let (store, health, container) = await fixture("shared")
        let gate = DetailReadGate()
        health.exportGates["shared"] = [gate]
        var enteredSecond = false
        let first = Task { try await store.activityPresentation(id: "shared") }
        let second = Task { enteredSecond = true; return try await store.activityPresentation(id: "shared") }
        try await waitUntil { gate.started && enteredSecond }
        check(health.exportCounts["shared"] == 1, "two detail callers share one native workout query")
        gate.release()
        let a = try await first.value, b = try await second.value
        check(a.1.kilometerSplits?.rows.count == b.1.kilometerSplits?.rows.count, "shared detail callers receive the same complete presentation")
        check(health.distanceCounts["shared"] == 1, "two detail callers share one native distance query")
        let saves = await container.disk.counts()
        check(saves.saves == 1, "shared detail operation persists a presentation once")
        _ = try await store.activityPresentation(id: "shared")
        _ = try await store.exportWorkout(id: "shared")
        check(health.exportCounts["shared"] == 1, "warm detail and analysis exports reuse native data")
        check(health.distanceCounts["shared"] == 1, "warm detail navigation does not reload distance samples")
        store.expireRawWorkoutForTest(id: "shared", at: .now.addingTimeInterval(-121))
        _ = try await store.exportWorkout(id: "shared")
        check(health.exportCounts["shared"] == 2, "the raw sample reuse window expires after two minutes")

        let (mixed, mixedHealth, _) = await fixture("mixed")
        let mixedGate = DetailReadGate()
        mixedHealth.exportGates["mixed"] = [mixedGate]
        var analysisEntered = false
        let detail = Task { try await mixed.activityPresentation(id: "mixed") }
        let analysis = Task { analysisEntered = true; return try await mixed.exportWorkout(id: "mixed") }
        try await waitUntil { mixedGate.started && analysisEntered }
        check(mixedHealth.exportCounts["mixed"] == 1, "detail and training-analysis consumers coalesce the same raw query")
        mixedGate.release()
        _ = try await detail.value; _ = try await analysis.value
    }
    static func independentCancellation() async throws {
        let (store, health, _) = await fixture("cancel-one")
        let gate = DetailReadGate()
        health.exportGates["cancel-one"] = [gate]
        var secondEntered = false
        let first = Task { try await store.activityPresentation(id: "cancel-one") }
        let second = Task { secondEntered = true; return try await store.activityPresentation(id: "cancel-one") }
        try await waitUntil { gate.started && secondEntered }
        first.cancel()
        let cancelled = await isCancelled(first)
        check(cancelled, "a cancelled detail caller stops promptly while native IO is blocked")
        check(gate.cancellations == 0, "cancelling one waiter preserves another waiter's native query")
        gate.release()
        _ = try await second.value
        check(health.exportCounts["cancel-one"] == 1, "the remaining detail waiter finishes without a second query")

        let (all, allHealth, _) = await fixture("cancel-all")
        let allGate = DetailReadGate()
        allHealth.exportGates["cancel-all"] = [allGate]
        var otherEntered = false
        let one = Task { try await all.activityPresentation(id: "cancel-all") }
        let other = Task { otherEntered = true; return try await all.activityPresentation(id: "cancel-all") }
        try await waitUntil { allGate.started && otherEntered }
        one.cancel(); other.cancel()
        let cancelledOne = await isCancelled(one), cancelledOther = await isCancelled(other)
        check(cancelledOne && cancelledOther, "all cancelled waiters receive cancellation")
        try await waitUntil { allGate.cancellations > 0 }
        check(allGate.cancellations == 1, "the native query is cancelled when its last waiter leaves")
        _ = try await all.activityPresentation(id: "cancel-all")
        check(allHealth.exportCounts["cancel-all"] == 2, "a later visit starts a clean request after all waiters cancel")

        let (mixed, mixedHealth, _) = await fixture("cancel-detail")
        let mixedGate = DetailReadGate()
        mixedHealth.exportGates["cancel-detail"] = [mixedGate]
        var analysisEntered = false
        let detail = Task { try await mixed.activityPresentation(id: "cancel-detail") }
        let analysis = Task { analysisEntered = true; return try await mixed.exportWorkout(id: "cancel-detail") }
        try await waitUntil { mixedGate.started && analysisEntered }
        detail.cancel()
        let detailCancelled = await isCancelled(detail)
        check(detailCancelled, "closing detail cancels its outer presentation waiter")
        check(mixedGate.cancellations == 0, "closing detail preserves the independently waiting analysis consumer")
        mixedGate.release()
        _ = try await analysis.value
        check(mixedHealth.exportCounts["cancel-detail"] == 1, "analysis completes from the original shared native read after detail closes")
    }
    static func cacheValidity() async throws {
        let (warm, health, container) = await fixture("cache")
        _ = try await warm.activityPresentation(id: "cache")
        let run = health.workouts["cache"]!
        var updated = WorkoutMetricPresentation(workout: run)
        updated.energy = 222
        let diskTime = Date.now.addingTimeInterval(-5 * 3600)
        await container.disk.seed(payload: payload(run), metrics: updated, date: diskTime)
        warm.expirePresentationForTest(id: "cache", at: .now.addingTimeInterval(-7 * 3600))
        let refreshed = await warm.cachedActivityPresentation(id: "cache")
        check(refreshed.1?.energy == 222, "an expired memory presentation reloads the valid disk result")
        check(warm.presentationDateForTest(id: "cache") == diskTime, "restoring disk data preserves its actual age rather than renewing its TTL")
        check(health.exportCounts["cache"] == 1, "valid disk restoration does not reread HealthKit")

        let staleContainer = ModelContainer()
        await staleContainer.disk.seed(payload: payload(run), metrics: updated, date: .now.addingTimeInterval(-7 * 3600))
        let (stale, staleHealth, _) = await fixture("cache", container: staleContainer, date: run.start)
        let staleResult = await stale.cachedActivityPresentation(id: "cache")
        check(staleResult.1 == nil, "recent-workout disk presentations older than six hours are rejected")
        _ = try await stale.activityPresentation(id: "cache")
        check(staleHealth.exportCounts["cache"] == 1, "expired disk data triggers one fresh native read")

        let historicDate = Date.now.addingTimeInterval(-30 * 86400), historical = workout("history", date: historicDate)
        let historyContainer = ModelContainer()
        await historyContainer.disk.seed(payload: payload(historical), metrics: WorkoutMetricPresentation(workout: historical),
            date: .now.addingTimeInterval(-10 * 86400))
        let (history, historyHealth, _) = await fixture("history", container: historyContainer, date: historicDate)
        _ = try await history.activityPresentation(id: "history")
        check(historyHealth.exportCounts["history"] == nil, "old workouts retain valid historical disk caches")

        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(updated)) as! [String: Any]
        var splits = object["kilometerSplits"] as! [String: Any]
        splits["version"] = ActivityKilometerSplits.currentVersion - 1
        object["kilometerSplits"] = splits
        let legacyMetrics = try JSONDecoder().decode(WorkoutMetricPresentation.self,
            from: JSONSerialization.data(withJSONObject: object))
        let oldContainer = ModelContainer()
        await oldContainer.disk.seed(payload: payload(run), metrics: legacyMetrics)
        let (old, oldHealth, _) = await fixture("cache", container: oldContainer, date: run.start)
        let oldCache = await old.cachedActivityPresentation(id: "cache")
        check(oldCache.1 == nil, "old kilometer algorithm versions cannot satisfy a detail cache hit")
        let rebuilt = try await old.activityPresentation(id: "cache")
        check(rebuilt.1.isCurrentPresentation && oldHealth.exportCounts["cache"] == 1, "old detail versions rebuild once from native data")
    }
    static func retryAndPartialReads() async throws {
        let (store, health, container) = await fixture("retry")
        health.exportErrors.insert("retry")
        do { _ = try await store.activityPresentation(id: "retry"); check(false, "native failure must propagate") }
        catch { check(!(error is CancellationError), "native IO failure remains distinct from cancellation") }
        health.exportErrors.remove("retry")
        _ = try await store.activityPresentation(id: "retry")
        check(health.exportCounts["retry"] == 2, "native failure does not poison a later retry")
        let saved = await container.disk.counts()
        check(saved.saves == 1, "only the successful retry persists a presentation")

        let (partial, partialHealth, partialDisk) = await fixture("partial")
        let original = partialHealth.workouts["partial"]!
        partialHealth.workouts["partial"] = workout("partial", date: original.start, issues: ["running_power": "temporary failure"])
        _ = try await partial.activityPresentation(id: "partial")
        let partialSaves = await partialDisk.disk.counts()
        check(partialSaves.saves == 0, "a partially failed native read is not persisted as complete")
        let partialCache = await partial.cachedActivityPresentation(id: "partial")
        check(partialCache.1 == nil, "partial metrics do not become a warm-memory cache hit")
        partialHealth.workouts["partial"] = original
        _ = try await partial.activityPresentation(id: "partial")
        check(partialHealth.exportCounts["partial"] == 2, "partial native data is reread when the user retries")
        let completedSaves = await partialDisk.disk.counts()
        check(completedSaves.saves == 1, "a recovered complete result is persisted")

        let (distance, distanceHealth, distanceDisk) = await fixture("distance-error")
        distanceHealth.distanceErrors.insert("distance-error")
        _ = try await distance.activityPresentation(id: "distance-error")
        let distanceFailedSaves = await distanceDisk.disk.counts()
        check(distanceFailedSaves.saves == 0, "distance-query failures cannot permanently cache absent kilometer data")
        distanceHealth.distanceErrors.remove("distance-error")
        _ = try await distance.activityPresentation(id: "distance-error")
        check(distanceHealth.distanceCounts["distance-error"] == 2, "distance read is retried after failure")
        check(distanceHealth.exportCounts["distance-error"] == 1, "distance-only failure can reuse the complete raw workout read")
    }
    static func explicitInvalidation() async throws {
        let (store, health, container) = await fixture("force")
        _ = try await store.activityPresentation(id: "force")
        _ = try await store.activityPresentation(id: "force", force: true)
        check(health.exportCounts["force"] == 2 && health.distanceCounts["force"] == 2,
              "explicit retry bypasses both raw and derived caches")
        await store.finishInvalidationsForTest()
        let calls = await container.disk.counts()
        check(calls.invalidations == 1, "explicit retry records a persistent cache invalidation")

        let original = health.workouts["force"]!
        let revised = workout("force", date: original.start, heart: 165)
        health.workouts["force"] = revised
        health.previews = [preview(revised)]
        await store.load(force: true, authorize: false, scanRoutes: false)
        let afterSummary = try await store.activityPresentation(id: "force")
        check(health.exportCounts["force"] == 3 && afterSummary.1.averages[.heartRate] == 165,
              "changed HealthKit summaries invalidate their existing detail presentation")
        store.healthDataDidChange()
        _ = try await store.activityPresentation(id: "force")
        check(health.exportCounts["force"] == 4, "a health-data notification invalidates recent derived and raw caches")

        health.workouts["force"] = workout("force", date: original.start, issues: ["running_power": "temporarily unavailable"])
        _ = try await store.activityPresentation(id: "force", force: true)
        await store.finishInvalidationsForTest()
        let (cold, coldHealth, _) = await fixture("force", container: container, date: original.start)
        let coldCache = await cold.cachedActivityPresentation(id: "force")
        check(coldCache.1 == nil, "an invalidation survives relaunch after a failed or partial replacement")
        _ = try await cold.activityPresentation(id: "force")
        check(coldHealth.exportCounts["force"] == 1, "a cold store does not revive the invalidated old disk presentation")
    }
    static func generationRaces() async throws {
        let (store, health, container) = await fixture("generation")
        let oldGate = DetailReadGate(ignoresCancellation: true)
        health.exportGates["generation"] = [oldGate]
        let old = Task { try await store.activityPresentation(id: "generation") }
        try await waitUntil { oldGate.started }
        let original = health.workouts["generation"]!
        health.workouts["generation"] = workout("generation", date: original.start, heart: 170)
        let current = try await store.activityPresentation(id: "generation", force: true)
        check(current.1.averages[.heartRate] == 170, "a new generation finishes independently of an older blocked native read")
        oldGate.release()
        let cancelled = await isCancelled(old)
        check(cancelled, "a superseded native response is rejected after it eventually finishes")
        let cached = await store.cachedActivityPresentation(id: "generation")
        check(cached.1?.averages[.heartRate] == 170, "an old response cannot replace the newer in-memory result")
        let diskPayload = await container.disk.payloadEntry(id: "generation", newerThan: nil)
        check(diskPayload?.payload.avgHeartRate == 170, "an old response cannot replace the newer persisted payload")
        check(store.activities.first?.avgHeartRate == 170, "an old response cannot revert enriched activity summaries")

        let diskContainer = ModelContainer(), oldRun = workout("disk-race")
        await diskContainer.disk.seed(payload: payload(oldRun), metrics: WorkoutMetricPresentation(workout: oldRun))
        let (diskStore, diskHealth, _) = await fixture("disk-race", container: diskContainer, date: oldRun.start)
        let diskGate = DetailReadGate(ignoresCancellation: true)
        await diskContainer.disk.setMetricsGate(diskGate)
        let diskOld = Task { try await diskStore.activityPresentation(id: "disk-race") }
        try await waitUntil { diskGate.started }
        diskHealth.workouts["disk-race"] = workout("disk-race", date: oldRun.start, heart: 180)
        _ = try await diskStore.activityPresentation(id: "disk-race", force: true)
        diskGate.release()
        let diskCancelled = await isCancelled(diskOld)
        check(diskCancelled, "a delayed old disk-cache hit is rejected after invalidation")
        let newDiskCache = await diskStore.cachedActivityPresentation(id: "disk-race")
        check(newDiskCache.1?.averages[.heartRate] == 180, "stale disk restoration cannot overwrite a newer generation")

        let (routeStore, routeHealth, routeContainer) = await fixture("route-race")
        let routeGate = DetailReadGate(ignoresCancellation: true)
        routeHealth.payloadGates["route-race"] = routeGate
        let routeOld = Task { try await routeStore.routeDetail(id: "route-race") }
        try await waitUntil { routeGate.started }
        let routeRun = routeHealth.workouts["route-race"]!
        routeHealth.workouts["route-race"] = workout("route-race", date: routeRun.start, heart: 175)
        _ = try await routeStore.activityPresentation(id: "route-race", force: true)
        routeGate.release()
        let routeCancelled = await isCancelled(routeOld)
        check(routeCancelled, "a late routeDetail payload is rejected after a newer generation finishes")
        let routePayload = await routeContainer.disk.payloadEntry(id: "route-race", newerThan: nil)
        check(routePayload?.payload.avgHeartRate == 175 && routeStore.activities.first?.avgHeartRate == 175,
              "late routeDetail data cannot overwrite current summaries or disk payloads")

        let (fullStore, fullHealth, _) = await fixture("full-route-race")
        let fullRun = fullHealth.workouts["full-route-race"]!
        let fullPoints = [
            RoutePointPayload(timestamp: fullRun.start, latitude: 0, longitude: 0, altitude: 0, speedMps: nil),
            RoutePointPayload(timestamp: fullRun.end, latitude: 0, longitude: 0.01, altitude: 0, speedMps: nil)
        ]
        fullHealth.workouts["full-route-race"] = workout("full-route-race", date: fullRun.start, points: fullPoints)
        let fullGate = DetailReadGate(ignoresCancellation: true)
        fullHealth.routeGates["full-route-race"] = fullGate
        let fullOld = Task { try await fullStore.fullRoutePoints(id: "full-route-race") }
        try await waitUntil { fullGate.started }
        fullStore.invalidateActivityPresentation(id: "full-route-race")
        fullGate.release()
        let fullCancelled = await isCancelled(fullOld)
        check(fullCancelled, "a late raw-route response cannot escape a superseded generation")
    }
    static func cachePruningAndBounds() async throws {
        let (store, health, container) = await fixture("prune")
        let stale = workout("deleted", date: .now.addingTimeInterval(-86400))
        await container.disk.seed(payload: payload(stale), metrics: WorkoutMetricPresentation(workout: stale))
        await container.disk.saveRoute(id: "deleted", summary: ArchiveRouteSummary(
            id: "deleted", name: "stale", city: "", distanceKm: 2.5, elevationGain: 0, previewCoordinates: []))
        health.previews = [preview(health.workouts["prune"]!)]
        await store.load(force: true, authorize: false, scanRoutes: false)
        let firstPrune = await container.disk.pruneCalls
        check(firstPrune == 1, "a successful load prunes cache rows for workouts no longer in HealthKit")
        let deletedPayload = await container.disk.payloadEntry(id: "deleted", newerThan: nil)
        check(deletedPayload == nil, "deleted workout payloads do not survive the next load")
        let deletedMetrics = try await container.disk.metricsEntry(id: "deleted", newerThan: nil)
        check(deletedMetrics == nil, "deleted workout metrics do not survive the next load")
        let deletedRoutes = await container.disk.allRoutes()
        check(deletedRoutes.isEmpty, "deleted workout route previews do not survive the next load")
        await store.load(force: true, authorize: false, scanRoutes: false)
        let unchangedPrune = await container.disk.pruneCalls
        check(unchangedPrune == 1, "an unchanged active set does not rescan the cache")
        let second = workout("second", date: .now.addingTimeInterval(-7200))
        health.workouts["second"] = second
        health.previews.append(preview(second))
        await store.load(force: true, authorize: false, scanRoutes: false)
        let changedPrune = await container.disk.pruneCalls
        check(changedPrune == 2, "a changed active set runs another prune pass")

        for index in 0..<30 {
            let run = workout("bound-\(index)", date: .now.addingTimeInterval(-3600 - Double(index)))
            health.workouts[run.uuid] = run
            health.previews.append(preview(run))
        }
        await store.load(force: true, authorize: false, scanRoutes: false)
        for index in 0..<30 { _ = try await store.activityPresentation(id: "bound-\(index)") }
        let counts = store.memoryCacheCountsForTest()
        check(counts.detail <= 12, "detail memory cache is bounded")
        check(counts.metrics <= 24, "metrics memory cache is bounded")
        health.previews = [preview(health.workouts["prune"]!)]
        await store.load(force: true, authorize: false, scanRoutes: false)
        let remaining = store.memoryCacheIDsForTest()
        check(remaining.detail.isEmpty && remaining.metrics.isEmpty,
              "removing workouts releases their bounded memory entries")

        let retainedRun = health.workouts["prune"]!
        await container.disk.seed(payload: payload(retainedRun), metrics: WorkoutMetricPresentation(workout: retainedRun))
        let prunesBeforeEmpty = await container.disk.pruneCalls
        health.previews = []
        await store.load(force: true, authorize: false, scanRoutes: false)
        let prunesAfterEmpty = await container.disk.pruneCalls
        check(prunesAfterEmpty == prunesBeforeEmpty,
              "an empty HealthKit result with existing activities does not wipe cached payloads")
        let retained = await container.disk.payloadEntry(id: "prune", newerThan: nil)
        check(retained != nil, "an empty or permission-limited read keeps the last known payload")
    }
    static func main() async throws {
        try await coalescing()
        try await independentCancellation()
        try await cacheValidity()
        try await retryAndPartialReads()
        try await explicitInvalidation()
        try await generationRaces()
        try await cachePruningAndBounds()
        print("Activity detail loading: \(checks) checks passed")
    }
}
