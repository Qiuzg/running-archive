import CoreLocation
import Foundation
import SwiftData

enum LocalArchiveError: LocalizedError {
    case workoutUnavailable
    case imageRenderFailed
    case mapRenderFailed
    case mapTilesIncomplete(Int)
    case routeUnavailable
    case cartoConfigurationMissing

    var errorDescription: String? {
        switch self {
        case .workoutUnavailable: return "无法从 Apple Health 读取这条跑步"
        case .imageRenderFailed: return "分享图片生成失败"
        case .mapRenderFailed: return "地图未完整加载，请检查网络或切换地图源后重试"
        case .mapTilesIncomplete(let count): return "地图有 \(count) 张瓦片未加载，未生成不完整图片；请重试或切换地图源"
        case .routeUnavailable: return "这条跑步没有可用的路线，无法生成路线分享图"
        case .cartoConfigurationMissing: return "Leaflet 的 CARTO API Key 未配置，无法生成正确的地图风格"
        }
    }
}

@MainActor
final class ArchiveStore: ObservableObject {
    @Published var summary: ArchiveSummary? { didSet { refreshParticipation() } }
    @Published var routes: [ArchiveRouteSummary] = []
    @Published var activities: [ArchiveActivity] = [] { didSet { refreshParticipation() } }
    @Published private(set) var statisticsActivities: [ArchiveActivity] = []
    @Published private(set) var analysisActivities: [ArchiveActivity] = []
    @Published private(set) var statisticsSummary: ArchiveSummary?
    private var statisticsExcluded: Set<String> = []
    private var analysisExcluded: Set<String> = []
    private var recordsExcluded: Set<String> = []

    func setParticipation(statisticsExcluded: Set<String>, analysisExcluded: Set<String>, recordsExcluded: Set<String>) {
        guard self.statisticsExcluded != statisticsExcluded || self.analysisExcluded != analysisExcluded || self.recordsExcluded != recordsExcluded else { return }
        self.statisticsExcluded = statisticsExcluded
        self.analysisExcluded = analysisExcluded
        self.recordsExcluded = recordsExcluded
        refreshParticipation()
    }
    private func refreshParticipation() {
        statisticsActivities = activities.filter { !statisticsExcluded.contains($0.id) }
        analysisActivities = activities.filter { !analysisExcluded.contains($0.id) }
        guard !statisticsExcluded.isEmpty || !recordsExcluded.isEmpty else { statisticsSummary = summary; return }
        let year = Calendar.current.component(.year, from: .now)
        let races = statisticsActivities.filter { $0.kind == .race }
        func fastest(_ range: ClosedRange<Double>) -> ArchiveActivity? {
            activities.filter { !recordsExcluded.contains($0.id) && range.contains($0.distanceKm) && Calendar.current.component(.hour, from: $0.date) < 12 }
                .min { TrainingFormat.seconds($0.duration) < TrainingFormat.seconds($1.duration) }
        }
        statisticsSummary = ArchiveSummary(totalDistanceKm: statisticsActivities.reduce(0) { $0 + $1.distanceKm },
            yearlyDistanceKm: statisticsActivities.filter { Calendar.current.component(.year, from: $0.date) == year }.reduce(0) { $0 + $1.distanceKm },
            marathonPb: fastest(41...44)?.duration, marathonPbName: nil,
            halfMarathonPb: fastest(20...23)?.duration, halfMarathonPbName: nil,
            raceCount: races.count, marathonCount: races.filter { (41...44).contains($0.distanceKm) }.count)
    }
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var routeScanStatus: String?

    private let health = HealthKitService()
    private var syncPreviewSnapshot: (date: Date, previews: [WorkoutPreview])?
    private var cache: HealthArchiveCache?
    private var cachePreparation: Task<Void, Never>?
    private var metricsCache: [String: WorkoutMetricPresentation] = [:]
    private var presentationDates: [String: Date] = [:]
    private var rawWorkouts: [String: (date: Date, workout: ExportWorkout)] = [:]
    private let workoutReads = ArchiveRequestPool<String, ExportWorkout>()
    private let distanceReads = ArchiveRequestPool<String, [ExportRawSample]>()
    private let presentationReads = ArchiveRequestPool<String, (ArchiveRouteDetail, WorkoutMetricPresentation)>()
    private var invalidatedPresentations: Set<String> = []
    private var presentationVersions: [String: UUID] = [:]
    private var invalidationTasks: [String: Task<Void, Never>] = [:]
    private var detailCache: [String: ArchiveRouteDetail] = [:]
    private var detailCacheOrder: [String] = []
    private var metricsCacheOrder: [String] = []
    private let detailCacheLimit = 12
    private let metricsCacheLimit = 24
    private var lastPrunedActiveIDs: Set<String>?
    private var routeLookup: [String: ArchiveRouteSummary] = [:]
    private var routeScanTask: Task<Void, Never>?
    private var heartRateProfileValue: AnalysisHeartRateProfile?


