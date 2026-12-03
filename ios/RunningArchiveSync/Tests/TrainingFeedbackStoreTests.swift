import Foundation

@MainActor final class UIApplication {
    enum State { case active }
    static let shared = UIApplication()
    var applicationState: State = .active
}
enum KeychainStore {
    static func read(_ account: String) -> String { "mock-key" }
    static func writeChecked(_ value: String, account: String, backgroundAccessible: Bool) throws { }
}
@MainActor final class ArchiveStore {
    var activities: [ArchiveActivity] = []
    var excludedIDs: Set<String> = []
    var analysisActivities: [ArchiveActivity] { activities.filter { !excludedIDs.contains($0.id) } }
    var beforeContext: (() -> Void)?
    func load(force: Bool, authorize: Bool) async { }
    func requestAIContextAccess() async throws { }
    func exportWorkout(id: String) async throws -> ExportWorkout { throw CocoaError(.fileReadNoSuchFile) }
    func exportReferences(start: Date, end: Date) async throws -> ExportReferenceData { .init() }
    func trainingContext(now: Date, calendar: Calendar, days: Int) async -> AIRecoveryContext {
        beforeContext?(); beforeContext = nil
        return .init()
    }
}
@MainActor final class FeedbackFakeAnalytics {
    var calibration = AnalysisCalibration()
    func prepareHeartRateProfile(archive: ArchiveStore, authorize: Bool = false) async { }
    func updateSummaries(_ activities: [ArchiveActivity]) { }
    func analyze(activity: ArchiveActivity, archive: ArchiveStore, provided: ExportWorkout) async throws { }
    func ingestRecovery(_ context: AIRecoveryContext) { }
    func flush() { }
    func context(activities: [ArchiveActivity], now: Date, recovery: AIRecoveryContext) -> TrainingAnalysisContext {
        .init(version: AnalysisMethod.version, as_of: now, calibration_method: "fixture", evidence: [], weeks: [],
            load_days: [], recovery: [], aerobic: [], form: [], performances: [], limitations: [])
    }
}
@MainActor final class FeedbackFakeWatch {
    var syncs = 0
    func sync(sessions: [AITrainingSession], completed: Set<String>, requestAuthorization: Bool) async { syncs += 1 }
}
@MainActor final class RunningArchiveRuntime {
    static let shared = RunningArchiveRuntime()
    let analytics = FeedbackFakeAnalytics(), watch = FeedbackFakeWatch()
    var scheduled = 0
    var forced = 0
    func scheduleAnalysis(force: Bool = false) { scheduled += 1; if force { forced += 1 } }
}
final class FeedbackStoreProtocol: URLProtocol {
    static var onRequest: ((URLRequest, @escaping (Data) -> Void) -> Void)!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.onRequest(request) { data in
            self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { }
}
@main @MainActor struct TrainingFeedbackStoreTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message); checks += 1
    }
    static func input(_ request: URLRequest) throws -> AITrainingInput {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096), all = Data()
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; all.append(bytes, count: n)
            }
            data = all
        }
        let object = try JSONSerialization.jsonObject(with: data!) as! [String: Any]
        let messages = object["messages"] as! [[String: String]]
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AITrainingInput.self, from: Data(messages[1]["content"]!.utf8))
    }
    static func response(_ input: AITrainingInput, includeReview: Bool = true, includeBrief: Bool = true,
                         transform: ((inout AITrainingPlan) -> Void)? = nil) throws -> Data {
        let calendar = AIDate.localCalendar, start = AIDate.parse(input.plan_start, calendar: calendar)!
        let fixed = Dictionary((input.fixed_sessions ?? []).map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        let sessions = (0..<7).map { offset -> AITrainingSession in
            let day = AIDate.key(calendar.date(byAdding: .day, value: offset, to: start)!, calendar: calendar)
            return fixed[day] ?? .rest(on: day)
        }
        var plan = AITrainingPlan(schema_version: 2, stage: "mock", summary: "mock", run_review: "mock", sessions: sessions, adjustments: [], limitations: [])
        if includeBrief { plan.brief = .init(focus: "恢复为主", observations: ["结合近期训练安排恢复"], actions: ["本期休息并观察后续状态"]) }
        if includeReview, let feedback = input.subjective_feedback?.last {
            plan.feedback_review = [.init(evidence_ids: [feedback.id], observation: "用户自述", plan_response: "本周休息，待进一步确认")]
        }
        transform?(&plan)
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": String(decoding: JSONEncoder().encode(plan), as: UTF8.self)], "finish_reason": "stop"]]])
    }
    static func course(on day: String, minutes: Double = 15, kind: AITrainingKind = .easy,
                       evidence: [String] = []) -> AITrainingSession {
        AITrainingSession(date: day, kind: kind, duration_minutes: minutes,
            intensity: "保持从容", purpose: "固定训练", steps: [], evidence_ids: evidence,
            workout: RunWorkoutStructure(warmup: RunWorkoutStep(value: 120, instructions: "热身"),
                blocks: [RunWorkoutBlock(steps: [RunWorkoutInterval(step: RunWorkoutStep(value: minutes * 60 - 240, instructions: "按安排执行"))])],
                cooldown: RunWorkoutStep(value: 120, instructions: "放松")))
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); check(false, message) } catch { check(true, message) }
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/feedback-store-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date.now, calendar = AIDate.localCalendar
        let run = ArchiveActivity(preview: WorkoutPreview(id: "run", date: now.addingTimeInterval(-7200), distanceKm: 5,
            duration: 1800, avgHeartRate: 140, maxHeartRate: 155, avgPower: nil))
        let olderRun = ArchiveActivity(preview: WorkoutPreview(id: "older-run", date: now.addingTimeInterval(-60 * 86400), distanceKm: 6,
            duration: 2400, avgHeartRate: 140, maxHeartRate: 155, avgPower: nil))
        let archive = ArchiveStore(); archive.activities = [run, olderRun]
        let journal = TrainingJournal(fileURL: root.appendingPathComponent("journal.json"))
        var annotation = RunAnnotation(); annotation.effort = 8; annotation.fatigue = .high; annotation.feedbackSharing = .ratings
        check(journal.saveAnnotation(annotation, id: run.id), "seed shared feedback")
        var disk = AITrainingDiskState(); disk.configuration.enabled = true
        let pastDay = AIDate.key(calendar.date(byAdding: .day, value: -1, to: now)!, calendar: calendar)
        disk.manualOverrides = [.init(session: .rest(on: pastDay), editedAt: now.addingTimeInterval(-86400))]
        let file = root.appendingPathComponent("plans.json")
        try JSONEncoder().encode(disk).write(to: file)
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [FeedbackStoreProtocol.self]
        let service = DeepSeekTrainingService(session: URLSession(configuration: configuration))
        let store = AITrainingStore(fileURL: file, service: service)
        var requests = 0
        var lastInput: AITrainingInput?
        var mutateDuringResponse: (() -> Void)?
        var transformResponse: ((AITrainingInput, inout AITrainingPlan) -> Void)?
        var includeBrief = true
        FeedbackStoreProtocol.onRequest = { request, reply in
            Task { @MainActor in
                requests += 1
                let sent = try! Self.input(request)
                lastInput = sent
                check(sent.subjective_feedback == nil, "retired ratings and private notes are never transmitted")
                mutateDuringResponse?(); mutateDuringResponse = nil
                reply(try! Self.response(sent, includeBrief: includeBrief) { plan in transformResponse?(sent, &plan) })
            }
        }
        await store.generate(archive: archive, journal: journal)
        check(requests == 1 && store.state.revisions.count == 1, "objective data generates a valid plan")
        check(store.current?.feedbackContext == nil, "new revision does not retain a feedback input snapshot")
        check(store.state.manualOverrides?.first?.session.date == pastDay, "generation preserves past manual courses")
        let signature = store.state.lastFingerprint
        check(store.current?.profileContext == store.state.profile, "profile snapshot persists")
        var saved = journal.annotation(run.id); saved.note = "legacy private note"; saved.fatigue = .mild
        check(journal.saveAnnotation(saved, id: run.id), "legacy journal still decodes and preserves annotations")
        await store.generate(archive: archive, journal: journal)
        check(requests == 1 && store.state.lastFingerprint == signature, "legacy feedback edits no longer trigger regeneration")
        await store.generate(archive: archive, journal: journal, force: true)
        check(requests == 2 && store.current?.feedbackContext == nil, "manual generation also excludes retired feedback")

        let beforePreparation = requests
        archive.beforeContext = { archive.excludedIDs = [run.id] }
        await store.generate(archive: archive, journal: journal, force: true)
        check(requests == beforePreparation, "scope changes during preparation stop stale network transmission")
        archive.excludedIDs = []
        let previousID = store.current?.id
        mutateDuringResponse = { archive.excludedIDs = [run.id] }
        await store.generate(archive: archive, journal: journal, force: true)
        check(store.current?.id == previousID && RunningArchiveRuntime.shared.scheduled > 0, "scope changes during network response cannot overwrite plan")
        archive.excludedIDs = []
        includeBrief = false
        await store.generate(archive: archive, journal: journal, force: true)
        check(store.current?.id == previousID && store.errorMessage != nil, "invalid reading layer preserves current plan")
        includeBrief = true
        await store.generate(archive: archive, journal: journal, force: true)
        check(store.current?.plan.brief?.actions.count == 1 && store.errorMessage == nil, "retry accepts structured reading layer")
        let beforeOlderScope = requests
        archive.excludedIDs = [olderRun.id]
        await store.generate(archive: archive, journal: journal)
        check(requests == beforeOlderScope + 1, "scope outside the six-week workout list still invalidates AI input fingerprint")
        archive.excludedIDs = []
        let beforeOlderPreparation = requests
        archive.beforeContext = { archive.excludedIDs = [olderRun.id] }
        await store.generate(archive: archive, journal: journal, force: true)
        check(requests == beforeOlderPreparation, "older-history scope changes during preparation prevent stale transmission")
        archive.excludedIDs = []
        let beforeOlderResponse = store.current?.id
        mutateDuringResponse = { archive.excludedIDs = [olderRun.id] }
        await store.generate(archive: archive, journal: journal, force: true)
        check(store.current?.id == beforeOlderResponse, "older-history scope changes during response preserve existing plan")
        archive.excludedIDs = []

        let today = calendar.startOfDay(for: now)
        let planningStart = calendar.date(byAdding: .day, value: archive.activities.contains { calendar.isDate($0.date, inSameDayAs: now) } ? 1 : 0, to: today)!
        func day(_ offset: Int) -> String { AIDate.key(calendar.date(byAdding: .day, value: offset, to: planningStart)!, calendar: calendar) }
        var fixedCourse = course(on: day(1), minutes: 45, evidence: ["local-fixed-evidence"])
        fixedCourse.purpose = String(repeating: "用户写下的完整课程说明。", count: 12)
        fixedCourse.workout!.blocks[0].steps[0].step.pace_min = 280
        fixedCourse.workout!.blocks[0].steps[0].step.pace_max = 310
        fixedCourse.workout!.warmup.heart_rate_min = 110
        fixedCourse.workout!.warmup.heart_rate_max = 135
        let fixedRest = AITrainingSession.rest(on: day(2))
        let confirmed = course(on: day(4), evidence: ["local-completion-evidence"])
        let neighbor = course(on: day(7), minutes: 60, kind: .long, evidence: ["local-neighbor-evidence"])
        var constrainedDisk = AITrainingDiskState()
        constrainedDisk.configuration.enabled = true
        constrainedDisk.configuration.automatic = true
        constrainedDisk.profile.availableDays = [3, 6].map { AIDate.weekday(AIDate.parse(day($0), calendar: calendar)!, calendar: calendar) }
        constrainedDisk.profile.longRunDay = constrainedDisk.profile.availableDays[0]
        constrainedDisk.profile.minutesPerDay = 20
        constrainedDisk.profile.longRunMinutes = 20
        constrainedDisk.manualOverrides = [fixedCourse, fixedRest, neighbor,
            course(on: day(-2), evidence: ["private-past-course"]), course(on: day(8), evidence: ["private-distant-course"])].map {
                .init(session: $0, editedAt: now)
            }
        constrainedDisk.associations = [.init(session: confirmed, activityID: run.id, activitySignature: TrainingExecution.activitySignature(run))]
        constrainedDisk.completed = [.init(session: confirmed, activityIDs: [run.id], confirmedAt: now)]
        let constrainedFile = root.appendingPathComponent("fixed-plans.json")
        try JSONEncoder().encode(constrainedDisk).write(to: constrainedFile)
        let constrained = AITrainingStore(fileURL: constrainedFile, service: service)
        transformResponse = { sent, plan in
            for index in plan.sessions.indices where (sent.fixed_sessions ?? []).contains(where: { $0.date == plan.sessions[index].date }) {
                plan.sessions[index].purpose = "模型重写的短说明"
                plan.sessions[index].intensity = "模型重写的强度说明"
                plan.sessions[index].workout?.warmup.instructions = "模型重写热身"
            }
            plan.sessions[plan.sessions.firstIndex { $0.date == day(3) }!] = course(on: day(3))
        }
        let beforeFixedRequest = requests
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(requests == beforeFixedRequest + 1 && constrained.state.revisions.count == 1,
              "real store accepts an exact fixed execution echo outside ordinary availability and time budget")
        let fixedInput = lastInput!
        check(!fixedInput.profile.availableDays.contains(AIDate.weekday(AIDate.parse(fixedCourse.date, calendar: calendar)!, calendar: calendar)) && fixedCourse.duration_minutes > fixedInput.profile.minutesPerDay && fixedCourse.duration_minutes > fixedInput.profile.longRunMinutes,
              "integration fixture actually exercises both unavailable-day and ordinary-budget fixed exceptions")
        check(Set(fixedInput.fixed_sessions?.map(\.date) ?? []) == Set([fixedCourse.date, fixedRest.date, confirmed.date]),
              "request includes fixed workout, explicit rest and protected confirmed-future structure")
        check(fixedInput.nearby_fixed_sessions?.map(\.date) == [neighbor.date], "only the immediately adjacent future course enters nearby constraints")
        check((fixedInput.fixed_sessions ?? []).allSatisfy(\.evidence_ids.isEmpty) && (fixedInput.nearby_fixed_sessions ?? []).allSatisfy(\.evidence_ids.isEmpty),
              "local plan and completion evidence IDs are stripped from both request arrays")
        let inputText = String(decoding: try fixedInput.encoded(), as: UTF8.self)
        check(!inputText.contains("local-fixed-evidence") && !inputText.contains("local-completion-evidence") && !inputText.contains("local-neighbor-evidence"),
              "wire encoding never leaks fixed, nearby or completion evidence")
        check(!inputText.contains("private-past-course") && !inputText.contains("private-distant-course") && !inputText.contains("legacy private note"),
              "history outside constraints and private feedback remain outside the model request")
        let inputObject = try JSONSerialization.jsonObject(with: fixedInput.encoded()) as! [String: Any]
        check(["completed", "associations", "revisions", "previous_plan", "current_plan", "subjective_feedback"].allSatisfy { inputObject[$0] == nil },
              "actual generation request has no plan history, completion flags or subjective feedback fields")
        check(constrained.current?.plan.sessions.first(where: { $0.date == fixedCourse.date }) == fixedCourse,
              "original long wording, exact pace/HR alerts and local evidence survive model wording edits")
        check(constrained.current?.plan.sessions.first(where: { $0.date == fixedRest.date }) == fixedRest,
              "fixed rest stays rest in the accepted plan")
        check(constrained.current?.plan.sessions.first(where: { $0.date == day(3) }) == course(on: day(3)),
              "valid new model workout can coexist with exact fixed and confirmed courses")
        check(constrained.current?.plan.sessions.first(where: { $0.date == confirmed.date }) == confirmed && constrained.state.isCompleted(confirmed),
              "future confirmation keeps the exact local course identity and completion evidence")
        check(constrained.current?.fixedScheduleContext?.sessions.contains(fixedCourse) == true && constrained.current?.fixedScheduleContext?.nearby == [neighbor],
              "revision saves the full local constraint snapshot separately from stripped request evidence")
        let fixedRestored = AITrainingStore(fileURL: constrainedFile, service: service)
        check(fixedRestored.current?.fixedScheduleContext == constrained.current?.fixedScheduleContext,
              "fixed and nearby constraint snapshot survives actual store cold restore")
        check(fixedRestored.state.isCompleted(confirmed) && fixedRestored.current?.plan.sessions.contains(confirmed) == true,
              "protected future completion identity survives cold restore")

        transformResponse = nil
        let beforeEditRequest = requests, beforeEditScheduled = RunningArchiveRuntime.shared.scheduled
        var editedCourse = fixedCourse
        editedCourse.workout!.blocks[0].steps[0].step.instructions = "今天按新的手动分段执行"
        editedCourse.workout!.blocks[0].steps[0].step.value += 60
        editedCourse.duration_minutes += 1
        try constrained.editSession(originalDate: editedCourse.date, session: editedCourse)
        check(RunningArchiveRuntime.shared.scheduled > beforeEditScheduled, "manual course edits schedule objective replanning when automatic AI is enabled")
        check(constrained.state.revisions.last?.fixedScheduleContext?.sessions.contains(fixedCourse) == true,
              "editing the calendar does not rewrite the historical constraint snapshot")
        await constrained.generate(archive: archive, journal: journal)
        check(requests == beforeEditRequest + 1 && lastInput?.fixed_sessions?.contains(editedCourse) == false,
              "editing the fixed structure invalidates the fingerprint and sends a new stripped snapshot")
        check(lastInput?.fixed_sessions?.first(where: { $0.date == editedCourse.date })?.workout == editedCourse.workout,
              "new model input reflects edited executable instructions")
        let beforeNearbyRequest = requests
        var editedNeighbor = neighbor; editedNeighbor.purpose = "邻日长距离改动"
        try constrained.editSession(originalDate: editedNeighbor.date, session: editedNeighbor)
        await constrained.generate(archive: archive, journal: journal)
        check(requests == beforeNearbyRequest + 1 && lastInput?.nearby_fixed_sessions?.first?.purpose == editedNeighbor.purpose,
              "changing only a neighboring course invalidates generation even outside the seven-day output")

        let beforeFixedPreparation = requests, beforeFixedPreparationPlan = constrained.current?.id
        var scheduledAfterPreparationEdit = 0
        archive.beforeContext = {
            var changed = editedCourse; changed.purpose = "准备期间改了固定课程"
            try! constrained.editSession(originalDate: changed.date, session: changed)
            scheduledAfterPreparationEdit = RunningArchiveRuntime.shared.scheduled
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(requests == beforeFixedPreparation && constrained.current?.id == beforeFixedPreparationPlan,
              "fixed changes during preparation prevent stale network transmission and preserve the last revision")
        check(RunningArchiveRuntime.shared.scheduled > scheduledAfterPreparationEdit, "preparation conflict itself queues a fresh analysis after the edit notification")
        let beforeFixedResponsePlan = constrained.current?.id
        var scheduledAfterResponseEdit = 0
        mutateDuringResponse = {
            var changed = editedNeighbor; changed.purpose = "响应期间改了邻日课程"
            try! constrained.editSession(originalDate: changed.date, session: changed)
            scheduledAfterResponseEdit = RunningArchiveRuntime.shared.scheduled
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.current?.id == beforeFixedResponsePlan && RunningArchiveRuntime.shared.scheduled > scheduledAfterResponseEdit,
              "nearby changes during the response discard stale output and requeue without overwriting the plan")

        let beforeViolation = constrained.current?.id, beforeViolationCount = constrained.state.revisions.count
        transformResponse = { sent, plan in
            let fixedDate = sent.fixed_sessions!.first(where: { $0.kind != .rest })!.date
            let index = plan.sessions.firstIndex { $0.date == fixedDate }!
            plan.sessions[index] = .rest(on: fixedDate)
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.current?.id == beforeViolation && constrained.state.revisions.count == beforeViolationCount && constrained.errorMessage != nil,
              "model replacing a fixed workout is rejected while the old revision and fixed overrides remain intact")
        transformResponse = { _, plan in
            let index = plan.sessions.firstIndex { $0.date == day(3) }!
            plan.sessions[index] = course(on: day(3), minutes: 45)
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.current?.id == beforeViolation && constrained.errorMessage != nil,
              "fixed-course budget exemption is not extended to a newly generated ordinary workout")
        transformResponse = { _, plan in
            var generated = course(on: day(3))
            generated.workout!.blocks[0].steps[0].step.pace_min = 280
            generated.workout!.blocks[0].steps[0].step.pace_max = 310
            plan.sessions[plan.sessions.firstIndex { $0.date == generated.date }!] = generated
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.current?.id == beforeViolation && constrained.errorMessage != nil,
              "user precise alerts do not authorize uncalibrated precise pace on a new model workout")
        transformResponse = { _, plan in
            plan.sessions[plan.sessions.firstIndex { $0.date == day(6) }!] = course(on: day(6), kind: .tempo)
        }
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.current?.id == beforeViolation && constrained.errorMessage?.contains("连续") == true,
              "new key workout adjacent to a fixed neighboring long run is rejected by the real store")
        transformResponse = nil
        var firstKey = editedCourse; firstKey.kind = .tempo
        try constrained.editSession(originalDate: firstKey.date, session: firstKey)
        let secondKey = course(on: fixedRest.date, minutes: 30, kind: .long)
        try constrained.editSession(originalDate: fixedRest.date, session: secondKey)
        await constrained.generate(archive: archive, journal: journal, force: true)
        check(constrained.state.revisions.count == beforeViolationCount + 1 && constrained.errorMessage == nil,
              "two adjacent user-fixed key courses are retained rather than blocking generation")
        check(constrained.current?.plan.limitations.contains(where: { $0.contains("均有固定关键课程") }) == true,
              "accepted consecutive fixed courses carry a short scheduling notice")

        // The request window also depends on raw activities excluded from AI analysis,
        // and on local midnight; neither change needs to alter the persistent input fingerprint.
        var windowClock = calendar.date(bySettingHour: 23, minute: 59, second: 0, of: today)!
        let yesterdayMorning = calendar.date(bySettingHour: 9, minute: 0, second: 0,
            of: calendar.date(byAdding: .day, value: -1, to: today)!)!
        let windowRun = ArchiveActivity(preview: WorkoutPreview(id: "window-yesterday", date: yesterdayMorning,
            distanceKm: 6, duration: 2400, avgHeartRate: 140, maxHeartRate: 150, avgPower: nil))
        let excludedTodayRun = ArchiveActivity(preview: WorkoutPreview(id: "window-excluded-today",
            date: calendar.date(bySettingHour: 10, minute: 0, second: 0, of: today)!,
            distanceKm: 3, duration: 1200, avgHeartRate: 135, maxHeartRate: 145, avgPower: nil))
        let windowArchive = ArchiveStore(); windowArchive.activities = [windowRun]
        var windowDisk = AITrainingDiskState(); windowDisk.configuration.enabled = true; windowDisk.configuration.automatic = true
        let windowFile = root.appendingPathComponent("window-plans.json")
        try JSONEncoder().encode(windowDisk).write(to: windowFile)
        let windowStore = AITrainingStore(fileURL: windowFile, service: service, now: { windowClock })
        await windowStore.generate(archive: windowArchive, journal: journal, force: true)
        check(windowStore.state.revisions.count == 1 && lastInput?.plan_start == AIDate.key(today, calendar: calendar),
              "window fixture has only yesterday's morning run and initially plans from today at 23:59")
        let initialWindowPlan = windowStore.current?.id, initialWindowFingerprint = windowStore.state.lastFingerprint
        let originalWindowIDs = Set(windowArchive.analysisActivities.map(\.id))
        let beforeWindowPreparation = requests, beforeWindowPreparationForce = RunningArchiveRuntime.shared.forced
        windowArchive.beforeContext = {
            windowArchive.excludedIDs = [excludedTodayRun.id]
            windowArchive.activities.append(excludedTodayRun)
        }
        await windowStore.generate(archive: windowArchive, journal: journal, force: true)
        check(Set(windowArchive.analysisActivities.map(\.id)) == originalWindowIDs && requests == beforeWindowPreparation && windowStore.current?.id == initialWindowPlan,
              "excluded today's run arriving during preparation changes the planning window without changing analysis IDs or sending stale input")
        check(RunningArchiveRuntime.shared.forced == beforeWindowPreparationForce + 1,
              "preparation-window conflict schedules one forced replacement request")

        windowArchive.activities = [windowRun]; windowArchive.excludedIDs = []
        let beforeWindowResponse = requests, beforeWindowResponseForce = RunningArchiveRuntime.shared.forced
        mutateDuringResponse = {
            windowArchive.excludedIDs = [excludedTodayRun.id]
            windowArchive.activities.append(excludedTodayRun)
        }
        await windowStore.generate(archive: windowArchive, journal: journal, force: true)
        check(Set(windowArchive.analysisActivities.map(\.id)) == originalWindowIDs && requests == beforeWindowResponse + 1 && windowStore.current?.id == initialWindowPlan,
              "excluded today's run arriving with the model response discards the old window even when objective IDs are unchanged")
        check(RunningArchiveRuntime.shared.forced == beforeWindowResponseForce + 1 && windowStore.state.lastFingerprint == initialWindowFingerprint,
              "response-window conflict forces a new request and never commits the stale fingerprint")

        windowArchive.activities = [windowRun]; windowArchive.excludedIDs = []
        let beforeMidnightResponse = requests, beforeMidnightForce = RunningArchiveRuntime.shared.forced
        mutateDuringResponse = { windowClock = calendar.date(byAdding: .minute, value: 2, to: windowClock)! }
        await windowStore.generate(archive: windowArchive, journal: journal, force: true)
        check(requests == beforeMidnightResponse + 1 && !calendar.isDate(windowClock, inSameDayAs: today) && windowStore.current?.id == initialWindowPlan,
              "injected 23:59-to-00:01 clock rollover rejects a response for yesterday's planning window")
        check(RunningArchiveRuntime.shared.forced == beforeMidnightForce + 1 && windowStore.state.revisions.count == 1,
              "midnight rollover queues exactly one forced replacement and preserves the saved revision")
        let beforeIdleNextDay = requests, beforeIdleNextDayForce = RunningArchiveRuntime.shared.forced
        await windowStore.generate(archive: windowArchive, journal: journal)
        check(requests == beforeIdleNextDay && RunningArchiveRuntime.shared.forced == beforeIdleNextDayForce && windowStore.state.lastFingerprint == initialWindowFingerprint,
              "an ordinary next-day check with no new eligible runs does not trigger another paid model request merely because the date changed")

        var standalone = AITrainingDiskState()
        standalone.configuration.enabled = false
        let standaloneFile = root.appendingPathComponent("standalone.json")
        try JSONEncoder().encode(standalone).write(to: standaloneFile)
        let offline = AITrainingStore(fileURL: standaloneFile, service: service)
        var course = AITrainingSession(date: "2000-01-01", kind: .easy, duration_minutes: 15,
            intensity: "轻松", purpose: "规律跑步", steps: [], evidence_ids: ["source-run"], workout: RunWorkoutStructure())
        let courseID = try offline.saveCourse(name: "轻松跑", session: course)
        let tomorrow = AIDate.key(calendar.date(byAdding: .day, value: 1, to: now)!, calendar: calendar)
        try offline.scheduleCourse(id: courseID, on: tomorrow, replacing: nil, allowRaceOverride: false)
        check(offline.current == nil && offline.state.scheduledSessions.count == 1, "manual course works with AI disabled and no plan")
        check(offline.state.watchSessions().count == 1, "manual course enters same Watch queue")
        course.purpose = "edited template"
        try offline.saveCourse(name: "轻松跑改版", session: course, replacing: courseID)
        check(offline.state.scheduledSessions.first?.purpose == "规律跑步", "template edits do not mutate placed course")
        let reloaded = AITrainingStore(fileURL: standaloneFile, service: service)
        check(reloaded.state.courseTemplates?.first?.name == "轻松跑改版", "template survives actual store cold restore")
        check(reloaded.state.scheduledSessions.first?.date == tomorrow, "manual schedule survives cold restore")
        try reloaded.deleteCourse(id: courseID)
        check(reloaded.state.courseTemplates?.isEmpty == true && reloaded.state.scheduledSessions.count == 1, "deleting template preserves placed course")
        let restoredPlan = AITrainingStore(fileURL: file, service: service)
        check(restoredPlan.current?.profileContext == store.state.profile, "AI generation profile survives restore")

        var transactionDisk = AITrainingDiskState()
        transactionDisk.configuration.enabled = false
        let firstCourse = self.course(on: day(1), evidence: ["source-evidence"])
        let secondCourse = self.course(on: day(3), minutes: 25)
        let firstTarget = AIDate.key(calendar.date(byAdding: .day, value: 7, to: AIDate.parse(firstCourse.date, calendar: calendar)!)!, calendar: calendar)
        transactionDisk.manualOverrides = [firstCourse, secondCourse, self.course(on: firstTarget, minutes: 30)].map { .init(session: $0, editedAt: now) }
        let transactionDirectory = root.appendingPathComponent("transactions")
        try FileManager.default.createDirectory(at: transactionDirectory, withIntermediateDirectories: true)
        let transactionFile = transactionDirectory.appendingPathComponent("plans.json")
        try JSONEncoder().encode(transactionDisk).write(to: transactionFile)
        let transaction = AITrainingStore(fileURL: transactionFile, service: service)
        let beforeTransactionRequests = requests
        let copyPreview = try transaction.previewScheduleAdjustment(.copyWeek(starting: firstCourse.date))
        let beforeCopyBytes = try Data(contentsOf: transactionFile), beforeCopySessions = transaction.state.scheduledSessions
        rejects("batch copy requires explicit replacement consent") { try transaction.applyScheduleAdjustment(copyPreview) }
        check(transaction.state.scheduledSessions == beforeCopySessions && (try! Data(contentsOf: transactionFile)) == beforeCopyBytes,
              "rejected replacement neither partly mutates in-memory courses nor writes the disk file")
        try transaction.applyScheduleAdjustment(copyPreview, replaceExisting: true)
        check(copyPreview.changes.allSatisfy { change in transaction.state.scheduledSessions.contains(change.after) },
              "successful copy commits every previewed destination through the real store wrapper")
        check(transaction.state.scheduledSessions.contains(firstCourse) && transaction.state.scheduledSessions.contains(secondCourse),
              "batch copy retains original source courses")
        check(transaction.state.scheduledSessions.first(where: { $0.date == firstTarget })?.evidence_ids.isEmpty == true,
              "copied courses do not inherit source evidence or completion identity")
        let transactionReloaded = AITrainingStore(fileURL: transactionFile, service: service)
        check(transactionReloaded.state.scheduledSessions == transaction.state.scheduledSessions,
              "all copied destinations survive an actual store cold restore")

        let swap = TrainingScheduleAdjustmentOperation.swap(first: firstCourse.date, second: secondCourse.date)
        let staleSwap = try transaction.previewScheduleAdjustment(swap)
        var changedSource = firstCourse; changedSource.purpose = "预览后更新课程"
        try transaction.editSession(originalDate: firstCourse.date, session: changedSource)
        let afterSourceEditBytes = try Data(contentsOf: transactionFile), afterSourceEditSessions = transaction.state.scheduledSessions
        rejects("stale batch preview is rejected after a source course edit") { try transaction.applyScheduleAdjustment(staleSwap) }
        check(transaction.state.scheduledSessions == afterSourceEditSessions && (try! Data(contentsOf: transactionFile)) == afterSourceEditBytes,
              "stale transaction failure persists no partial swap and leaves the newer user edit intact")
        let freshSwap = try transaction.previewScheduleAdjustment(swap)
        try transaction.applyScheduleAdjustment(freshSwap)
        check(freshSwap.changes.allSatisfy { transaction.state.scheduledSessions.contains($0.after) },
              "confirmed fresh swap saves both changed dates together")

        let failingSwap = try transaction.previewScheduleAdjustment(swap)
        let beforeWriteFailure = transaction.state.scheduledSessions
        let backupDirectory = root.appendingPathComponent("transactions-saved")
        try FileManager.default.moveItem(at: transactionDirectory, to: backupDirectory)
        let durableFile = backupDirectory.appendingPathComponent("plans.json"), durableBytes = try Data(contentsOf: durableFile)
        try Data("test-only path obstruction".utf8).write(to: transactionDirectory)
        rejects("filesystem write failure propagates from the batch store wrapper") { try transaction.applyScheduleAdjustment(failingSwap) }
        check(transaction.state.scheduledSessions == beforeWriteFailure,
              "failed persistence never publishes a partly applied in-memory batch")
        check((try! Data(contentsOf: durableFile)) == durableBytes,
              "failed persistence preserves the previously durable course file")
        let afterWriteFailure = AITrainingStore(fileURL: durableFile, service: service)
        check(afterWriteFailure.state.scheduledSessions == beforeWriteFailure,
              "cold restore after failed persistence recovers exactly the previously committed batch")
        check(requests == beforeTransactionRequests, "AI-disabled batch operations do not send model requests")
        print("PASS: \(checks) real AITrainingStore objective/fixed input, concurrent invalidation, identity, budget/spacing, cold restore and atomic schedule integration checks; fake OS/HealthKit and HTTP only")
    }
}
