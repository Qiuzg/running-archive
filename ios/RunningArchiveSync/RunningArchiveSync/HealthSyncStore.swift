import Combine
import Foundation

@MainActor
struct HealthSyncDependencies {
    var authorize: () async throws -> Void
    var previews: () async throws -> [WorkoutPreview]
    var payload: (String) async throws -> WorkoutPayload?
    var upload: (WorkoutPayload, String, String) async throws -> SyncResponse
    var saveToken: (String) throws -> Void
}

/// One owner for foreground checks, HealthKit notifications and manual backfills.
@MainActor
final class HealthSyncViewModel: ObservableObject {
    @Published var previews: [WorkoutPreview] = []
    @Published var selectedIDs: Set<String> = []
    @Published var status = "打开 App 后自动检查最近的跑步；请先保存服务器设置。"
    @Published var errorDetails: String?
    @Published private(set) var isWorking = false
    @Published private(set) var hasCheckedHealth = false
    @Published private(set) var syncProgress: Double?
    @Published var serverURL: String
    @Published var token: String
    @Published private(set) var automaticEnabled: Bool
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var nextAutomaticCheck: Date?
    @Published private(set) var pendingAutomaticCount = 0
    @Published private(set) var automaticStatus = "请先保存服务器地址和令牌"
    private let defaults: UserDefaults
    private let dependencies: HealthSyncDependencies
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private var savedURL: String
    private var savedToken: String
    private var automaticTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var automaticQueued = false
    private var foreground = false
    private var backgroundCheckActive = false
    private var nextCheck = Date.distantPast
    private var retryAfter = Date.distantPast
    private var failureCount = 0
    private var automaticAuthorizationRequested = false
    private var wakeGeneration = UUID()

    init(defaults: UserDefaults, token: String, dependencies: HealthSyncDependencies, now: @escaping () -> Date = { .now },
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.defaults = defaults
        self.dependencies = dependencies
        self.now = now
        self.sleep = sleep
        savedURL = defaults.string(forKey: "serverURL") ?? RunningArchiveConfiguration.defaultServerURL
        serverURL = savedURL
        savedToken = token
        self.token = token
        automaticEnabled = defaults.object(forKey: "automaticWorkoutSync") as? Bool ?? true
        lastSuccess = nil
        lastSuccess = defaults.object(forKey: "lastWorkoutSync." + scope) as? Date
        _ = syncedIDs()
        updateAutomaticStatus()
    }

    var configured: Bool { !savedToken.isEmpty && (try? SyncAPI.endpoint(baseURL: savedURL)) != nil }

    private var canSync: Bool { foreground || backgroundCheckActive }
    private var authorizationWasRequested: Bool {
        defaults.bool(forKey: "syncAuthorizationReady") || defaults.bool(forKey: "healthReadAuthorization-v3")
    }

    @discardableResult func saveSettings(schedule: Bool = true) -> Bool {
        guard !isWorking else { return false }
        do {
            let url = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try SyncAPI.endpoint(baseURL: url)
            let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.isEmpty else { throw SyncAPIError.server(0, "请填写同步令牌") }
            try dependencies.saveToken(secret)
            let endpointChanged = (try SyncAPI.endpoint(baseURL: url)) != (try? SyncAPI.endpoint(baseURL: savedURL))
            savedURL = url
            if endpointChanged {
                lastSuccess = defaults.object(forKey: "lastWorkoutSync." + scope) as? Date
                previews = []; selectedIDs = []; pendingAutomaticCount = 0
            }
            savedToken = secret
            defaults.set(url, forKey: "serverURL")
            serverURL = url
            token = secret
            errorDetails = nil
            status = "设置已保存。自动同步首次补传最近7天，更早记录可手动选择。"
            retryAfter = .distantPast
            failureCount = 0
            nextCheck = .distantPast
            cancelWake()
            updateAutomaticStatus()
            if schedule { requestAutomaticCheck(changed: true) }
            return true
        } catch { report(error); return false }
    }