    func configureCache(_ context: ModelContext) async {
        if let cachePreparation { await cachePreparation.value; return }
        let container = context.container
        let preparation = Task { @MainActor in
            let cache = await Task.detached(priority: .userInitiated) { HealthArchiveCache(modelContainer: container) }.value
            await cache.configure()
            self.cache = cache
            for id in self.invalidatedPresentations { try? await cache.invalidatePresentation(id: id, at: .now) }
            if let snapshot = try? await cache.overview(), self.activities.isEmpty {
                self.activities = snapshot.activities
                self.summary = snapshot.summary
            }
            if let routes = try? await cache.allRouteSummaries() {
                let ids = Set(self.activities.map(\.id))
                self.setRoutes(self.orderedRoutes(routes.filter { ids.contains($0.id) }))
            }
        }
        cachePreparation = preparation
        await preparation.value
    }

    func load(force: Bool = false, authorize: Bool = true, scanRoutes: Bool = true) async {
        if isLoading || (!force && summary != nil && !activities.isEmpty) { return }
        isLoading = true
        errorMessage = nil
        do {
            if authorize && !UserDefaults.standard.bool(forKey: "healthReadAuthorization-v3") {
                try await health.requestAuthorization(includeExportMetrics: true)
                UserDefaults.standard.set(true, forKey: "healthReadAuthorization-v3")
            }
            let previews = try await health.runningWorkoutPreviews()
            syncPreviewSnapshot = (.now, previews)
            let marathonPB = fastest(in: previews, distance: 41...44)
            let halfPB = fastest(in: previews, distance: 20...23)
            let pbIDs = Set([marathonPB?.id, halfPB?.id].compactMap { $0 })

            let nextActivities = previews.map { ArchiveActivity(preview: $0, isPb: pbIDs.contains($0.id)) }
            let previous = Dictionary(uniqueKeysWithValues: activities.map { ($0.id, $0) })
            let activeIDs = Set(nextActivities.map(\.id))
            for activity in nextActivities where previous[activity.id] != nil && previous[activity.id]?.workoutSummarySignature != activity.workoutSummarySignature {
                invalidateActivityPresentation(id: activity.id)
            }
            for id in Set(detailCache.keys).union(metricsCache.keys).union(rawWorkouts.keys).subtracting(activeIDs) {
                invalidateActivityPresentation(id: id)
                invalidatedPresentations.remove(id)
            }
            activities = nextActivities
            summary = makeSummary(previews: previews, marathonPB: marathonPB, halfPB: halfPB)
            await persistOverview()

            if let cache {
                // An empty preview list can also mean revoked/limited read access.
                // Only prune when the read is non-empty or there was nothing to lose.
                if lastPrunedActiveIDs != activeIDs, !activeIDs.isEmpty || previous.isEmpty,
                   (try? await cache.prune(activeWorkoutIDs: activeIDs)) != nil {
                    lastPrunedActiveIDs = activeIDs
                }
                setRoutes(orderedRoutes(try await cache.allRouteSummaries().filter { activeIDs.contains($0.id) }))
            }
            isLoading = false
            if scanRoutes { startRouteScan(for: activities) }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func routeDetail(id: String) async throws -> ArchiveRouteDetail {
        let key = readKey(id: id), startedAt = Date.now
        await invalidationTasks[id]?.value
        try requireCurrent(key, id: id)
        if let detail = detailCache[id], presentationCutoff(id: id).map({ (presentationDates[id] ?? .distantPast) >= $0 }) ?? true {
            touchDetailCache(id)
            return detail
        }

        let activity = activities.first { $0.id == id }
        let recentCutoff = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .distantPast
        let cacheCutoff = (activity?.date ?? .distantPast) > recentCutoff
            ? Date.now.addingTimeInterval(-6 * 60 * 60)
            : nil
        let payload: WorkoutPayload
        if !invalidatedPresentations.contains(id), let cached = try await cache?.workoutPayload(id: id, newerThan: cacheCutoff),
           cached.runningSpeedSamples != nil {
            payload = cached
        } else {
            guard let loaded = try await health.payload(forWorkoutID: id) else {
                throw LocalArchiveError.workoutUnavailable
            }
            payload = loaded
            try requireCurrent(key, id: id)
            try await cache?.save(payload: loaded, readStartedAt: startedAt)
        }

        try requireCurrent(key, id: id)
        return try await cacheDetail(payload: payload, expectedKey: key)
    }

    func cachedActivityPresentation(id: String) async -> (ArchiveRouteDetail?, WorkoutMetricPresentation?) {
        let key = readKey(id: id)
        await invalidationTasks[id]?.value
        guard !Task.isCancelled, key == readKey(id: id) else { return (activityRoutePreview(id: id), nil) }
        let cutoff = presentationCutoff(id: id)
        if let cutoff, (presentationDates[id] ?? .distantPast) < cutoff {
            setCachedMetrics(nil, id: id); setCachedDetail(nil, id: id)
        }
        touchMetricsCache(id)
        var metrics = metricsCache[id]
        if metrics == nil, !invalidatedPresentations.contains(id) {
            let saved = try? await cache?.metricsEntry(id: id, newerThan: cutoff)
            guard !Task.isCancelled, key == readKey(id: id) else { return (activityRoutePreview(id: id), nil) }
            metrics = saved?.metrics
            if let saved { presentationDates[id] = saved.cachedAt }
        }
        // Old chart caches predate independent kilometer splits; rebuild once from HealthKit.
        if metrics?.isCurrentPresentation != true { metrics = nil }
        setCachedMetrics(metrics, id: id)
        if detailCache[id] == nil, !invalidatedPresentations.contains(id),
           let saved = try? await cache?.workoutPayloadEntry(id: id, newerThan: cutoff) {
            guard !Task.isCancelled, key == readKey(id: id) else { return (activityRoutePreview(id: id), nil) }
            let payload = saved.payload, name = activities.first { $0.id == id }?.name ?? saved.payload.name
            let detail = await Task.detached(priority: .userInitiated) { Self.makeDetail(payload: payload, name: name) }.value
            guard !Task.isCancelled, key == readKey(id: id) else { return (activityRoutePreview(id: id), nil) }
            setCachedDetail(detail, id: id)
            if presentationDates[id] == nil { presentationDates[id] = saved.cachedAt }
        }
        if let detail = detailCache[id] {
            touchDetailCache(id)
            return (detail, metrics)
        }
        return (activityRoutePreview(id: id), metrics)
    }

    /// Read one set of native data for the map, all five charts, and running-form facts.
    func activityPresentation(id: String, force: Bool = false) async throws -> (ArchiveRouteDetail, WorkoutMetricPresentation) {
        if force { invalidateActivityPresentation(id: id) }
        let key = readKey(id: id)
        return try await presentationReads.value(for: key) { [self] in
            let result = try await buildActivityPresentation(id: id)
            guard key == readKey(id: id) else { throw CancellationError() }
            return result
        }
    }

    private func buildActivityPresentation(id: String) async throws -> (ArchiveRouteDetail, WorkoutMetricPresentation) {
        let key = readKey(id: id), startedAt = Date.now
        let cached = await cachedActivityPresentation(id: id)
        try requireCurrent(key, id: id)
        if let route = detailCache[id], let metrics = cached.1 {
            touchDetailCache(id)
            return (route, metrics)
        }
        async let distances = readDetailDistances(id: id)
        var workout = try await exportWorkout(id: id)
        let distanceResult = try await distances
        workout.distanceSamples = distanceResult.samples
        if let issue = distanceResult.issue { workout.readIssues["walking_running_distance"] = issue }
        let snapshot = workout
        let metrics = await Task.detached(priority: .userInitiated) { WorkoutMetricPresentation(workout: snapshot) }.value
        try Task.checkCancellation()
        guard key == readKey(id: id) else { throw CancellationError() }
        let activity = activities.first { $0.id == id }
        func samples(_ metric: ExportMetric) -> [MetricSamplePayload] {
            (metrics.series[metric] ?? []).map { MetricSamplePayload(elapsedSeconds: $0.seconds, value: $0.value) }
        }
        var routePoints = workout.points
        if workout.readIssues["gps"] != nil, let saved = try? await cache?.workoutPayload(id: id) { routePoints = saved.routePoints }
        try requireCurrent(key, id: id)
        let payload = WorkoutPayload(id: id, name: activity?.name ?? "户外跑步", startDate: workout.start,
            distanceKm: workout.distanceKm ?? activity?.distanceKm ?? 0, durationSeconds: workout.duration,
            city: activity?.city ?? "", avgHeartRate: workout.heartRate.map { Int($0.rounded()) },
            maxHeartRate: workout.maxHeartRate.map { Int($0.rounded()) }, avgCadence: workout.cadence,
            avgPower: workout.power,
            routePoints: routePoints,
            heartRateSamples: samples(.heartRate),
            runningSpeedSamples: samples(.speed), intervals: workout.intervals,
            elevationGainM: workout.elevationGain)
        // Transient/partial HealthKit reads must be retried, rather than becoming permanent missing charts.
        if workout.readIssues.isEmpty {
            try? await cache?.savePresentation(payload: payload, metrics: metrics, readStartedAt: startedAt)
        }
        try requireCurrent(key, id: id)
        if workout.readIssues.isEmpty {
            setCachedMetrics(metrics, id: id)
            presentationDates[id] = .now
            invalidatedPresentations.remove(id)
        } else { setCachedMetrics(nil, id: id) }
        return (try await cacheDetail(payload: payload, persistRoute: workout.readIssues["gps"] == nil, expectedKey: key), metrics)
    }

    func activityRoutePreview(id: String) -> ArchiveRouteDetail? {
        if let detail = detailCache[id] {
            touchDetailCache(id)
            return detail
        }
        guard let route = routeLookup[id] else { return nil }
        return ArchiveRouteDetail(id: route.id, name: route.name, city: route.city,
            distanceKm: route.distanceKm, elevationGain: route.elevationGain,
            previewCoordinates: route.previewCoordinates, coordinates: route.previewCoordinates,
            elevations: [], timeSeries: nil)
    }

    private func readDetailDistances(id: String) async throws -> (samples: [ExportRawSample], issue: String?) {
        do {
            let samples = try await distanceReads.value(for: readKey(id: id)) { [health] in
                try await health.distanceSamples(forWorkoutID: id)
            }
            return (samples, nil)
        } catch is CancellationError { throw CancellationError() }
        catch { return ([], error.localizedDescription) }
    }

    private func readKey(id: String) -> String {
        if presentationVersions[id] == nil { presentationVersions[id] = UUID() }
        return id + "|" + presentationVersions[id]!.uuidString
    }

    private func requireCurrent(_ key: String, id: String) throws {
        try Task.checkCancellation()
        guard key == readKey(id: id) else { throw CancellationError() }
    }

    func invalidateActivityPresentation(id: String) {
        setCachedMetrics(nil, id: id); setCachedDetail(nil, id: id); presentationDates[id] = nil; rawWorkouts[id] = nil
        presentationVersions[id] = UUID()
        invalidatedPresentations.insert(id)
        let date = Date.now, previous = invalidationTasks[id], cache = cache
        invalidationTasks[id] = Task { await previous?.value; try? await cache?.invalidatePresentation(id: id, at: date) }
    }

    func healthDataDidChange() {
        syncPreviewSnapshot = nil
        let cutoff = Date.now.addingTimeInterval(-7 * 86400)
        for activity in activities where activity.date >= cutoff { invalidateActivityPresentation(id: activity.id) }
        rawWorkouts.removeAll()
    }

    private func presentationCutoff(id: String) -> Date? {
        guard let activity = activities.first(where: { $0.id == id }), activity.date > Date.now.addingTimeInterval(-7 * 86400) else { return nil }
        return Date.now.addingTimeInterval(-6 * 3600)
    }

    private func cacheDetail(payload: WorkoutPayload, persistRoute: Bool = true, expectedKey: String? = nil) async throws -> ArchiveRouteDetail {
        let id = payload.id
        let key = expectedKey ?? readKey(id: id)
        let activity = activities.first { $0.id == id }
        let name = activity?.name ?? payload.name
        let detail = await Task.detached(priority: .userInitiated) { Self.makeDetail(payload: payload, name: name) }.value
        try requireCurrent(key, id: id)
        setCachedDetail(detail, id: id)
        if presentationDates[id] == nil { presentationDates[id] = .now }
        if let index = activities.firstIndex(where: { $0.id == id }) {
            let updated = ArchiveActivity(activity: activities[index], payload: payload)
            if updated != activities[index] {
                activities[index] = updated
                await persistOverview()
            }
        }
        try requireCurrent(key, id: id)
        let route = payload.routePoints.count > 1 ? ArchiveRouteSummary(id: id, name: name,
            city: payload.city, distanceKm: payload.distanceKm, elevationGain: detail.elevationGain,
            previewCoordinates: detail.previewCoordinates) : nil
        if persistRoute { try? await cache?.saveRoute(id: id, summary: route) }
        try requireCurrent(key, id: id)
        if let route { upsertRoute(route) }
        return detail
    }

    private func persistOverview() async {
        if let summary { try? await cache?.save(overview: ArchiveOverviewSnapshot(summary: summary, activities: activities)) }
    }

    func routeSummary(id: String?) -> ArchiveRouteSummary? {
        guard let id else { return nil }
        return routeLookup[id]
    }

    /// Raw WGS-84 samples for GPX and distance efforts; never use reduced display points.
    func fullRoutePoints(id: String) async throws -> [RoutePointPayload] {
        let key = readKey(id: id)
        await invalidationTasks[id]?.value
        try requireCurrent(key, id: id)
        let activity = activities.first { $0.id == id }
        let recent = (activity?.date ?? .distantPast) > Date.now.addingTimeInterval(-7 * 86400)
        let cutoff = recent ? Date.now.addingTimeInterval(-6 * 3600) : nil
        if !invalidatedPresentations.contains(id), let payload = try await cache?.workoutPayload(id: id, newerThan: cutoff), !payload.routePoints.isEmpty {
            try requireCurrent(key, id: id)
            return payload.routePoints
        }
        guard let points = try await health.routePoints(forWorkoutID: id), points.count > 1 else {
            throw JournalError.noRoute
        }
        try requireCurrent(key, id: id)
        return points
    }

    // Reuse the just-refreshed summaries and HKWorkout lookup for auto upload.
    // The 15-minute finalization pass falls outside this short reuse window.
    func syncWorkoutPreviews() async throws -> [WorkoutPreview] {
        if let snapshot = syncPreviewSnapshot, Date.now.timeIntervalSince(snapshot.date) < 60 {
            return snapshot.previews
        }
        let previews = try await health.runningWorkoutPreviews()
        syncPreviewSnapshot = (.now, previews)
        return previews
    }

    func requestSyncAuthorization() async throws {
        syncPreviewSnapshot = nil
        try await health.requestAuthorization()
    }

    func syncWorkoutPayload(id: String) async throws -> WorkoutPayload? {
        try await health.payload(forWorkoutID: id)
    }

    func prepareAnalysisExport() async throws {
        try await health.requestAuthorization(includeExportMetrics: true)
        // Re-read native samples after newly granted permissions, even if a recent
        // permission-limited read returned no data without a HealthKit error.
        for id in Set(presentationVersions.keys).union(rawWorkouts.keys).union(metricsCache.keys) { invalidateActivityPresentation(id: id) }
        _ = try await health.runningWorkoutPreviews()
    }

    func exportWorkout(id: String) async throws -> ExportWorkout {
        let key = readKey(id: id)
        var workout: ExportWorkout
        if let saved = rawWorkouts[id], Date.now.timeIntervalSince(saved.date) < 120 {
            workout = saved.workout
        } else {
            workout = try await workoutReads.value(for: key) { [health] in try await health.exportWorkout(id: id) }
            try Task.checkCancellation()
            guard key == readKey(id: id) else { throw CancellationError() }
            if workout.readIssues.isEmpty {
                rawWorkouts[id] = (.now, workout)
                if rawWorkouts.count > 3, let oldest = rawWorkouts.min(by: { $0.value.date < $1.value.date })?.key { rawWorkouts[oldest] = nil }
            }
        }
        workout.preferredAppleHeartRateZones = heartRateProfileValue?.preferredZones
        return workout
    }

    @discardableResult
    func requestHeartRateProfileAccess() async throws -> Bool {
        guard !UserDefaults.standard.bool(forKey: "healthHeartRateProfileAuthorization-v1") else { return false }
        try await health.requestAuthorization(includeExportMetrics: true, includeHeartRateProfile: true)
        UserDefaults.standard.set(true, forKey: "healthHeartRateProfileAuthorization-v1")
        return true
    }
    func heartRateProfile() async -> AnalysisHeartRateProfile {
        let value = await health.heartRateProfile()
        heartRateProfileValue = value
        return value
    }

    @discardableResult
    func requestAIContextAccess() async throws -> Bool {
        guard !UserDefaults.standard.bool(forKey: "healthAIContextAuthorization-v1") else { return false }
        try await health.requestAuthorization(includeExportMetrics: true, includeTrainingContext: true)
        UserDefaults.standard.set(true, forKey: "healthAIContextAuthorization-v1")
        return true
    }

    func trainingContext(now: Date, calendar: Calendar, days: Int = 28) async -> AIRecoveryContext {
        await health.trainingContext(now: now, calendar: calendar, days: days)
    }

    func exportReferences(start: Date, end: Date) async throws -> ExportReferenceData {
        try await health.exportReferences(start: start, end: end)
    }

    private func startRouteScan(for activities: [ArchiveActivity]) {
        guard routeScanTask == nil else { return }
        routeScanTask = Task { [weak self] in
            guard let self else { return }
            var scanned = Set<String>()
            repeat {
                let candidates = self.activities.filter { !scanned.contains($0.id) }
                if candidates.isEmpty { break }
                scanned.formUnion(candidates.map(\.id))
                await self.warmRoutePreviews(candidates)
            } while !Task.isCancelled
            self.routeScanTask = nil
        }
    }

    private func warmRoutePreviews(_ candidates: [ArchiveActivity]) async {
        guard let cache else { return }
        let cachedIDs = (try? await cache.scannedRouteIDs()) ?? []
        let pending = candidates.filter { !cachedIDs.contains($0.id) }
        guard !pending.isEmpty else { routeScanStatus = nil; return }
        let remaining = pending.count
        var completed = 0
        var batch: [ArchiveRouteSummary] = []
        func publishBatch() {
            let ids = Set(activities.map(\.id))
            var latest = Dictionary(uniqueKeysWithValues: routes.filter { ids.contains($0.id) }.map { ($0.id, $0) })
            for route in batch where ids.contains(route.id) { latest[route.id] = route }
            batch.removeAll()
            setRoutes(orderedRoutes(Array(latest.values)))
        }
        for activity in pending {
            if Task.isCancelled { return }
            do {
                let points = try await health.routePoints(forWorkoutID: activity.id) ?? []
                try Task.checkCancellation()
                guard activities.contains(where: { $0.id == activity.id }) else { continue }
                let summary = Self.makeRouteSummary(
                    id: activity.id,
                    name: activity.name,
                    distanceKm: activity.distanceKm,
                    points: points
                )
                let recentCutoff = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .distantPast
                let isRecent = activity.date > recentCutoff
                if summary != nil || !isRecent {
                    try await cache.saveRoute(id: activity.id, summary: summary)
                }
                if let summary { batch.append(summary) }
                completed += 1

                // Do not publish and rebuild the overview map for every HealthKit route.
                // Larger batches reduce main-thread overlay churn while preserving progress.
                if completed == 1 || completed % 16 == 0 {
                    publishBatch()
                    routeScanStatus = "正在整理 Apple Health 路线 \(completed)/\(remaining)"
                    await Task.yield()
                }
            } catch is CancellationError { return }
            catch {
                // Keep this workout unmarked so a later launch can retry it.
                completed += 1
            }
        }
        publishBatch()
        routeScanStatus = nil
    }

    private func makeSummary(
        previews: [WorkoutPreview],
        marathonPB: WorkoutPreview?,
        halfPB: WorkoutPreview?
    ) -> ArchiveSummary {
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: .now)
        let races = previews.filter { isMorningRace($0) }
        return ArchiveSummary(
            totalDistanceKm: previews.reduce(0) { $0 + $1.distanceKm },
            yearlyDistanceKm: previews.filter {
                calendar.component(.year, from: $0.date) == currentYear
            }.reduce(0) { $0 + $1.distanceKm },
            marathonPb: marathonPB.map { durationText($0.duration) },
            marathonPbName: nil,
            halfMarathonPb: halfPB.map { durationText($0.duration) },
            halfMarathonPbName: nil,
            raceCount: races.count,
            marathonCount: races.filter { 41...44 ~= $0.distanceKm }.count
        )
    }

    private func fastest(in previews: [WorkoutPreview], distance: ClosedRange<Double>) -> WorkoutPreview? {
        previews.filter { distance.contains($0.distanceKm) && isMorning($0.date) }
            .min { $0.duration < $1.duration }
    }

    private func isMorningRace(_ preview: WorkoutPreview) -> Bool {
        ((41...44 ~= preview.distanceKm) || (20...23 ~= preview.distanceKm)) && isMorning(preview.date)
    }

    private func isMorning(_ date: Date) -> Bool {
        Calendar.current.component(.hour, from: date) < 12
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    nonisolated private static func makeRouteSummary(
        id: String,
        name: String,
        distanceKm: Double,
        points: [RoutePointPayload]
    ) -> ArchiveRouteSummary? {
        guard points.count > 1 else { return nil }
        let sampled = sample(points: points, limit: 300)
        return ArchiveRouteSummary(
            id: id,
            name: name,
            city: "",
            distanceKm: distanceKm,
            elevationGain: elevationGain(points.map(\.altitude)),
            previewCoordinates: sampled.map { [$0.longitude, $0.latitude] }
        )
    }

    nonisolated private static func makeDetail(payload: WorkoutPayload, name: String) -> ArchiveRouteDetail {
        let points = payload.routePoints.sorted { $0.timestamp < $1.timestamp }
        let chartPoints = sample(points: points, limit: 480)
        let elapsed = chartPoints.map { max(0, $0.timestamp.timeIntervalSince(payload.startDate)) }
        let pace = paceValues(payload: payload, points: points, targetElapsed: elapsed)
        let heart = sample(
            items: payload.heartRateSamples.sorted { $0.elapsedSeconds < $1.elapsedSeconds },
            limit: 480
        )
        let series = ArchiveTimeSeries(
            elapsed: elapsed,
            pace: pace,
            elevation: chartPoints.map(\.altitude),
            heartRate: heart.map(\.value),
            heartRateElapsed: heart.map(\.elapsedSeconds)
        )
        return ArchiveRouteDetail(
            id: payload.id,
            name: name,
            city: payload.city,
            distanceKm: payload.distanceKm,
            elevationGain: payload.elevationGainM ?? elevationGain(points.map(\.altitude)),
            previewCoordinates: sample(points: points, limit: 300).map { [$0.longitude, $0.latitude] },
            coordinates: sample(points: points, limit: 900).map { [$0.longitude, $0.latitude] },
            elevations: points.map(\.altitude),
            timeSeries: series
        )
    }

    nonisolated private static func paceValues(
        payload: WorkoutPayload,
        points: [RoutePointPayload],
        targetElapsed: [Double]
    ) -> [Double?] {
        let routeSpeeds = rollingRouteSpeeds(
            points: points,
            workoutStart: payload.startDate,
            targetElapsed: targetElapsed
        )
        let healthSpeeds = nearestHealthSpeeds(
            samples: payload.runningSpeedSamples ?? [],
            targetElapsed: targetElapsed
        )
        let merged = zip(healthSpeeds, routeSpeeds).map { health, route in
            validRunningSpeed(health) ? health : route
        }
        return medianSmoothed(merged, radius: 2).map { speed in
            guard let speed, validRunningSpeed(speed) else { return nil }
            let minutesPerKm = 1000 / speed / 60
            return (2...30).contains(minutesPerKm) ? minutesPerKm : nil
        }
    }

    nonisolated private static func nearestHealthSpeeds(
        samples: [MetricSamplePayload],
        targetElapsed: [Double]
    ) -> [Double?] {
        let ordered = samples
            .filter { $0.elapsedSeconds.isFinite && validRunningSpeed($0.value) }
            .sorted { $0.elapsedSeconds < $1.elapsedSeconds }
        guard !ordered.isEmpty else { return Array(repeating: nil, count: targetElapsed.count) }

        var index = 0
        return targetElapsed.map { elapsed -> Double? in
            while index + 1 < ordered.count,
                  abs(ordered[index + 1].elapsedSeconds - elapsed) <= abs(ordered[index].elapsedSeconds - elapsed) {
                index += 1
            }
            let sample = ordered[index]
            return abs(sample.elapsedSeconds - elapsed) <= 30 ? sample.value : nil
        }
    }

    nonisolated private static func rollingRouteSpeeds(
        points: [RoutePointPayload],
        workoutStart: Date,
        targetElapsed: [Double]
    ) -> [Double?] {
        guard points.count > 1 else { return Array(repeating: nil, count: targetElapsed.count) }
        let elapsed = points.map { max(0, $0.timestamp.timeIntervalSince(workoutStart)) }
        var cumulative = Array(repeating: 0.0, count: points.count)
        for index in 1..<points.count {
            let seconds = elapsed[index] - elapsed[index - 1]
            let distance = routeDistanceMeters(points[index - 1], points[index])
            let plausible = seconds > 0 && seconds <= 120 && distance / seconds <= 12
            cumulative[index] = cumulative[index - 1] + (plausible ? distance : 0)
        }

        return targetElapsed.map { target -> Double? in
            let duration = elapsed.last ?? target
            var start = max(0, target - 15)
            var end = min(duration, target + 15)
            if end - start < 24 {
                if start <= 0 { end = min(duration, 30) }
                else if end >= duration { start = max(0, duration - 30) }
            }
            let lower = lowerBound(elapsed, value: start)
            let upper = min(lowerBound(elapsed, value: end), elapsed.count - 1)
            guard upper > lower else { return nil }
            let seconds = elapsed[upper] - elapsed[lower]
            guard seconds > 0 else { return nil }
            let speed = (cumulative[upper] - cumulative[lower]) / seconds
            return validRunningSpeed(speed) ? speed : nil
        }
    }

    nonisolated private static func lowerBound(_ values: [Double], value: Double) -> Int {
        var lower = 0
        var upper = values.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if values[middle] < value { lower = middle + 1 }
            else { upper = middle }
        }
        return min(lower, max(values.count - 1, 0))
    }

    nonisolated private static func medianSmoothed(_ values: [Double?], radius: Int) -> [Double?] {
        values.indices.map { index in
            guard values[index] != nil else { return nil }
            let lower = max(values.startIndex, index - radius)
            let upper = min(values.index(before: values.endIndex), index + radius)
            let window = values[lower...upper].compactMap { $0 }.sorted()
            guard !window.isEmpty else { return nil }
            return window[window.count / 2]
        }
    }

    nonisolated private static func validRunningSpeed(_ speed: Double?) -> Bool {
        guard let speed else { return false }
        return speed.isFinite && (0.4...10).contains(speed)
    }

    nonisolated private static func routeDistanceMeters(_ first: RoutePointPayload, _ second: RoutePointPayload) -> Double {
        let latitude1 = first.latitude * .pi / 180
        let latitude2 = second.latitude * .pi / 180
        let deltaLatitude = (second.latitude - first.latitude) * .pi / 180
        let deltaLongitude = (second.longitude - first.longitude) * .pi / 180
        let value = sin(deltaLatitude / 2) * sin(deltaLatitude / 2)
            + cos(latitude1) * cos(latitude2) * sin(deltaLongitude / 2) * sin(deltaLongitude / 2)
        return 6_371_000 * 2 * atan2(sqrt(value), sqrt(max(0, 1 - value)))
    }

    nonisolated private static func sample(points: [RoutePointPayload], limit: Int) -> [RoutePointPayload] {
        guard points.count > limit, limit > 1 else { return points }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<limit).map { points[Int((Double($0) * step).rounded())] }
    }

