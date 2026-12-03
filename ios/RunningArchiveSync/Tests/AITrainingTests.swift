import Foundation

final class DeepSeekMockProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main struct AITrainingTests {
    static func main() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = AIDate.parse("2026-10-19", calendar: calendar)!
        var profile = AITrainingProfile()
        profile.availableDays = [1, 3, 5, 7]
        profile.longRunDay = 7
        func plan() -> AITrainingPlan {
            let sessions = (0..<7).map { offset -> AITrainingSession in
                let date = calendar.date(byAdding: .day, value: offset, to: start)!
                let running = profile.availableDays.contains(AIDate.weekday(date, calendar: calendar))
                return AITrainingSession(date: AIDate.key(date, calendar: calendar), kind: running ? .easy : .rest,
                    duration_minutes: running ? 40 : 0, distance_km: nil,
                    intensity: "示例强度", purpose: "示例目的",
                    steps: running ? [AITrainingStep(phase: "热身", minutes: 5, instructions: "步骤一"),
                                      AITrainingStep(phase: "主体", minutes: 30, instructions: "步骤二"),
                                      AITrainingStep(phase: "放松", minutes: 5, instructions: "步骤三")] : [],
                    evidence_ids: ["run-1"])
            }
            return AITrainingPlan(schema_version: 1, stage: "示例阶段", summary: "示例依据",
                run_review: "示例分析", sessions: sessions, adjustments: [], limitations: ["仅测试数据"])
        }
        func validate(_ value: AITrainingPlan) throws {
            try value.validate(profile: profile, start: start, evidenceIDs: ["run-1"], calendar: calendar)
        }
        func rejects(_ edit: (inout AITrainingPlan) -> Void) {
            var value = plan()
            edit(&value)
            do { try validate(value); fatalError("Invalid plan was accepted") } catch {}
        }
        try validate(plan())
        rejects { $0.sessions.removeLast() }
        rejects { $0.sessions[1].date = $0.sessions[0].date }
        rejects { $0.sessions[0].date = "2026-02-30" }
        rejects { $0.sessions[0].duration_minutes = 200 }
        rejects { $0.sessions[0].steps[0].minutes = 9 }
        rejects { $0.sessions[0].steps[0].minutes = -5 }
        rejects { $0.sessions[0].steps[0].phase = "无热身" }
        rejects { $0.sessions[0].distance_km = .nan }
        rejects { $0.sessions[0].evidence_ids = ["invented-run"] }
        rejects { $0.sessions[0].pace_seconds_per_km_min = 300 }
        rejects { $0.sessions[0].pace_seconds_per_km_min = 400; $0.sessions[0].pace_seconds_per_km_max = 300 }
        rejects { $0.sessions[1].kind = .easy; $0.sessions[1].duration_minutes = 40; $0.sessions[1].steps = $0.sessions[0].steps }
        rejects { $0.sessions[1].distance_km = 5 }
        rejects { $0.adjustments = [AITrainingAdjustment(date: "2027-01-01", change: "改变", reason: "原因", evidence_ids: [])] }
        // Regression: Nov 8 race must survive a 50-minute weekday budget and Saturday long run.
        let raceStart = AIDate.parse("2026-11-03", calendar: calendar)!
        var raceProfile = AITrainingProfile()
        raceProfile.targetDate = AIDate.parse("2026-11-08", calendar: calendar)!
        raceProfile.targetDistanceKm = 42.195
        raceProfile.targetSeconds = 12000
        raceProfile.availableDays = [2, 4, 6]
        raceProfile.minutesPerDay = 50
        raceProfile.longRunDay = 6
        raceProfile.longRunMinutes = 90
        var racePlan = plan()
        racePlan.sessions = (0..<7).map { .rest(on: AIDate.key(calendar.date(byAdding: .day, value: $0, to: raceStart)!, calendar: calendar)) }
        func raceValid(_ value: AITrainingPlan, _ p: AITrainingProfile? = nil) throws {
            try value.validate(profile: p ?? raceProfile, start: raceStart, evidenceIDs: [], calendar: calendar)
        }
        do { try raceValid(racePlan); fatalError("Race date accepted as rest") } catch {}
        var race = racePlan.sessions[5]
        race.kind = .race; race.distance_km = 42.195; race.duration_minutes = 210
        race.steps = [.init(phase: "热身", minutes: 5, instructions: "准备"),
                      .init(phase: "主体", minutes: 200, instructions: "比赛"),
                      .init(phase: "放松", minutes: 5, instructions: "步行")]
        racePlan.sessions[5] = race
        try raceValid(racePlan)
        var untimedRace = raceProfile; untimedRace.targetSeconds = nil
        try raceValid(racePlan, untimedRace)
        var wrongDistance = racePlan; wrongDistance.sessions[5].distance_km = 5
        do { try raceValid(wrongDistance); fatalError("Shortened race accepted") } catch {}
        var wrongKind = racePlan; wrongKind.sessions[5].kind = .easy
        do { try raceValid(wrongKind); fatalError("Race replaced by easy accepted") } catch {}
        var wrongDay = racePlan; wrongDay.sessions[4] = race; wrongDay.sessions[4].date = "2026-11-07"
        do { try raceValid(wrongDay); fatalError("Non-target race bypassed ordinary budget") } catch {}
        var noRace = raceProfile; noRace.targetDate = nil
        do { try raceValid(racePlan, noRace); fatalError("Undated goal bypassed availability") } catch {}
        var raceV2 = racePlan; raceV2.schema_version = 2; raceV2.sessions[5].steps = []
        raceV2.sessions[5].workout = RunWorkoutStructure(warmup: .init(value: 300),
            blocks: [.init(steps: [.init(step: .init(goal: .distance, value: 42195, estimated_seconds: 12000))])], cooldown: .init(value: 300))
        try raceValid(raceV2)
        try raceV2.validateAnalysis(nil) // A target time is not permission to invent a pace alert.
        _ = try raceV2.sessions[5].resolvedWorkout()
        var shortRace = raceV2
        shortRace.sessions[5].workout!.blocks[0].steps[0].step.value = 5000
        do { try raceValid(shortRace); fatalError("Race display distance differed from Watch execution") } catch {}
        var badStructure = raceV2; badStructure.sessions[5].duration_minutes = 200
        do { try raceValid(badStructure); fatalError("Race bypassed segment validation") } catch {}
        // An elapsed target remains context, even without evidence that the user raced.
        let afterRace = AIDate.parse("2026-11-09", calendar: calendar)!
        try raceProfile.validate(now: afterRace)
        assert(raceProfile.targetDate == AIDate.parse("2026-11-08", calendar: calendar))
        var postRacePlan = raceV2
        postRacePlan.stage = "规律训练"
        postRacePlan.sessions = (0..<7).map { .rest(on: AIDate.key(calendar.date(byAdding: .day, value: $0, to: afterRace)!, calendar: calendar)) }
        let ordinaryWorkout = RunWorkoutStructure(warmup: .init(value: 300),
            blocks: [.init(steps: [.init(step: .init(value: 1200))])], cooldown: .init(value: 300))
        postRacePlan.sessions[1] = AITrainingSession(date: "2026-11-10", kind: .easy, duration_minutes: 30,
            intensity: "可以完整交谈", purpose: "保持规律跑步", steps: [], evidence_ids: [], workout: ordinaryWorkout)
        func postRaceValid(_ value: AITrainingPlan) throws {
            try value.validate(profile: raceProfile, start: afterRace, evidenceIDs: [], calendar: calendar)
        }
        try postRaceValid(postRacePlan)
        assert(!postRacePlan.sessions.contains { $0.kind == .race }) // No participation/completion was inferred.
        assert(postRacePlan.sessions.first?.date == "2026-11-09" && postRacePlan.sessions.last?.date == "2026-11-15")
        var backdated = postRacePlan; backdated.sessions[0].date = "2026-11-08"
        do { try postRaceValid(backdated); fatalError("Past event was inserted into future plan") } catch {}
        var oversizedAfterRace = postRacePlan
        oversizedAfterRace.sessions[1].duration_minutes = 210
        do { try postRaceValid(oversizedAfterRace); fatalError("Past event disabled ordinary training budget") } catch {}
        // Future target-day constraints still apply on the eve of the same race.
        try raceProfile.validate(now: raceStart)
        var futureRaceRest = raceV2; futureRaceRest.sessions[5] = .rest(on: "2026-11-08")
        do { try raceValid(futureRaceRest); fatalError("Future race may not become rest") } catch {}
        assert(AITrainingPrompt.system.contains("不得把日期已过当作已参赛或已完赛的证明"))
        assert(AITrainingPrompt.system.contains("未读取到对应跑步同样不能证明用户未参赛"))
        var briefPlan = plan()
        do { try briefPlan.validatePresentation(); fatalError("Fresh output accepted without brief") } catch {}
        briefPlan.brief = .init(focus: "赛前减少训练量", observations: ["近期长跑较多，留出恢复时间"], actions: ["11月8日参加目标赛事"])
        try briefPlan.validatePresentation()
        var verbose = briefPlan; verbose.brief!.actions = [String(repeating: "字", count: 91)]
        do { try verbose.validatePresentation(); fatalError("Long wall of text accepted") } catch {}
        verbose = briefPlan; verbose.brief!.observations = ["fullEffortConfirmed=true"]
        do { try verbose.validatePresentation(); fatalError("Internal field accepted in reading layer") } catch {}
        verbose = briefPlan; verbose.brief!.actions = []
        do { try verbose.validatePresentation(); fatalError("Empty actions accepted") } catch {}
        let legacyBrief = try JSONDecoder().decode(AITrainingPlan.self, from: JSONEncoder().encode(plan()))
        assert(legacyBrief.brief == nil)
        let briefRestored = try JSONDecoder().decode(AITrainingPlan.self, from: JSONEncoder().encode(briefPlan))
        assert(briefRestored == briefPlan)
        assert(AIDate.weekday(start, calendar: calendar) == 1)
        assert(AIDate.parse("2026-02-30", calendar: calendar) == nil)
        assert(AIDate.parse("2026-1-1", calendar: calendar) == nil)
        assert(AITrainingProfile.targetTime("01:45:00") == 6300)
        assert(AITrainingProfile.targetTime("1:99:00") == nil)
        assert(AITrainingProfile.targetTime("1::00") == nil)
        assert(AITrainingProfile.targetTime("00:00:00") == nil)

