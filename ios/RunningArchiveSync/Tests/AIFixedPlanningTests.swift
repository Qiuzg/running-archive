import Foundation

@main struct AIFixedPlanningTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message); checks += 1
    }
    static func rejects(_ message: String, _ operation: () throws -> Void) {
        do { try operation(); fatalError(message) } catch { checks += 1 }
    }
    static func session(_ date: String, _ kind: AITrainingKind = .easy, minutes: Double = 30) -> AITrainingSession {
        if kind == .rest { return .rest(on: date) }
        let workout = RunWorkoutStructure(warmup: .init(value: 300),
            blocks: [.init(steps: [.init(step: .init(value: minutes * 60 - 600))])], cooldown: .init(value: 300))
        return .init(date: date, kind: kind, duration_minutes: minutes, intensity: "可交谈", purpose: "固定训练",
                     steps: [], evidence_ids: ["private-old-evidence"], workout: workout)
    }
    static func plan(_ context: AIFixedScheduleContext = .init(), start: Date, calendar: Calendar) -> AITrainingPlan {
        var sessions = (0..<7).map { AITrainingSession.rest(on: AIDate.key(calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar)) }
        for fixed in context.requestSessions { sessions[sessions.firstIndex { $0.date == fixed.date }!] = fixed }
        return .init(schema_version: 2, stage: "规律训练", summary: "围绕固定课程安排", run_review: "依据实际记录", sessions: sessions,
                     adjustments: [], limitations: [], feedback_review: [],
                     brief: .init(focus: "保留固定课程", observations: ["根据近期实际跑步安排"], actions: ["其余日期保留轻松安排"]))
    }
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = AIDate.parse("2026-11-08", calendar: calendar)!, start = AIDate.parse("2026-11-09", calendar: calendar)!
        let monday = session("2026-11-09", .long, minutes: 90)
        let rest = session("2026-11-12", .rest)
        var state = AITrainingDiskState()
        state.manualOverrides = [monday, rest, session("2026-11-08"), session("2026-11-16", .long, minutes: 90),
                                 session("2026-11-07"), session("2026-11-17")].map { .init(session: $0, editedAt: now) }
        let context = try AIFixedScheduleContext(state: state, start: start, now: now, calendar: calendar)
        check(context.sessions.map(\.date) == ["2026-11-09", "2026-11-12"], "only the seven-day fixed courses enter the locked window")
        check(context.nearby.map(\.date) == ["2026-11-08", "2026-11-16"], "only adjacent future courses are planning context")
        check(context.sessions[1].kind == .rest, "manual rest is a real fixed constraint")
        check(context.sessions[0] == monday, "local snapshot preserves exact course identity")
        check(context.requestSessions.allSatisfy { $0.evidence_ids.isEmpty }, "old evidence does not enter fixed-course request")
        check(context.requestNearby.allSatisfy { $0.evidence_ids.isEmpty }, "adjacent course evidence stays local")
        var echoed = plan(context, start: start, calendar: calendar)
        echoed.sessions[0].purpose = "模型改写的文字"
        echoed.sessions[0].intensity = "模型改写"
        echoed.sessions[0].workout?.warmup.instructions = "模型热身描述"
        let preserved = try echoed.preservingFixedSchedule(context)
        check(preserved.sessions[0] == monday, "model wording never replaces the local fixed course")
        check(preserved.sessions[3] == rest, "fixed rest survives merge")
        check(preserved.sessions.count == 7, "merge retains one entry for each day")
        var changed = echoed; changed.sessions[0].duration_minutes += 1
        rejects("duration changes must fail") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions[0].workout?.blocks[0].repetitions = 2
        rejects("repetition changes must fail") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions[0] = .rest(on: monday.date)
        rejects("fixed long run cannot become rest") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions[3] = session(rest.date)
        rejects("fixed rest cannot become a new run") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions.removeLast()
        rejects("merge cannot repair missing dates") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions[6].date = changed.sessions[5].date
        rejects("merge cannot hide duplicate dates") { _ = try changed.preservingFixedSchedule(context) }
        changed = echoed; changed.sessions[0].pace_seconds_per_km_min = 300; changed.sessions[0].pace_seconds_per_km_max = 330
        rejects("new reminders cannot be added to fixed course") { _ = try changed.preservingFixedSchedule(context) }

        var profile = AITrainingProfile(); profile.availableDays = [3]; profile.longRunDay = 3
        profile.minutesPerDay = 10; profile.longRunMinutes = 15
        try preserved.validate(profile: profile, start: start, evidenceIDs: [], calendar: calendar, fixedSessions: context.sessions)
        check(true, "explicit fixed day and time override ordinary profile budgets")
        rejects("ordinary validation must still reject that budget") {
            try preserved.validate(profile: profile, start: start, evidenceIDs: [], calendar: calendar)
        }
        changed = preserved; changed.sessions[1] = session("2026-11-10"); changed.sessions[1].evidence_ids = []
        rejects("fixed exception cannot leak to an unpinned weekday") {
            try changed.validate(profile: profile, start: start, evidenceIDs: [], calendar: calendar, fixedSessions: context.sessions)
        }
        var raceProfile = profile; raceProfile.targetDate = start; raceProfile.targetDistanceKm = 21.1
        try preserved.validate(profile: raceProfile, start: start, evidenceIDs: [], calendar: calendar, fixedSessions: context.sessions)
        check(true, "explicit fixed course wins over an existing race-day goal")
        var malformed = monday; malformed.workout = nil
        var invalidState = AITrainingDiskState(); invalidState.manualOverrides = [.init(session: malformed, editedAt: now)]
        rejects("legacy unconfirmed structure cannot be used as a planning lock") {
            _ = try AIFixedScheduleContext(state: invalidState, start: start, now: now, calendar: calendar)
        }
        invalidState.manualOverrides = [.init(session: .init(date: rest.date, kind: .rest, duration_minutes: 10,
            intensity: "休息", purpose: "休息", steps: [], evidence_ids: []), editedAt: now)]
        rejects("malformed fixed rest cannot pass") {
            _ = try AIFixedScheduleContext(state: invalidState, start: start, now: now, calendar: calendar)
        }
        var reminder = session("2026-11-11")
        reminder.workout?.blocks[0].steps[0].step.heart_rate_min = 130
        reminder.workout?.blocks[0].steps[0].step.heart_rate_max = 145
        let reminderContext = AIFixedScheduleContext(sessions: [reminder])
        let reminderPlan = try plan(reminderContext, start: start, calendar: calendar).preservingFixedSchedule(reminderContext)
        try reminderPlan.validateAnalysis(nil, fixedSessions: reminderContext.sessions)
        check(reminderPlan.sessions[2] == reminder, "manual heart-rate alerts survive without model calibration")
        rejects("model-generated heart-rate alerts remain prohibited") { try reminderPlan.validateAnalysis(nil) }
        var pace = reminder; pace.workout?.blocks[0].steps[0].step.heart_rate_min = nil; pace.workout?.blocks[0].steps[0].step.heart_rate_max = nil
        pace.workout?.blocks[0].steps[0].step.pace_min = 330; pace.workout?.blocks[0].steps[0].step.pace_max = 360
        let paceContext = AIFixedScheduleContext(sessions: [pace])
        let pacePlan = try plan(paceContext, start: start, calendar: calendar).preservingFixedSchedule(paceContext)
        try pacePlan.validateAnalysis(nil, fixedSessions: paceContext.sessions)
        check(true, "manual pace alerts are not erased")
        rejects("model pace gate remains unchanged") { try pacePlan.validateAnalysis(nil) }
        var verbose = monday; verbose.purpose = String(repeating: "固定目的", count: 40)
        let verboseContext = AIFixedScheduleContext(sessions: [verbose])
        let verbosePlan = try plan(verboseContext, start: start, calendar: calendar).preservingFixedSchedule(verboseContext)
        try verbosePlan.validatePresentation(fixedSessions: verboseContext.sessions)
        check(true, "manual long wording does not become a model-format rejection")
        rejects("generated text is still bounded") { try verbosePlan.validatePresentation() }

        var spaced = plan(start: start, calendar: calendar)
        spaced.sessions[0] = session("2026-11-09", .tempo); spaced.sessions[1] = session("2026-11-10", .long)
        rejects("new adjacent key courses rejected") { _ = try spaced.validateScheduleSpacing(.init(), calendar: calendar) }
        let twoFixed = AIFixedScheduleContext(sessions: [spaced.sessions[0], spaced.sessions[1]])
        let notes = try spaced.validateScheduleSpacing(twoFixed, calendar: calendar)
        check(notes.count == 1, "two explicitly fixed key courses are retained with a notice")
        spaced.sessions[1] = session("2026-11-10", .recovery)
        let recoveryNotes = try spaced.validateScheduleSpacing(.init(), calendar: calendar)
        check(recoveryNotes.isEmpty, "recovery next to a key course is permitted")
        var boundary = plan(start: start, calendar: calendar)
        boundary.sessions[6] = session("2026-11-15", .tempo)
        rejects("window end respects following locked course") { _ = try boundary.validateScheduleSpacing(context, calendar: calendar) }
        boundary.sessions[6] = .rest(on: "2026-11-15"); boundary.sessions[0] = session("2026-11-09", .tempo)
        let previousKey = AIFixedScheduleContext(nearby: [session("2026-11-08", .race)])
        rejects("window start respects preceding locked course") { _ = try boundary.validateScheduleSpacing(previousKey, calendar: calendar) }

        var confirmed = AITrainingDiskState()
        confirmed.completed = [.init(session: monday, activityIDs: ["sensitive-completion-evidence"], confirmedAt: now)]
        let confirmedContext = try AIFixedScheduleContext(state: confirmed, start: start, now: now, calendar: calendar)
        check(confirmedContext.sessions == [monday], "confirmed future course identity is protected")
        var input = AITrainingInput(task: "analyze_runs_and_generate_plan", time_zone: calendar.timeZone.identifier,
            today: "2026-11-08", plan_start: "2026-11-09", plan_end: "2026-11-15", profile: profile,
            lookback_start: "2026-09-27", workouts: [], weeks: [], latest_details: [], references: [], data_notes: [],
            fixed_sessions: context.sessions, nearby_fixed_sessions: context.nearby)
        let encoded = try input.encoded(), json = String(decoding: encoded, as: UTF8.self)
        check(!json.contains("private-old-evidence"), "encoder strips fixed and nearby evidence defensively")
        check(!json.contains("sensitive-completion-evidence"), "completion links never enter model JSON")
        let first = try input.fingerprint(); input.fixed_sessions?[0].duration_minutes += 1
        let changedFingerprint = try input.fingerprint()
        check(first != changedFingerprint, "fixed course changes alter model fingerprint")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var encodedObject = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        encodedObject.removeValue(forKey: "fixed_sessions"); encodedObject.removeValue(forKey: "nearby_fixed_sessions")
        let oldInput = try decoder.decode(AITrainingInput.self, from: JSONSerialization.data(withJSONObject: encodedObject))
        check(oldInput.fixed_sessions == nil && oldInput.nearby_fixed_sessions == nil, "older saved request previews decode")
        var revision = AIPlanRevision(createdAt: now, model: "mock", promptVersion: "old", inputFingerprint: "x", plan: preserved)
        let oldRevision = try JSONDecoder().decode(AIPlanRevision.self, from: JSONEncoder().encode(revision))
        check(oldRevision.fixedScheduleContext == nil, "legacy revision has no invented fixed snapshot")
        revision.fixedScheduleContext = context
        let restored = try JSONDecoder().decode(AIPlanRevision.self, from: JSONEncoder().encode(revision))
        check(restored.fixedScheduleContext == context, "fixed constraint snapshot survives cold restore")
        check(AITrainingPrompt.version == "running-plan-v12-fixed-schedule", "prompt change invalidates older generation fingerprints")
        print("PASS: \(checks) fixed planning constraints, privacy, local identity and compatibility checks")
    }
}
