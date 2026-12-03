import Foundation

@main @MainActor struct HealthSyncTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !value() { fatalError("FAIL: " + message) }
    }
    static func main() async throws {
        let suite = "sync-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        // The isolated suite never reads or writes the real credentials/ledger.
        defer { defaults.removePersistentDomain(forName: suite) }
        var time = Date(timeIntervalSince1970: 1_790_000_000)
        func preview(_ id: String, age: Double) -> WorkoutPreview {
            WorkoutPreview(id: id, date: time.addingTimeInterval(-age), distanceKm: 5, duration: 1800, avgHeartRate: 140, maxHeartRate: 160, avgPower: nil)
        }
        var all = [preview("old", age: 8*86400), preview("recent", age: 2*86400), preview("done", age: 3*86400)]
        defaults.set("https://example.test/run", forKey: "serverURL")
        defaults.set(["done"], forKey: "syncedWorkoutIDs")
        defaults.set(true, forKey: "heartRateCondensedSeriesResyncV2")
        var uploads: [String] = [], reads = 0, authorizations = 0, concurrent = 0, maxConcurrent = 0
        var fail = false, wrongAck = false, missing = false, tokenSaved = "", failSave = false
        var hook: (() -> Void)?
        var held: CheckedContinuation<Void, Never>?
        var holdNext = false
        let deps = HealthSyncDependencies(authorize: { authorizations += 1 }, previews: { reads += 1; return all }, payload: { id in
            if missing { return nil }
            return WorkoutPayload(id: id, name: "run", startDate: time, distanceKm: 5, durationSeconds: 1800, city: "", avgHeartRate: 140, maxHeartRate: 160, avgCadence: nil, avgPower: nil, routePoints: [], heartRateSamples: [], runningSpeedSamples: nil, intervals: nil)
        }, upload: { payload, url, token in
            concurrent += 1; maxConcurrent = max(maxConcurrent, concurrent)
            defer { concurrent -= 1 }
            if holdNext { holdNext = false; await withCheckedContinuation { held = $0 } }
            if fail { throw URLError(.notConnectedToInternet) }
            uploads.append(payload.id)
            hook?()
            return SyncResponse(synced: [SyncResult(id: wrongAck ? "unrelated" : payload.id, status: "created", routePoints: 0)])
        }, saveToken: { if failSave { throw CocoaError(.fileWriteNoPermission) }; tokenSaved = $0 })
        let store = HealthSyncViewModel(defaults: defaults, token: "test-only", dependencies: deps, now: { time })
        store.requestAutomaticCheck()
        await store.finishForTest()
        check(reads == 0 && authorizations == 0, "no automatic work or authorization in background")
        store.setForeground(true)
        await store.finishForTest()
        check(uploads == ["recent"], "first automatic pass uploads only unsynced last seven days")
        check(authorizations == 1, "foreground cold start requests HealthKit authorization without manual action")
        check(store.nextAutomaticCheck == time.addingTimeInterval(60), "successful upload arms the next foreground check")
        check(store.previews.map(\.id) == ["old"], "older history remains available manually")
        check(store.lastSuccess == time, "successful acknowledgement publishes persisted timestamp")
        let before = reads
        store.requestAutomaticCheck()
        await store.finishForTest()
        check(reads == before, "foreground checks throttled")
        await store.authorizeAndRefresh()
        await store.syncSelected()
        check(uploads == ["recent", "old"], "manual history backfill preserved")
        check(tokenSaved == "test-only", "credentials saved through injected keychain writer")
        store.setForeground(false)
        // New workout exists while app offline; start date is fixed, not a sliding lookback.
        all.append(preview("offline", age: 3600))
        time.addTimeInterval(10 * 86400)
        let relaunched = HealthSyncViewModel(defaults: defaults, token: "test-only", dependencies: deps, now: { time })
        relaunched.setForeground(true)
        await relaunched.finishForTest()
        check(uploads.last == "offline", "fixed initial cutoff survives restart and ten days offline")
        check(uploads.filter { $0 == "recent" }.count == 1, "durable ledger skips already acknowledged workouts")
        all.append(preview("fresh", age: 1800))
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(!uploads.contains("fresh"), "finished workout waits for HealthKit samples")
        relaunched.setForeground(false)
        check(!relaunched.hasWakeForTest, "background stops foreground timer")
        relaunched.setForeground(true)
        await relaunched.finishForTest()
        check(relaunched.hasWakeForTest, "quick foreground return restores settling timer even inside throttle window")
        time.addTimeInterval(121)
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(uploads.last == "fresh", "settled workout uploads without manual selection")
        time.addTimeInterval(901)
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(uploads.filter { $0 == "fresh" }.count == 2, "one delayed finalization rereads recent samples/routes")
        time.addTimeInterval(901)
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(uploads.filter { $0 == "fresh" }.count == 2, "finalization is bounded, not an endless reupload")
        all.append(preview("retry", age: 2*86400))
        fail = true
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(relaunched.errorDetails != nil && relaunched.previews.contains { $0.id == "retry" }, "failed upload stays pending")
        let failureReads = reads
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(reads == failureReads, "HealthKit notifications respect failure backoff")
        fail = false; wrongAck = true
        relaunched.networkRecovered()
        await relaunched.finishForTest()
        check(relaunched.previews.contains { $0.id == "retry" }, "unrelated server acknowledgement cannot mark workout synced")
        wrongAck = false; missing = true
        relaunched.networkRecovered()
        await relaunched.finishForTest()
        check(relaunched.previews.contains { $0.id == "retry" }, "unreadable workout remains retryable")
        missing = false
        relaunched.networkRecovered()
        await relaunched.finishForTest()
        check(!relaunched.previews.contains { $0.id == "retry" }, "network recovery retries pending failure")
        all.append(preview("manual-queued-old", age: 20*86400))
        await relaunched.authorizeAndRefresh()
        relaunched.selectedIDs = ["manual-queued-old"]
        all.append(preview("held", age: 3*86400))
        holdNext = true
        relaunched.requestAutomaticCheck(changed: true)
        while held == nil { await Task.yield() }
        for _ in 0..<10 { relaunched.requestAutomaticCheck(changed: true) }
        let manualWhileHeld = Task { await relaunched.syncSelected() }
        await Task.yield()
        held?.resume(); held = nil
        await manualWhileHeld.value
        await relaunched.finishForTest()
        check(maxConcurrent == 1 && uploads.filter { $0 == "held" }.count == 1, "automatic/manual races share one upload lane")
        check(uploads.contains("manual-queued-old"), "manual selection made during automatic upload waits and is not discarded")
        all.append(preview("held-authorize", age: 3*86400))
        holdNext = true
        relaunched.requestAutomaticCheck(changed: true)
        while held == nil { await Task.yield() }
        let beforeQueuedAuthorization = authorizations
        let authorizeWhileHeld = Task { await relaunched.authorizeAndRefresh() }
        await Task.yield()
        held?.resume(); held = nil
        await authorizeWhileHeld.value
        await relaunched.finishForTest()
        check(authorizations == beforeQueuedAuthorization + 1, "manual authorization request waits for active upload instead of disappearing")
        all += [preview("stop-a", age: 2*86400), preview("stop-b", age: 3*86400)]
        hook = { relaunched.setAutomaticEnabled(false) }
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(uploads.contains("stop-a") && !uploads.contains("stop-b"), "disable stops next record, commits current acknowledgement")
        hook = nil
        relaunched.setAutomaticEnabled(true)
        await relaunched.finishForTest()
        check(uploads.contains("stop-b"), "reenable resumes backlog")
        let previousUploads = uploads.count
        relaunched.serverURL = "https://different.test/run"
        relaunched.requestAutomaticCheck(changed: true)
        await relaunched.finishForTest()
        check(uploads.count == previousUploads, "editing settings does not change active server")
        check(relaunched.saveSettings(), "valid new endpoint saves")
        await relaunched.finishForTest()
        check(uploads.count > previousUploads, "new server receives its own seven-day backlog, independent ledger")
        relaunched.setAutomaticEnabled(false)
        check(defaults.object(forKey: "automaticWorkoutSync") as? Bool == false, "automatic switch persists across launches")
        let confirmedURL = defaults.string(forKey: "serverURL")
        failSave = true
        relaunched.serverURL = "https://unsaved.test"
        check(!relaunched.saveSettings() && defaults.string(forKey: "serverURL") == confirmedURL, "keychain failure leaves active server unchanged")
        failSave = false
        relaunched.serverURL = "http://public.test"
        check(!relaunched.saveSettings() && defaults.string(forKey: "serverURL") == confirmedURL, "invalid endpoint cannot replace saved configuration")
        let emptySuite = "sync-empty-\(UUID())"
        let emptyDefaults = UserDefaults(suiteName: emptySuite)!
        defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
        let unconfigured = HealthSyncViewModel(defaults: emptyDefaults, token: "", dependencies: deps, now: { time })
        let noConfigReads = reads
        unconfigured.setForeground(true)
        await unconfigured.finishForTest()
        check(reads == noConfigReads && !unconfigured.configured, "new install without token does not start upload queries")
        store.setAutomaticEnabled(false)
        let endpoints = ["http://example.test", "ftp://localhost", "https://a:b@example.test", "https://example.test/?token=x", "https://example.test/#fragment"]
        for endpoint in endpoints { check((try? SyncAPI.endpoint(baseURL: endpoint)) == nil, "reject unsafe/ambiguous endpoint \(endpoint)") }
        check((try? SyncAPI.endpoint(baseURL: "https://example.test/run/"))?.path == "/run/api/sync/apple-workouts", "base path retained")
        check((try? SyncAPI.endpoint(baseURL: "http://localhost:8000"))?.scheme == "http", "localhost development supported")
        await checkScheduledPolling()
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        let withElevation = WorkoutPayload(id: "elev", name: "run", startDate: time, distanceKm: 10, durationSeconds: 3000, city: "", avgHeartRate: nil, maxHeartRate: nil, avgCadence: nil, avgPower: nil, routePoints: [], heartRateSamples: [], runningSpeedSamples: nil, intervals: nil, elevationGainM: 86.5)
        let encoded = try encoder.encode(withElevation)
        let jsonObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        check(jsonObject?["elevation_gain_m"] as? Double == 86.5, "WorkoutPayload encodes elevation_gain_m in snake_case")
        let legacyJSON = #"{"id":"legacy","name":"run","start_date":"2026-01-01T00:00:00Z","distance_km":5,"duration_seconds":1500,"city":"","route_points":[],"heart_rate_samples":[]}"#.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let decodedLegacy = try decoder.decode(WorkoutPayload.self, from: legacyJSON)
        check(decodedLegacy.elevationGainM == nil, "legacy WorkoutPayload without elevation_gain_m remains decodable")

        // A HealthKit background wake can upload a new workout without a foreground scene.
        let backgroundSuite = "sync-background-\(UUID())"
        let backgroundDefaults = UserDefaults(suiteName: backgroundSuite)!
        defer { backgroundDefaults.removePersistentDomain(forName: backgroundSuite) }
        backgroundDefaults.set("https://example.test", forKey: "serverURL")
        backgroundDefaults.set(true, forKey: "heartRateCondensedSeriesResyncV2")
        backgroundDefaults.set(true, forKey: "syncAuthorizationReady")
        all = [preview("background-only", age: 3600)]
        let backgroundUploads = uploads.count, backgroundAuthorizations = authorizations
        let backgroundStore = HealthSyncViewModel(defaults: backgroundDefaults, token: "test-only",
            dependencies: deps, now: { time })
        await backgroundStore.runBackgroundCheck()
        check(uploads.count == backgroundUploads + 1 && uploads.last == "background-only",
              "background pass uploads a new workout without foreground activation")
        check(authorizations == backgroundAuthorizations,
              "background pass never prompts for HealthKit authorization")
        check(backgroundStore.nextAutomaticCheck == nil,
              "background pass does not arm a foreground timer")

        let unauthorizedSuite = "sync-background-unauthorized-\(UUID())"
        let unauthorizedDefaults = UserDefaults(suiteName: unauthorizedSuite)!
        defer { unauthorizedDefaults.removePersistentDomain(forName: unauthorizedSuite) }
        unauthorizedDefaults.set("https://example.test", forKey: "serverURL")
        unauthorizedDefaults.set(true, forKey: "heartRateCondensedSeriesResyncV2")
        all = [preview("background-unauthorized", age: 3600)]
        let unauthorizedReads = reads, unauthorizedAuthorizations = authorizations
        let unauthorized = HealthSyncViewModel(defaults: unauthorizedDefaults, token: "test-only",
            dependencies: deps, now: { time })
        await unauthorized.runBackgroundCheck()
        check(reads == unauthorizedReads && authorizations == unauthorizedAuthorizations,
              "background pass without prior authorization does not query or prompt")

        backgroundStore.setAutomaticEnabled(false)
        all = [preview("background-disabled", age: 3600)]
        let disabledUploads = uploads.count
        await backgroundStore.runBackgroundCheck()
        check(uploads.count == disabledUploads,
              "background pass respects the automatic-sync switch")
        print("PASS: \(checks) automatic sync checks; no live server requests")
    }

    static func checkScheduledPolling() async {
        let suite = "sync-polling-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://example.test", forKey: "serverURL")
        defaults.set(true, forKey: "heartRateCondensedSeriesResyncV2")
        let clock = SyncTestClock()
        var all: [WorkoutPreview] = [], uploads: [String] = []
        var authorizations = 0, reads = 0, failAuthorization = false
        let dependencies = HealthSyncDependencies(authorize: {
            authorizations += 1
            if failAuthorization { throw URLError(.notConnectedToInternet) }
        }, previews: { reads += 1; return all }, payload: { id in
            WorkoutPayload(id: id, name: "run", startDate: clock.time.addingTimeInterval(-7200),
                distanceKm: 5, durationSeconds: 1800, city: "", avgHeartRate: nil, maxHeartRate: nil,
                avgCadence: nil, avgPower: nil, routePoints: [], heartRateSamples: [], runningSpeedSamples: nil, intervals: nil)
        }, upload: { payload, _, _ in
            uploads.append(payload.id)
            return SyncResponse(synced: [SyncResult(id: payload.id, status: "created", routePoints: 0)])
        }, saveToken: { _ in })
        let store = HealthSyncViewModel(defaults: defaults, token: "test-only", dependencies: dependencies,
            now: { clock.time }, sleep: { try await clock.sleep($0) })
        check(store.nextAutomaticCheck == nil, "cold store has no background wake")
        store.setForeground(true)
        await store.finishForTest()
        await clock.settle()
        check(authorizations == 1 && reads == 1 && uploads.isEmpty, "empty foreground launch authorizes and checks automatically")
        store.setForeground(true)
        await store.finishForTest()
        check(reads == 1, "repeated active-state delivery respects the normal check interval")
        check(store.nextAutomaticCheck == clock.time.addingTimeInterval(60), "empty successful check keeps polling armed")
        check(!store.automaticStatus.contains("权限"), "empty HealthKit result does not claim denied authorization")
        all = [WorkoutPreview(id: "arrived-later", date: clock.time.addingTimeInterval(-7200), distanceKm: 5,
            duration: 1800, avgHeartRate: nil, maxHeartRate: nil, avgPower: nil)]
        await clock.advance(by: 60)
        await store.finishForTest()
        check(uploads == ["arrived-later"] && reads == 2, "idle timer discovers late workout without a notification or manual action")
        check(authorizations == 1, "periodic polling does not repeat authorization in the same process")
        check(store.pendingAutomaticCount == 0 && store.lastSuccess == clock.time, "acknowledged upload clears automatic pending count")
        let beforeBackground = reads
        store.setForeground(false)
        await clock.advance(by: 60)
        check(reads == beforeBackground && store.nextAutomaticCheck == nil, "background transition cancels all foreground polling")
        store.setForeground(true)
        await store.finishForTest()
        check(reads == beforeBackground + 1 && authorizations == 1, "foreground return checks immediately without repeated authorization")
        store.setAutomaticEnabled(false)
        await clock.settle()
        check(store.nextAutomaticCheck == nil && store.automaticStatus == "自动同步已关闭", "disabled automatic sync publishes no next wake")

        // A thrown authorization request is retryable; an empty successful read is not treated as denial.
        failAuthorization = true
        let cutoffKey = "automaticWorkoutSyncStart." + (try! SyncAPI.endpoint(baseURL: "https://example.test").absoluteString)
        defaults.removeObject(forKey: cutoffKey)
        let retry = HealthSyncViewModel(defaults: defaults, token: "test-only", dependencies: dependencies,
            now: { clock.time }, sleep: { try await clock.sleep($0) })
        retry.setAutomaticEnabled(true)
        retry.setForeground(true)
        await retry.finishForTest()
        await clock.settle()
        let failedAuthorizations = authorizations
        check(retry.errorDetails != nil && retry.nextAutomaticCheck == clock.time.addingTimeInterval(60), "authorization failure arms bounded automatic retry")
        check(defaults.object(forKey: cutoffKey) as? Date == Calendar.current.date(byAdding: .day, value: -7, to: clock.time), "initial automatic lower bound remains durable even when authorization fails")
        failAuthorization = false
        await clock.advance(by: 60)
        await retry.finishForTest()
        check(authorizations == failedAuthorizations + 1 && retry.errorDetails == nil, "timer retries a failed authorization without a manual button")
        retry.setAutomaticEnabled(false)
        await clock.settle()
    }

}


@MainActor
private final class SyncTestClock {
    var time = Date(timeIntervalSince1970: 1_790_000_000)
    private var sleepers: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                sleepers[id] = (time.addingTimeInterval(seconds), continuation)
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.1.resume(throwing: CancellationError()) }
        }
    }

    func advance(by seconds: TimeInterval) async {
        time.addTimeInterval(seconds)
        let ready = sleepers.filter { $0.value.0 <= time }.map(\.key)
        for id in ready { sleepers.removeValue(forKey: id)?.1.resume() }
        await settle()
    }

    func settle() async { for _ in 0..<30 { await Task.yield() } }
}