        func run(_ date: String, _ km: Double, _ seconds: Double) -> ArchiveActivity {
            ArchiveActivity(preview: WorkoutPreview(id: date + String(km), date: AIDate.parse(date, calendar: calendar)!,
                distanceKm: km, duration: seconds, avgHeartRate: nil, maxHeartRate: nil, avgPower: nil))
        }
        let year = YearlyReport(year: 2024,
            activities: [run("2024-02-29", 10, 3600), run("2024-02-29", 5, 1200), run("2025-01-01", 100, 30000)],
            now: AIDate.parse("2024-06-01", calendar: calendar)!, calendar: calendar)
        assert(year.distance == 15 && year.activeDays == 1 && year.activities.count == 2)
        assert(year.paceText == "5′20″" && year.seconds == 4800)
        assert(year.months.count == 12 && year.months.reduce(0) { $0 + $1.distance } == year.distance)
        let emptyYear = YearlyReport(year: 2023, activities: [], calendar: calendar)
        assert(emptyYear.distance == 0 && emptyYear.paceText == "—")

        let recordRun = run("2024-04-01", 5.1, 1000)
        let fasterRun = run("2024-05-01", 5.0, 900)
        let tooLong = run("2024-06-01", 5.2, 800)
        var journal = JournalData()
        journal.annotations[fasterRun.id] = RunAnnotation(excludeFromRecords: true)
        journal.analyses[recordRun.id] = EffortAnalysis(analyzedAt: start, efforts: [
            DistanceEffort(distance: .five, seconds: 880, startElapsed: 20, endElapsed: 900)
        ])
        let personalRecords = AIPersonalRecord.collect(activities: [recordRun, fasterRun, tooLong], journal: journal, calendar: calendar)
        assert(personalRecords.count == 2)
        assert(personalRecords[0].activity_id == recordRun.id && personalRecords[0].seconds == 1000)
        assert(personalRecords[0].recorded_activity_distance_km == 5.1)
        assert(personalRecords[1].seconds == 880 && personalRecords[1].method.hasPrefix("gps_best_segment"))
        assert(personalRecords.allSatisfy { !$0.official_result_verified && $0.date == "2024-04-01" })
        let overview = ArchiveOverviewSnapshot(summary: ArchiveSummary(totalDistanceKm: 5.1, yearlyDistanceKm: 5.1,
            marathonPb: nil, marathonPbName: nil, halfMarathonPb: nil, halfMarathonPbName: nil, raceCount: 0, marathonCount: 0),
            activities: [recordRun])
        let restoredOverview = try JSONDecoder().decode(ArchiveOverviewSnapshot.self, from: JSONEncoder().encode(overview))
        assert(restoredOverview.activities == overview.activities && restoredOverview.summary.totalDistanceKm == 5.1)