    nonisolated private static func sample<T>(items: [T], limit: Int) -> [T] {
        guard items.count > limit, limit > 1 else { return items }
        let step = Double(items.count - 1) / Double(limit - 1)
        return (0..<limit).map { items[Int((Double($0) * step).rounded())] }
    }


    private func setCachedDetail(_ detail: ArchiveRouteDetail?, id: String) {
        detailCache[id] = detail
        detailCacheOrder.removeAll { $0 == id }
        guard detail != nil else { return }
        detailCacheOrder.append(id)
        while detailCacheOrder.count > detailCacheLimit {
            detailCache.removeValue(forKey: detailCacheOrder.removeFirst())
        }
    }

    private func setCachedMetrics(_ metrics: WorkoutMetricPresentation?, id: String) {
        metricsCache[id] = metrics
        metricsCacheOrder.removeAll { $0 == id }
        guard metrics != nil else { return }
        metricsCacheOrder.append(id)
        while metricsCacheOrder.count > metricsCacheLimit {
            metricsCache.removeValue(forKey: metricsCacheOrder.removeFirst())
        }
    }

    private func touchDetailCache(_ id: String) {
        guard detailCache[id] != nil else { return }
        detailCacheOrder.removeAll { $0 == id }
        detailCacheOrder.append(id)
    }

