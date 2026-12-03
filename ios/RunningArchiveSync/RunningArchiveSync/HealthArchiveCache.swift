import Foundation
import SwiftData

@Model
final class CachedHealthWorkout {
    @Attribute(.unique) var workoutID: String
    @Attribute(.externalStorage) var payloadData: Data
    var cachedAt: Date

    init(workoutID: String, payloadData: Data, cachedAt: Date = .now) {
        self.workoutID = workoutID
        self.payloadData = payloadData
        self.cachedAt = cachedAt
    }
}

@Model
final class CachedHealthRoute {
    @Attribute(.unique) var workoutID: String
    @Attribute(.externalStorage) var summaryData: Data
    var hasRoute: Bool
    var cachedAt: Date

    init(workoutID: String, summaryData: Data, hasRoute: Bool, cachedAt: Date = .now) {
        self.workoutID = workoutID
        self.summaryData = summaryData
        self.hasRoute = hasRoute
        self.cachedAt = cachedAt
    }
}

/// Compact derived state; kept separately from the full, immutable HealthKit payloads.
@Model
final class CachedArchiveState {
    @Attribute(.unique) var key: String
    @Attribute(.externalStorage) var data: Data
    var cachedAt: Date

    init(key: String, data: Data, cachedAt: Date = .now) {
        self.key = key
        self.data = data
        self.cachedAt = cachedAt
    }
}