        var input = AITrainingInput(task: "analyze_runs_and_generate_plan", time_zone: calendar.timeZone.identifier,
            today: "2026-10-18", plan_start: "2026-10-19", plan_end: "2026-10-25",
            profile: profile, lookback_start: "2026-09-06", workouts: [
                AIWorkoutSummary(id: "run-1", start: start, date: "2026-10-18", distance_km: 10, active_seconds: 3600,
                    pace_seconds_per_km: 360, average_heart_rate_bpm: nil, max_heart_rate_bpm: nil,
                    average_power_watts: nil, average_cadence_spm: nil)
            ], weeks: [], latest_details: [], references: [], data_notes: ["心率未记录"])
        input.personal_records = personalRecords
        assert(input.evidenceIDs.contains(recordRun.id))
        let firstHash = try input.fingerprint()
        let secondHash = try input.fingerprint()
        assert(firstHash == secondHash)
        var changed = input
        changed.profile.goal = "不同目标"
        let changedHash = try changed.fingerprint()
        assert(firstHash != changedHash)
        let day = AIDate.parse("2026-10-16", calendar: calendar)!
        let daily = AIRecoveryContext.daily([
            AIBackgroundPoint(date: day.addingTimeInterval(3600), value: 55, source: "private.watch.source"),
            AIBackgroundPoint(date: day.addingTimeInterval(3600), value: 55, source: "private.watch.source"),
            AIBackgroundPoint(date: day.addingTimeInterval(7200), value: 65, source: "private.watch.source"),
            AIBackgroundPoint(date: day.addingTimeInterval(3600), value: 35, source: "second.importer"),
            AIBackgroundPoint(date: day.addingTimeInterval(9000), value: .nan, source: "private.watch.source")
        ], metric: "resting_heart_rate", unit: "bpm", calendar: calendar)
        assert(daily.count == 1 && daily[0].median == 60 && daily[0].sample_count == 2)
        let sleepStart = AIDate.parse("2026-10-15", calendar: calendar)!.addingTimeInterval(12 * 3600)
        let nightStart = AIDate.parse("2026-10-15", calendar: calendar)!.addingTimeInterval(23 * 3600)
        let morning = day.addingTimeInterval(7 * 3600)
        let latestStart = day.addingTimeInterval(23 * 3600)
        let latestEnd = calendar.date(byAdding: .day, value: 1, to: day)!.addingTimeInterval(7 * 3600)
        let sleep = AIRecoveryContext.sleep([
            AISleepInterval(start: nightStart, end: morning, source: "private.watch.source"),
            AISleepInterval(start: nightStart, end: day.addingTimeInterval(3 * 3600), source: "private.watch.source"),
            AISleepInterval(start: nightStart, end: morning.addingTimeInterval(-3600), source: "second.importer"),
            AISleepInterval(start: latestStart, end: latestEnd, source: "private.watch.source")
        ], start: sleepStart, end: latestEnd.addingTimeInterval(2 * 3600), calendar: calendar)
        assert(sleep.count == 2 && sleep[0].asleep_minutes == 480 && sleep[1].asleep_minutes == 480)
        assert(!sleep[0].partial_window && sleep[1].partial_window)
        let emptySleep = AIRecoveryContext.sleep([], start: sleepStart, end: latestEnd, calendar: calendar)
        assert(emptySleep.isEmpty)
        input.recovery_context = AIRecoveryContext(daily_metrics: daily, sleep_windows: sleep,
            latest_body_mass: AIBodyMeasurement(date: day, kilograms: 65),
            other_workouts: [AIOtherWorkout(date: day, kind: "cycling", active_seconds: 1800, energy_kcal: 250)], notes: [])
        let inputJSON = String(decoding: try input.encoded(), as: UTF8.self)
        assert(!inputJSON.contains("private.watch.source") && !inputJSON.contains("second.importer"))
        assert(inputJSON.contains("recovery_context") && inputJSON.contains("partial_window"))
        assert(!inputJSON.contains("latitude") && !inputJSON.contains("longitude") && !inputJSON.contains("apiKey"))
        assert(!inputJSON.contains("\"average_heart_rate_bpm\":0"))
        let payload = try JSONSerialization.jsonObject(with: input.encoded()) as! [String: Any]
        assert(payload["current_plan"] == nil && payload["completed"] == nil)
        let objectiveFingerprint = try input.fingerprint()
        input.subjective_feedback = [RunSubjectiveFeedback(id: "feedback:legacy-run", activity_id: "legacy-run",
            workout_start: day, effort_1_to_10: 9, feeling: nil, post_run_fatigue: nil,
            ratings_recorded_at: day, ratings_updated_at: day, note: "private legacy feedback", note_updated_at: day)]
        let legacyInputJSON = String(decoding: try input.encoded(), as: UTF8.self)
        assert(!legacyInputJSON.contains("subjective_feedback") && !legacyInputJSON.contains("private legacy feedback"))
        assert(!input.evidenceIDs.contains("feedback:legacy-run"))
        let legacyFingerprint = try input.fingerprint()
        assert(legacyFingerprint == objectiveFingerprint)
        input.subjective_feedback = nil
        assert(!AITrainingPrompt.system.contains("completed") && !AITrainingPrompt.system.contains("相较原计划"))
        assert(!AITrainingPrompt.system.contains("adjustments"))
        assert(AITrainingConfiguration().endpoint?.absoluteString == "https://api.deepseek.com/chat/completions")
        var invalidURL = AITrainingConfiguration()
        invalidURL.baseURL = "http://api.deepseek.com"
        assert(invalidURL.endpoint == nil)
        invalidURL.baseURL = "https://api.deepseek.com?key=secret"
        assert(invalidURL.endpoint == nil)