    private func touchMetricsCache(_ id: String) {
        guard metricsCache[id] != nil else { return }
        metricsCacheOrder.removeAll { $0 == id }
        metricsCacheOrder.append(id)
    }

    nonisolated private static func elevationGain(_ values: [Double], threshold: Double = 2.0) -> Double {
        let valid = values.filter(\.isFinite)
        let n = valid.count
        guard n > 1 else { return 0 }
        let (medW, meanW) = n >= 200 ? (5, 7) : (n >= 20 ? (3, 3) : (1, 1))
        var smoothed = valid
        if medW > 1 {
            let half = medW / 2
            smoothed = (0..<n).map { i in
                let slice = smoothed[max(0, i - half)...min(n - 1, i + half)].sorted()
                return slice[slice.count / 2]
            }
        }
        if meanW > 1 {
            let half = meanW / 2
            smoothed = (0..<n).map { i in
                let slice = smoothed[max(0, i - half)...min(n - 1, i + half)]
                return slice.reduce(0, +) / Double(slice.count)
            }
        }
        var ref = smoothed[0]
        var gain = 0.0
        for value in smoothed.dropFirst() {
            if value - ref >= threshold {
                gain += value - ref
                ref = value
            } else if ref - value >= threshold {
                ref = value
            }
        }
        return (gain * 10).rounded() / 10
    }

    private func upsertRoute(_ route: ArchiveRouteSummary) {
        var updated = routes.filter { $0.id != route.id }
        updated.append(route)
        setRoutes(orderedRoutes(updated))
    }

    private func setRoutes(_ newRoutes: [ArchiveRouteSummary]) {
        routes = newRoutes
        routeLookup = Dictionary(uniqueKeysWithValues: newRoutes.map { ($0.id, $0) })
    }

    private func orderedRoutes(_ candidates: [ArchiveRouteSummary]) -> [ArchiveRouteSummary] {
        let order = Dictionary(uniqueKeysWithValues: activities.enumerated().map { ($1.id, $0) })
        return candidates.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
    }
}