@ModelActor
actor HealthArchiveCache {
    private var context: ModelContext { modelContext }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    func configure() { modelContext.autosaveEnabled = false }

    func overview() throws -> ArchiveOverviewSnapshot? {
        guard let record = try stateRecord(key: "overview-v1") else { return nil }
        return try decoder.decode(ArchiveOverviewSnapshot.self, from: record.data)
    }

    func save(overview: ArchiveOverviewSnapshot) throws {
        try saveState(key: "overview-v1", data: encoder.encode(overview))
    }

    func metrics(id: String, newerThan cutoff: Date?) throws -> WorkoutMetricPresentation? {
        try metricsEntry(id: id, newerThan: cutoff)?.metrics
    }

    func metricsEntry(id: String, newerThan cutoff: Date?) throws -> (metrics: WorkoutMetricPresentation, cachedAt: Date)? {
        guard let record = try stateRecord(key: "metrics-v1:" + id),
              cutoff == nil || record.cachedAt >= cutoff!,
              try acceptsPresentation(id: id, readStartedAt: record.cachedAt) else { return nil }
        return (try decoder.decode(WorkoutMetricPresentation.self, from: record.data), record.cachedAt)
    }

    func save(metrics: WorkoutMetricPresentation, id: String, readStartedAt: Date = .now) throws {
        guard try acceptsPresentation(id: id, readStartedAt: readStartedAt) else { return }
        try saveState(key: "metrics-v1:" + id, data: encoder.encode(metrics))
    }

    func invalidatePresentation(id: String, at date: Date) throws {
        let key = "presentation-invalidated:" + id
        if let existing = try stateRecord(key: key), existing.cachedAt >= date { return }
        if let existing = try stateRecord(key: key) { existing.cachedAt = date }
        else { modelContext.insert(CachedArchiveState(key: key, data: Data(), cachedAt: date)) }
        try context.save()
    }

    private func acceptsPresentation(id: String, readStartedAt: Date) throws -> Bool {
        try stateRecord(key: "presentation-invalidated:" + id).map { readStartedAt >= $0.cachedAt } ?? true
    }

    func savePresentation(payload: WorkoutPayload, metrics: WorkoutMetricPresentation, readStartedAt: Date) throws {
        guard try acceptsPresentation(id: payload.id, readStartedAt: readStartedAt) else { return }
        let payloadData = try encoder.encode(payload), metricsData = try encoder.encode(metrics)
        if let record = try workoutRecord(id: payload.id) {
            record.payloadData = payloadData; record.cachedAt = .now
        } else { context.insert(CachedHealthWorkout(workoutID: payload.id, payloadData: payloadData)) }
        let key = "metrics-v1:" + payload.id
        if let record = try stateRecord(key: key) {
            record.data = metricsData; record.cachedAt = .now
        } else { context.insert(CachedArchiveState(key: key, data: metricsData)) }
        try context.save()
    }

    private func stateRecord(key: String) throws -> CachedArchiveState? {
        let target = key
        var descriptor = FetchDescriptor<CachedArchiveState>(predicate: #Predicate { $0.key == target })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func saveState(key: String, data: Data) throws {
        if let record = try stateRecord(key: key) {
            record.data = data
            record.cachedAt = .now
        } else { context.insert(CachedArchiveState(key: key, data: data)) }
        try context.save()
    }

    func workoutPayload(id: String, newerThan cutoff: Date? = nil) throws -> WorkoutPayload? {
        try workoutPayloadEntry(id: id, newerThan: cutoff)?.payload
    }

    func workoutPayloadEntry(id: String, newerThan cutoff: Date? = nil) throws -> (payload: WorkoutPayload, cachedAt: Date)? {
        guard let record = try workoutRecord(id: id) else { return nil }
        if let cutoff, record.cachedAt < cutoff { return nil }
        guard try acceptsPresentation(id: id, readStartedAt: record.cachedAt) else { return nil }
        return (try decoder.decode(WorkoutPayload.self, from: record.payloadData), record.cachedAt)
    }

    func save(payload: WorkoutPayload, readStartedAt: Date = .now) throws {
        guard try acceptsPresentation(id: payload.id, readStartedAt: readStartedAt) else { return }
        let data = try encoder.encode(payload)
        if let record = try workoutRecord(id: payload.id) {
            record.payloadData = data
            record.cachedAt = .now
        } else {
            context.insert(CachedHealthWorkout(workoutID: payload.id, payloadData: data))
        }
        try context.save()
    }

    func routeState(id: String) throws -> (scanned: Bool, summary: ArchiveRouteSummary?) {
        guard let record = try routeRecord(id: id) else { return (false, nil) }
        guard record.hasRoute else { return (true, nil) }
        return (true, try decoder.decode(ArchiveRouteSummary.self, from: record.summaryData))
    }

    func scannedRouteIDs() throws -> Set<String> {
        Set(try context.fetch(FetchDescriptor<CachedHealthRoute>()).map(\.workoutID))
    }

    func allRouteSummaries() throws -> [ArchiveRouteSummary] {
        let descriptor = FetchDescriptor<CachedHealthRoute>(
            predicate: #Predicate { $0.hasRoute == true },
            sortBy: [SortDescriptor(\CachedHealthRoute.cachedAt, order: .reverse)]
        )
        return try context.fetch(descriptor).compactMap {
            try? decoder.decode(ArchiveRouteSummary.self, from: $0.summaryData)
        }
    }

    func saveRoute(id: String, summary: ArchiveRouteSummary?) throws {
        let data = try summary.map(encoder.encode) ?? Data()
        if let record = try routeRecord(id: id) {
            record.summaryData = data
            record.hasRoute = summary != nil
            record.cachedAt = .now
        } else {
            context.insert(CachedHealthRoute(
                workoutID: id,
                summaryData: data,
                hasRoute: summary != nil
            ))
        }
        try context.save()
    }

    private func workoutRecord(id: String) throws -> CachedHealthWorkout? {
        let target = id
        var descriptor = FetchDescriptor<CachedHealthWorkout>(
            predicate: #Predicate { $0.workoutID == target }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func routeRecord(id: String) throws -> CachedHealthRoute? {
        let target = id
        var descriptor = FetchDescriptor<CachedHealthRoute>(
            predicate: #Predicate { $0.workoutID == target }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Remove rows that no longer belong to a HealthKit workout. Invalidation
    /// markers are retained briefly so a late in-flight read cannot recreate
    /// cached data for a workout that has disappeared.
    @discardableResult
    func prune(activeWorkoutIDs: Set<String>, retention: TimeInterval = 30 * 86400, now: Date = .now) throws -> Int {
        var removed = 0
        for record in try context.fetch(FetchDescriptor<CachedHealthWorkout>())
        where !activeWorkoutIDs.contains(record.workoutID) {
            context.delete(record)
            removed += 1
        }
        for record in try context.fetch(FetchDescriptor<CachedHealthRoute>())
        where !activeWorkoutIDs.contains(record.workoutID) {
            context.delete(record)
            removed += 1
        }
        for record in try context.fetch(FetchDescriptor<CachedArchiveState>()) {
            guard let id = Self.workoutID(forStateKey: record.key) else { continue }
            guard !activeWorkoutIDs.contains(id) else { continue }
            if record.key.hasPrefix("presentation-invalidated:") {
                guard now.timeIntervalSince(record.cachedAt) > retention else { continue }
            }
            context.delete(record)
            removed += 1
        }
        if removed > 0 { try context.save() }
        return removed
    }

    nonisolated static func workoutID(forStateKey key: String) -> String? {
        for prefix in ["metrics-v1:", "presentation-invalidated:"] where key.hasPrefix(prefix) {
            return String(key.dropFirst(prefix.count))
        }
        return nil
    }
}