        let evidence = AnalysisEvidence(id: "analysis:run-1:load", metric: "edwards_load",
            value: AnalysisValue(value: 100, unit: "AU", method: "edwards-trimp-v1", coverage: 1, complete: true),
            activity_ids: ["run-1"], start: start, end: start)
        var context = TrainingAnalysisContext(version: AnalysisMethod.version, as_of: start,
            maximum_heart_rate_bpm: nil, heart_rate_calibration_date: nil, calibration_method: "unavailable",
            evidence: [evidence], weeks: [], load_days: [], recovery: [], aerobic: [], form: [], performances: [], limitations: ["test"])
        input.training_analysis = context
        assert(input.evidenceIDs.contains(evidence.id))
        var numericPlan = plan()
        numericPlan.sessions[0].pace_seconds_per_km_min = 300
        numericPlan.sessions[0].pace_seconds_per_km_max = 360
        do { try numericPlan.validateAnalysis(context); fatalError("uncalibrated exact pace accepted") } catch {}
        try plan().validateAnalysis(context)
        context.performances = [AnalysisPerformance(activityID: "run-1", date: start, distanceKm: 10, elapsedSeconds: 2400, index: 51.94, fullEffortConfirmed: true)]
        try numericPlan.validateAnalysis(context)
        var referenced = plan(); referenced.sessions[0].evidence_ids = [evidence.id]
        try referenced.validate(profile: profile, start: start, evidenceIDs: input.evidenceIDs, calendar: calendar)
        let withAnalysis = String(decoding: try input.encoded(), as: UTF8.self)
        assert(withAnalysis.contains("training_analysis") && withAnalysis.contains("coverage"))
        assert(!withAnalysis.contains("sourceGroups") && !withAnalysis.contains("deviceKey") && !withAnalysis.contains("latitude"))
        let oldRevision = "{\"id\":\"old\",\"createdAt\":0,\"model\":\"legacy\",\"promptVersion\":\"v4\",\"inputFingerprint\":\"old\",\"plan\":" + String(decoding: try JSONEncoder().encode(plan()), as: UTF8.self) + "}"
        let restoredLegacyRevision = try JSONDecoder().decode(AIPlanRevision.self, from: Data(oldRevision.utf8))
        assert(restoredLegacyRevision.analysisContext == nil)
        context.heart_rate_reference = AnalysisCalibration(automaticAge: 40, automaticAgeDate: start).reference(at: start)
        context.calibration_method = context.heart_rate_reference!.method
        context.maximum_heart_rate_bpm = context.heart_rate_reference!.bpm
        context.preferred_apple_heart_rate_zones = AnalysisAppleHeartRateZones(source: "system", scope: "current_preference", zones: [
            .init(index: 0, lowerBPM: nil, upperBPM: 120), .init(index: 1, lowerBPM: 120, upperBPM: 150), .init(index: 2, lowerBPM: 150, upperBPM: nil)])
        input.training_analysis = context
        let automaticPayload = String(decoding: try input.encoded(), as: UTF8.self)
        assert(automaticPayload.contains("tanaka_208_minus_0_7_age") && automaticPayload.contains("preferred_apple_heart_rate_zones"))
        assert(!automaticPayload.contains("birthDate") && !automaticPayload.contains("sourceGroups"))
        assert(AITrainingPrompt.system.contains("不得用Apple区间序号乘Edwards权重") && AITrainingPrompt.system.contains("heart_rate_reference.estimated=true"))
        let contextRoundTrip = try JSONDecoder().decode(TrainingAnalysisContext.self, from: JSONEncoder().encode(context))
        assert(contextRoundTrip.heart_rate_reference?.estimated == true && contextRoundTrip.preferred_apple_heart_rate_zones?.source == "system")
        input.training_analysis = nil

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeepSeekMockProtocol.self]
        let service = DeepSeekTrainingService(session: URLSession(configuration: config))
        DeepSeekMockProtocol.handler = { request in
            assert(request.httpMethod == "GET" && request.httpBody == nil)
            assert(request.url?.absoluteString == "https://api.deepseek.com/models")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer models-test-key")
            return (200, Data("{\"data\":[{\"id\":\"deepseek-flash\",\"owned_by\":\"deepseek\"},{\"id\":\"another-chat-model\",\"name\":\"Provider Model Name\"},{\"id\":\"deepseek-flash\"}]}".utf8))
        }
        let models = try await service.availableModels(configuration: AITrainingConfiguration(), key: "models-test-key")
        assert(models.map(\.id) == ["another-chat-model", "deepseek-flash"])
        assert(models[0].displayName == "Provider Model Name")
        var v1 = AITrainingConfiguration()
        v1.baseURL += "/v1"
        assert(v1.modelsEndpoint?.absoluteString == "https://api.deepseek.com/v1/models")
        DeepSeekMockProtocol.handler = { _ in (200, Data("{\"data\":[]}".utf8)) }
        do {
            _ = try await service.availableModels(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Empty model list accepted")
        } catch {}
        DeepSeekMockProtocol.handler = { _ in (401, Data("do-not-echo-token".utf8)) }
        do {
            _ = try await service.availableModels(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Unauthorized model listing accepted")
        } catch { assert(!error.localizedDescription.contains("do-not-echo-token")) }
        var responsePlan = plan()
        responsePlan.schema_version = 2
        for index in responsePlan.sessions.indices where responsePlan.sessions[index].kind != .rest {
            let structure = try RunWorkoutStructure.legacy(responsePlan.sessions[index])
            responsePlan.sessions[index].applyWorkout(structure)
        }
        try validate(responsePlan)
        var nestedPace = responsePlan
        nestedPace.sessions[0].workout!.blocks[0].steps[0].step.pace_min = 300
        nestedPace.sessions[0].workout!.blocks[0].steps[0].step.pace_max = 360
        do { try nestedPace.validateAnalysis(nil); fatalError("Nested uncalibrated pace accepted") } catch {}
        var inventedHeartRate = responsePlan
        inventedHeartRate.sessions[0].workout!.warmup.heart_rate_min = 130
        inventedHeartRate.sessions[0].workout!.warmup.heart_rate_max = 150
        do { try inventedHeartRate.validateAnalysis(context); fatalError("Invented heart rate target accepted") } catch {}
        var freshResponse = try JSONSerialization.jsonObject(with: JSONEncoder().encode(responsePlan)) as! [String: Any]
        freshResponse.removeValue(forKey: "adjustments")
        let planJSON = String(decoding: try JSONSerialization.data(withJSONObject: freshResponse), as: UTF8.self)
        let freshDecoded = try JSONDecoder().decode(AITrainingPlan.self, from: Data(planJSON.utf8))
        assert(freshDecoded == responsePlan && freshDecoded.adjustments.isEmpty)
        var legacy = plan()
        legacy.adjustments = [AITrainingAdjustment(date: "2026-10-19", change: "历史版本的调整", reason: "原先的依据", evidence_ids: ["run-1"])]
        let restoredLegacy = try JSONDecoder().decode(AITrainingPlan.self, from: JSONEncoder().encode(legacy))
        assert(restoredLegacy == legacy)
        func completion(_ text: String, finish: String = "stop") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text], "finish_reason": finish]]])
        }
        func requestBody(_ request: URLRequest) throws -> [String: Any] {
            var data = request.httpBody
            if data == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                var result = Data()
                while stream.hasBytesAvailable {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    if count <= 0 { break }
                    result.append(bytes, count: count)
                }
                data = result
            }
            return try JSONSerialization.jsonObject(with: data!) as! [String: Any]
        }
        DeepSeekMockProtocol.handler = { request in
            assert(request.url?.absoluteString == "https://api.deepseek.com/chat/completions")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let body = try requestBody(request)
            assert(body["model"] as? String == "deepseek-flash")
            assert((body["response_format"] as? [String: String])?["type"] == "json_object")
            assert(body["stream"] as? Bool == false)
            assert(body["reasoning_effort"] as? String == "high")
            assert((body["thinking"] as? [String: String])?["type"] == "enabled")
            let messages = body["messages"] as! [[String: String]]
            let sent = try JSONSerialization.jsonObject(with: Data(messages[1]["content"]!.utf8)) as! [String: Any]
            assert(sent["current_plan"] == nil && sent["completed"] == nil)
            return (200, try completion(planJSON))
        }
        let result = try await service.generate(input: input, configuration: AITrainingConfiguration(), key: "test-key")
        assert(result == responsePlan)
        try validate(result)
        DeepSeekMockProtocol.handler = { _ in (200, try completion("not json")) }
        do {
            _ = try await service.generate(input: input, configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Malformed JSON was accepted")
        } catch {}
        DeepSeekMockProtocol.handler = { _ in (200, try completion(planJSON, finish: "length")) }
        do {
            _ = try await service.generate(input: input, configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Truncated response was accepted")
        } catch {}
        DeepSeekMockProtocol.handler = { _ in (401, Data("sensitive upstream body".utf8)) }
        do {
            _ = try await service.generate(input: input, configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Unauthorized response was accepted")
        } catch { assert(!error.localizedDescription.contains("sensitive")) }
        // A valid chat reply proves connectivity even when it is not the old {"ok":true} task.
        DeepSeekMockProtocol.handler = { request in
            let body = try requestBody(request)
            assert(request.httpMethod == "POST")
            assert(request.url?.absoluteString == "https://api.deepseek.com/chat/completions")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            assert(request.value(forHTTPHeaderField: "Accept") == "application/json")
            assert(body["model"] as? String == "deepseek-flash" && body["response_format"] == nil)
            assert(body["reasoning_effort"] as? String == "none")
            assert((body["thinking"] as? [String: String])?["type"] == "disabled")
            assert(body["max_tokens"] as? Int == 256 && body["stream"] as? Bool == false)
            let messages = body["messages"] as! [[String: String]]
            assert(messages.count == 2 && messages[1]["content"] == "Reply with OK.")
            let bodyJSON = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
            assert(!bodyJSON.contains("workouts"))
            return (200, try completion("OK"))
        }
        try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
        DeepSeekMockProtocol.handler = { _ in
            var bytes = Data("\n\r\n".utf8)
            bytes.append(try completion("```json\n{\"ok\":true}\n```"))
            bytes.append(Data("\n".utf8))
            return (200, bytes)
        }
        try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
        DeepSeekMockProtocol.handler = { _ in (200, try completion("   ")) }
        do {
            try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Empty connection response was accepted")
        } catch AITrainingError.emptyResponse {} catch { fatalError("Unexpected connection error: \(error)") }
        for badBody in ["<html>private-upstream-body</html>", "{", "{\"error\":{\"message\":\"private-upstream-body\"}}",
                        "{\"choices\":[{\"message\":{\"content\":42},\"finish_reason\":\"stop\"}]}"] {
            DeepSeekMockProtocol.handler = { _ in (200, Data(badBody.utf8)) }
            do {
                try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
                fatalError("Invalid chat protocol was accepted")
            } catch AITrainingError.responseFormat {
                assert(!AITrainingError.responseFormat.localizedDescription.contains("private-upstream-body"))
            } catch { fatalError("System JSON error leaked: \(error)") }
        }
        DeepSeekMockProtocol.handler = { _ in (200, try completion("OK", finish: "length")) }
        do {
            try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Truncated connection reply accepted")
        } catch AITrainingError.truncatedResponse {} catch { fatalError("Wrong truncation error") }
        DeepSeekMockProtocol.handler = { _ in (200, try completion("OK", finish: "content_filter")) }
        do {
            try await service.test(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Filtered connection reply accepted")
        } catch AITrainingError.filteredResponse {} catch { fatalError("Wrong filtering error") }
        DeepSeekMockProtocol.handler = { _ in (200, Data("not-a-model-list".utf8)) }
        do {
            _ = try await service.availableModels(configuration: AITrainingConfiguration(), key: "test-key")
            fatalError("Invalid model list accepted")
        } catch AITrainingError.invalid(let message) { assert(message.contains("模型列表")) }
          catch { fatalError("System model-list decoding error leaked") }
        var disk = AITrainingDiskState()
        disk.revisions = [AIPlanRevision(createdAt: start, model: "deepseek-flash", promptVersion: AITrainingPrompt.version,
            inputFingerprint: firstHash, plan: result)]
        disk.completed = [AICompletedSession(session: result.sessions[0], activityIDs: ["run-1"])]
        let restored = try JSONDecoder().decode(AITrainingDiskState.self, from: JSONEncoder().encode(disk))
        assert(restored.revisions[0].plan == result && restored.completed[0].activityIDs == ["run-1"])
        print("PASS: elapsed target remains context without inferred participation, future-window and race-day constraints retained; analysis evidence allowlist/privacy, calibrated pace gate, old revision compatibility; plain-text connection test/disabled thinking/no health payload, keep-alive whitespace, malformed protocol/localized errors/truncation/filtering/model-list errors, recovery daily medians/source dedup, overlapping/multi-source sleep union, partial windows/missing values/privacy, fresh-plan payload excludes old plans/completion, new response without adjustments, legacy history decoding, PB methods/exclusions/evidence IDs, persistent overview round-trip, authenticated model listing/dedup/errors, seven-day schema, dates, schedule/time limits, steps, references, pace, missing data, annual totals, privacy payload, model/endpoint, mocked DeepSeek success/errors, plan history round-trip")
    }
}