    func setAutomaticEnabled(_ enabled: Bool) {
        automaticEnabled = enabled
        defaults.set(enabled, forKey: "automaticWorkoutSync")
        if enabled { requestAutomaticCheck(changed: true) }
        else { automaticQueued = false; cancelWake() }
        updateAutomaticStatus()
        // An in-flight server acknowledgement is still committed. Stop before the next record.
    }

    func setForeground(_ active: Bool) {
        let becameActive = active && !foreground
        foreground = active
        if active { requestAutomaticCheck(changed: becameActive) }
        else { cancelWake() }
        updateAutomaticStatus()
    }

    func networkRecovered() {
        cancelWake()
        retryAfter = .distantPast
        requestAutomaticCheck(changed: true)
    }

    /// A bounded pass used by the HealthKit observer while the app is in the background.
    /// It never asks for new authorization and does not arm a foreground timer.
    func runBackgroundCheck() async {
        guard !foreground, automaticEnabled, configured, !backgroundCheckActive, !isWorking else { return }
        backgroundCheckActive = true
        defer { backgroundCheckActive = false; updateAutomaticStatus() }
        await checkAutomatically(background: true)
    }

    func requestAutomaticCheck(changed: Bool = false) {
        guard foreground, automaticEnabled, configured else { updateAutomaticStatus(); return }
        if changed { nextCheck = .distantPast }
        // Preserve a notification arriving during either a manual or automatic operation.
        if isWorking || automaticTask != nil {
            if changed || now() >= nextCheck { automaticQueued = true }
            return
        }
        guard now() >= retryAfter else { scheduleWake(at: retryAfter); return }
        guard now() >= nextCheck else { scheduleWake(at: nextCheck); return }
        cancelWake()
        automaticTask = Task { [weak self] in
            guard let self else { return }
            await self.checkAutomatically()
            self.automaticTask = nil
            if self.automaticQueued {
                self.automaticQueued = false
                self.requestAutomaticCheck(changed: true)
            } else {
                self.scheduleWake(at: max(self.nextCheck, self.retryAfter))
            }
        }
    }

    private func cancelWake() {
        wakeTask?.cancel(); wakeTask = nil
        wakeGeneration = UUID()
        nextAutomaticCheck = nil
    }

    private func scheduleWake(at date: Date) {
        guard foreground, automaticEnabled, configured else { cancelWake(); updateAutomaticStatus(); return }
        let target = max(max(date, retryAfter), now())
        if let nextAutomaticCheck, wakeTask != nil, nextAutomaticCheck >= retryAfter, nextAutomaticCheck <= target { updateAutomaticStatus(); return }
        cancelWake()
        let generation = wakeGeneration, sleep = sleep
        let delay = max(0.1, target.timeIntervalSince(now()))
        nextAutomaticCheck = target
        updateAutomaticStatus()
        wakeTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled, self.wakeGeneration == generation else { return }
            self.wakeTask = nil
            self.nextAutomaticCheck = nil
            self.requestAutomaticCheck()
        }
    }

    private func updateAutomaticStatus() {
        if !automaticEnabled { automaticStatus = "自动同步已关闭" }
        else if !configured { automaticStatus = "请先保存服务器地址和令牌" }
        else if isWorking { automaticStatus = status }
        else if !foreground { automaticStatus = "回到 App 后继续自动同步" }
        else if now() < retryAfter { automaticStatus = "同步未完成，稍后自动重试" }
        else if pendingAutomaticCount > 0 { automaticStatus = "等待自动上传 \(pendingAutomaticCount) 条跑步" }
        else { automaticStatus = "已开启，App 在前台时每分钟检查新增跑步" }
    }

    private func updatePendingAutomaticCount() {
        let start = defaults.object(forKey: cutoffKey) as? Date
            ?? Calendar.current.date(byAdding: .day, value: -7, to: now())!
        pendingAutomaticCount = previews.filter { $0.date >= start && $0.date <= now() }.count
    }

    private var scope: String { (try? SyncAPI.endpoint(baseURL: savedURL).absoluteString) ?? savedURL }
    private var ledgerKey: String { "syncedWorkoutIDs.v3." + scope }
    private var verificationKey: String { "workoutSyncVerification." + scope }
    private var verifications: [String: Date] { defaults.dictionary(forKey: verificationKey) as? [String: Date] ?? [:] }
    private var cutoffKey: String { "automaticWorkoutSyncStart." + scope }
    private func syncedIDs() -> Set<String> {
        if defaults.object(forKey: ledgerKey) == nil {
            // Bind the old global ledger once, to the server it was actually used with.
            if defaults.string(forKey: "legacySyncLedgerOwner") == nil {
                defaults.set(scope, forKey: "legacySyncLedgerOwner")
                defaults.set(defaults.stringArray(forKey: "syncedWorkoutIDs") ?? [], forKey: ledgerKey)
            }
        }
        return Set(defaults.stringArray(forKey: ledgerKey) ?? [])
    }
    private func pending() async throws -> [WorkoutPreview] {
        let all = try await dependencies.previews()
        var synced = syncedIDs()
        if !defaults.bool(forKey: "heartRateCondensedSeriesResyncV2") {
            let cutoff = Calendar.current.date(from: DateComponents(year: 2026, month: 4, day: 26)) ?? .distantPast
            synced.subtract(all.filter { $0.date < cutoff }.map(\.id))
            defaults.set(Array(synced), forKey: ledgerKey)
            defaults.set(true, forKey: "heartRateCondensedSeriesResyncV2")
        }
        hasCheckedHealth = true
        let due = verifications
        let time = now()
        let result = all.filter { !synced.contains($0.id) || (due[$0.id].map { $0 <= time } ?? false) }.sorted { $0.date > $1.date }
        previews = result
        selectedIDs.formIntersection(Set(result.map(\.id)))
        updatePendingAutomaticCount()
        return result
    }

    private func checkAutomatically(background: Bool = false) async {
        await work("正在检查新增跑步…") { [self] in
            guard canSync, automaticEnabled, configured else { return }
            let time = now()
            // Establish the lower bound even if authorization or the first query needs a later retry.
            let start = defaults.object(forKey: cutoffKey) as? Date ?? Calendar.current.date(byAdding: .day, value: -7, to: time)!
            defaults.set(start, forKey: cutoffKey)
            if !automaticAuthorizationRequested {
                if background {
                    guard authorizationWasRequested else { return }
                    automaticAuthorizationRequested = true
                } else {
                    try await dependencies.authorize()
                    automaticAuthorizationRequested = true
                    defaults.set(true, forKey: "syncAuthorizationReady")
                }
            }
            guard canSync, automaticEnabled else { return }
            let all = try await pending().filter { $0.date >= start && $0.date <= time }
            let ready = all.filter { ($0.endDate ?? $0.date.addingTimeInterval($0.duration)).addingTimeInterval(120) <= time }
            if ready.isEmpty { status = all.isEmpty ? "没有新增跑步需要上传。更早记录可手动补传。" : "跑步刚结束，等待健康数据写入后自动上传…" }
            else { try await upload(ready, automatic: true) }
            failureCount = 0
            retryAfter = .distantPast
            nextCheck = now().addingTimeInterval(60)
            let settling = all.map { ($0.endDate ?? $0.date.addingTimeInterval($0.duration)).addingTimeInterval(120) }.filter { $0 > now() }
            if let due = (settling + verifications.values.filter { $0 > now() }).min() { nextCheck = min(nextCheck, due) }
        }
    }

    func authorizeAndRefresh() async {
        await work("正在请求健康数据权限…") { [self] in
            try await dependencies.authorize()
            automaticAuthorizationRequested = true
            defaults.set(true, forKey: "syncAuthorizationReady")
            let all = try await pending()
            selectedIDs = Set(all.prefix(30).map(\.id))
            status = all.isEmpty ? "没有发现未同步的跑步。" : "发现 \(all.count) 条未同步跑步，已预选最近 \(selectedIDs.count) 条。"
        }
    }
    func selectAll() { selectedIDs = Set(previews.map(\.id)) }
    func clearSelection() { selectedIDs.removeAll() }
    func syncSelected() async {
        // A tap during a running upload waits for that acknowledgement instead of disappearing.
        while let workTask { await workTask.value }
        let selected = previews.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { status = "请至少选择一条跑步。"; return }
        guard saveSettings(schedule: false) else { return }
        await work("正在读取路线和心率…") { [self] in try await upload(selected, automatic: false) }
    }

    private func upload(_ workouts: [WorkoutPreview], automatic: Bool) async throws {
        let url = savedURL, secret = savedToken, key = ledgerKey
        let verificationStorage = verificationKey
        var verification = verifications
        var synced = syncedIDs(), completed = 0, created = 0, updated = 0, heartRatePoints = 0
        var failures: [String] = []
        for (index, workout) in workouts.enumerated() {
            if automatic && (!automaticEnabled || !canSync) { break }
            try Task.checkCancellation()
            syncProgress = Double(index) / Double(workouts.count)
            status = "\(automatic ? "自动上传" : "上传")第 \(index + 1)/\(workouts.count) 条跑步…"
            updateAutomaticStatus()
            var attemptedUpload = false
            do {
                guard let payload = try await dependencies.payload(workout.id) else { throw SyncAPIError.server(0, "暂时无法读取运动，稍后重试") }
                if automatic && (!automaticEnabled || !canSync) { break }
                attemptedUpload = true
                let response = try await dependencies.upload(payload, url, secret)
                guard let acknowledgement = response.synced.first(where: { $0.id == workout.id && ["created", "updated"].contains($0.status) }) else {
                    throw SyncAPIError.server(0, "服务器未确认该跑步已保存")
                }
                // HealthKit route/sample delivery can lag the workout. Re-read recent uploads once after 15 minutes.
                // Persist the due date so terminating the app cannot lose this finalization pass.
                if verification[workout.id] != nil { verification.removeValue(forKey: workout.id) }
                else if !synced.contains(workout.id), now().timeIntervalSince(workout.endDate ?? workout.date.addingTimeInterval(workout.duration)) < 86400 {
                    verification[workout.id] = now().addingTimeInterval(900)
                }
                defaults.set(verification, forKey: verificationStorage)
                synced.insert(workout.id)
                defaults.set(Array(synced), forKey: key)
                previews.removeAll { $0.id == workout.id }
                selectedIDs.remove(workout.id)
                updatePendingAutomaticCount()
                completed += 1
                if acknowledgement.status == "created" { created += 1 } else { updated += 1 }
                heartRatePoints += payload.heartRateSamples.count
                lastSuccess = now()
                defaults.set(lastSuccess, forKey: "lastWorkoutSync." + scope)
            } catch {
                failures.append(workout.date.formatted(date: .numeric, time: .omitted) + "：" + error.localizedDescription)
                if automatic && attemptedUpload { break } // Do not flood an unavailable or unauthorized server.
            }
        }
        status = "\(automatic ? "自动同步" : "同步")完成 \(completed) 条（新增 \(created)，覆盖 \(updated)），心率 \(heartRatePoints) 点。"
        if !failures.isEmpty { throw SyncAPIError.server(0, failures.joined(separator: "\n")) }
        failureCount = 0
        retryAfter = .distantPast
        if automatic && !automaticEnabled { status += "自动同步已关闭。" }
        if let due = verification.values.filter({ $0 > now() }).min() { nextCheck = min(nextCheck, due) }
    }
    private func report(_ error: Error) {
        errorDetails = error.localizedDescription
        status = "同步未完成，已成功的记录已保留；可手动重试。"
    }
    private func work(_ message: String, operation: @escaping @MainActor () async throws -> Void) async {
        while let workTask { await workTask.value }
        isWorking = true; errorDetails = nil; status = message
        updateAutomaticStatus()
        let task = Task { @MainActor in
            do { try await operation() }
            catch {
                report(error)
                failureCount += 1
                retryAfter = now().addingTimeInterval(min(3600, 60 * pow(2, Double(min(failureCount - 1, 6)))))
            }
            syncProgress = nil; isWorking = false
            workTask = nil
            if automaticTask == nil, automaticQueued {
                automaticQueued = false
                requestAutomaticCheck(changed: true)
            } else if automaticTask == nil {
                scheduleWake(at: max(nextCheck, retryAfter))
            }
            updateAutomaticStatus()
        }
        workTask = task
        await task.value
    }
}
