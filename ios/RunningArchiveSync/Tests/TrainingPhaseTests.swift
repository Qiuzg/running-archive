import Foundation

@main struct TrainingPhaseTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ text: String) {
        precondition(value(), text); checks += 1
    }
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func date(_ key: String) -> Date { AIDate.parse(key, calendar: calendar)! }
        let start = date("2026-10-21"), now = date("2026-10-23").addingTimeInterval(12 * 3600)
        func activity(_ id: String, day: String = "2026-10-21", hour: Double = 7, minutes: Double = 30) -> ArchiveActivity {
            let begin = date(day).addingTimeInterval(hour * 3600)
            return ArchiveActivity(preview: WorkoutPreview(id: id, date: begin, distanceKm: minutes / 6,
                duration: minutes * 60, avgHeartRate: 150, maxHeartRate: 160, avgPower: nil,
                endDate: begin.addingTimeInterval(minutes * 60)))
        }
        var state = AITrainingDiskState()
        let sessions = (0..<7).map { offset in
            AITrainingSession(date: AIDate.key(calendar.date(byAdding: .day, value: offset, to: start)!, calendar: calendar),
                kind: offset == 1 ? .rest : .easy, duration_minutes: offset == 1 ? 0 : 30,
                distance_km: offset == 0 ? 5 : nil, intensity: "轻松", purpose: "耐力", steps: [], evidence_ids: [])
        }
        state.revisions = [.init(createdAt: start, model: "test", promptVersion: "test", inputFingerprint: "test",
            plan: .init(schema_version: 2, stage: "基础耐力", summary: "维持规律训练", run_review: "", sessions: sessions, adjustments: [], limitations: []),
            profileContext: state.profile)]
        let run = activity("run"), extra = activity("extra", hour: 18), restRun = activity("rest-run", day: "2026-10-22")
        func overview(_ activities: [ArchiveActivity] = [], _ source: AITrainingDiskState? = nil,
                      window: TrainingPhaseOverview.Window = .plan, time: Date? = nil) -> TrainingPhaseOverview {
            TrainingPhaseOverview(state: source ?? state, activities: activities, window: window, now: time ?? now, calendar: calendar)
        }
        let empty = overview()
        check(empty.days.count == 7 && empty.days.first!.id == "2026-10-21" && empty.days.last!.id == "2026-10-27", "seven calendar days match plan")
        check(empty.plannedCount == 6 && empty.plannedMinutes == 180, "rest excluded from course count")
        check(empty.specifiedDistanceCount == 1 && empty.plannedDistance == 5, "partial planned distance not extrapolated")
        check(empty.actual.isEmpty && empty.actualMinutes == 0 && empty.confirmedCount == 0, "missing actual is not completion")
        check(empty.days[0].status == .noRecord && empty.days[1].status == .rest && empty.days[2].status == .scheduled, "past/today/rest distinct")
        check(!empty.expired && !empty.profileUnknown && !empty.profileChanged, "snapshot current")
        let actual = overview([run, extra, restRun, run])
        check(actual.actual.count == 3 && actual.actualDistance == 15 && actual.actualMinutes == 90, "actual deduplicated by ID")
        check(actual.days[0].actual.count == 2 && actual.days[0].status == .candidate, "two runs do not auto complete")
        check(actual.days[1].actual.count == 1 && actual.days[1].status == .rest, "rest-day run visible without inventing course")
        check(actual.confirmedCount == 0, "all actual still unconfirmed")
        try state.associate(sessions[0], activity: run)
        check(overview([run]).days[0].status == .linked, "linked not complete")
        try state.confirmCompletion(sessions[0], activity: run, now: now)
        check(overview([run]).confirmedCount == 1 && overview([run]).days[0].status == .confirmed, "exact confirmed session")
        check(state.completedCurrentDates == [sessions[0].date], "Watch receives same completion evidence")
        check(overview().days[0].status == .missing && overview().confirmedCount == 0, "unreadable linked activity never green")
        let changed = activity("run", minutes: 54)
        check(overview([changed]).days[0].status == .changed && overview([changed]).confirmedCount == 0, "changed record invalidates visual checkmark")
        state.undoCompletion(sessions[0])
        check(overview([run]).days[0].status == .linked && state.completedCurrentDates.isEmpty, "undo returns pending and Watch course")
        try state.associate(sessions[0], activity: nil)
        check(overview([run]).days[0].status == .unlinked, "dismissed association not automatically reselected")
        check(overview([run]).days[0].actual.count == 1, "dismissal never hides actual")

        let crossing = activity("cross", day: "2026-10-20", hour: 23.75, minutes: 30)
        var crossState = state; crossState.associations = nil
        check(overview([crossing], crossState).days[0].status == .candidate, "cross-midnight candidate")
        try crossState.associate(sessions[0], activity: crossing)
        try crossState.confirmCompletion(sessions[0], activity: crossing, now: now)
        let cross = overview([crossing], crossState)
        check(cross.days[0].linked?.id == "cross" && cross.days[0].actual.isEmpty, "cross-day linked run visible separately")
        check(cross.actual.isEmpty && cross.confirmedCount == 1, "cross-day confirmation not added to incorrect actual date")
        let recentCross = overview([crossing], crossState, window: .recent)
        check(recentCross.actual.count == 1 && recentCross.actualDistance == 5, "cross-day counted once in correct window")

        var editState = state
        editState.associations = nil
        var edited = sessions[2]
        edited.kind = .long; edited.duration_minutes = 60; edited.distance_km = 10
        editState.manualOverrides = [.init(session: edited, editedAt: now)]
        let edit = overview([], editState)
        check(edit.days[2].session == edited && edit.days[2].manuallyEdited, "manual course takes precedence")
        check(edit.plannedMinutes == 210 && edit.plannedDistance == 15 && edit.specifiedDistanceCount == 2, "manual quantities reflected")
        check(editState.revisions[0].plan.sessions[2] == sessions[2], "phase summary snapshot unchanged")
        var replacement = sessions[0]; replacement.purpose = "不同的课"
        editState.associations = [.init(session: sessions[0], activityID: run.id, activitySignature: TrainingExecution.activitySignature(run))]
        editState.completed = [.init(session: sessions[0], activityIDs: [run.id], confirmedAt: now)]
        editState.manualOverrides!.append(.init(session: replacement, editedAt: now))
        check(overview([run], editState).days[0].status == .candidate && overview([run], editState).confirmedCount == 0, "old snapshot completion not applied to new course")

        let future = activity("future", day: "2026-10-24")
        let ongoing = activity("ongoing", day: "2026-10-23", hour: 11.9)
        check(overview([future, ongoing]).actual.isEmpty, "exclude future and unfinished workouts")
        let past = overview([], time: date("2026-10-28"))
        check(past.expired && past.days.first!.id == "2026-10-21", "expired plan remains reviewable")
        let next = overview([], window: .upcoming, time: date("2026-10-28"))
        check(next.days.allSatisfy { $0.status == .unplanned } && next.plannedCount == 0, "no synthetic rest for missing future plan")
        check(overview([], time: date("2026-10-27").addingTimeInterval(86399)).expired == false, "last plan day inclusive")
        check(overview([], window: .recent).days.first!.id == "2026-10-17", "recent includes today and six prior dates")
        check(overview([], window: .upcoming).days.first!.id == "2026-10-23", "future starts local today")
        let nextNaturalWeek = overview([], window: .nextWeek, time: date("2026-11-11"))
        check(nextNaturalWeek.days.map(\.id) == (16...22).map { "2026-11-\($0)" }, "next week shows all Monday-through-Sunday dates after the current natural week")
        check(overview([], window: .nextWeek, time: date("2026-11-15").addingTimeInterval(86399)).days.first?.id == "2026-11-16",
              "late Sunday next week begins tomorrow rather than skipping a week")
        check(overview([], window: .nextWeek, time: date("2026-11-16")).days.first?.id == "2026-11-23",
              "Monday next week begins the following Monday rather than the current day")
        let yearWeek = overview([], window: .nextWeek, time: date("2026-12-27"))
        check(yearWeek.days.first?.id == "2026-12-28" && yearWeek.days.last?.id == "2027-01-03",
              "next natural week can span the year boundary")
        check(overview([], window: .nextWeek, time: date("2026-12-28")).days.first?.id == "2027-01-04",
              "last Monday of the year advances to the next year's Monday")
        check(TrainingPhaseOverview.Window.allCases.contains(.nextWeek), "calendar range menu includes the next-week window")

        var copiedCalendar = AITrainingDiskState()
        copiedCalendar.configuration.enabled = false
        let sourceMonday = AITrainingSession(date: "2026-11-09", kind: .easy, duration_minutes: 15,
            intensity: "轻松", purpose: "常练课程", steps: [], evidence_ids: [], workout: RunWorkoutStructure())
        var sourceSunday = sourceMonday
        sourceSunday.date = "2026-11-15"; sourceSunday.kind = .long
        sourceSunday.workout!.blocks[0].steps[0].step.value = 2100; sourceSunday.duration_minutes = 45
        copiedCalendar.manualOverrides = [sourceMonday, sourceSunday, .rest(on: "2026-11-11")].map { .init(session: $0, editedAt: date("2026-11-11")) }
        let copiedPreview = try copiedCalendar.previewScheduleAdjustment(.copyWeek(starting: "2026-11-09"), now: date("2026-11-11"), calendar: calendar)
        try copiedCalendar.applyScheduleAdjustment(copiedPreview, now: date("2026-11-11"), calendar: calendar)
        let copiedWeek = overview([], copiedCalendar, window: .nextWeek, time: date("2026-11-11"))
        check(copiedCalendar.effectiveRevision == nil && copiedWeek.days.first?.session?.kind == .easy && copiedWeek.days.last?.session?.kind == .long,
              "AI-disabled copied courses at both ends of next week remain visible without a generated plan")
        check(copiedWeek.days[2].status == .rest && copiedWeek.days[2].manuallyEdited,
              "copied explicit rest retains its fixed identity in next week's calendar")
        check(copiedWeek.plannedCount == 2 && copiedWeek.plannedMinutes == 60 && copiedWeek.days.first!.manuallyEdited && copiedWeek.days.last!.manuallyEdited,
              "next-week totals include all copied courses and mark manual dates")
        check(copiedCalendar.calendarSessions.contains(sourceMonday) && copiedCalendar.calendarSessions.contains(sourceSunday),
              "browsing copied next-week courses preserves original source/history identity")
        var noPlan = AITrainingDiskState()
        check(overview([run], noPlan).days.allSatisfy { $0.session == nil } && !overview([], noPlan).expired, "empty state safe")
        noPlan.revisions = state.revisions; noPlan.revisions[0].profileContext = nil
        check(overview([], noPlan).profileUnknown && !overview([], noPlan).profileChanged, "legacy target unknown, not fabricated")
        let decoded = try JSONDecoder().decode(AITrainingDiskState.self, from: JSONEncoder().encode(noPlan))
        check(decoded.revisions[0].profileContext == nil, "legacy optional snapshot decodes")
        let roundtrip = try JSONDecoder().decode(AITrainingDiskState.self, from: JSONEncoder().encode(state))
        check(roundtrip.revisions[0].profileContext == state.profile, "new snapshot persists")
        var goalState = state; goalState.profile.goal = "新的比赛"
        check(overview([], goalState).profileChanged, "target edits mark old phase stale")
        goalState = state; goalState.profile.minutesPerDay += 5
        check(overview([], goalState).profileChanged, "availability edits mark phase stale")
        var profile = state.profile
        let race = RaceGoal(name: "秋季半马", date: date("2026-11-15"), distanceKm: 21.0975, targetSeconds: 6300)
        profile.useRaceGoal(race)
        check(profile.goal == race.name && profile.targetDate == race.date && profile.targetDistanceKm == race.distanceKm && profile.targetSeconds == 6300, "race choice copies exact goal")
        check(profile.availableDays == state.profile.availableDays && profile.minutesPerDay == state.profile.minutesPerDay && profile.longRunDay == state.profile.longRunDay, "race choice preserves available times")
        var untimed = race; untimed.targetSeconds = nil; profile.useRaceGoal(untimed)
        check(profile.targetSeconds == nil, "untimed goal clears old target time")
        check(profile.goal == race.name, "journal race edits do not silently mutate active profile")
        var raceState = AITrainingDiskState()
        raceState.profile.goal = "合肥马拉松"
        raceState.profile.targetDate = date("2026-11-08")
        raceState.profile.targetDistanceKm = 42.195
        raceState.profile.targetSeconds = 12000
        raceState.profile.minutesPerDay = 50
        raceState.profile.availableDays = [2, 4, 6]
        raceState.profile.longRunDay = 6
        var legacyRacePlan = state.revisions[0]
        legacyRacePlan.profileContext = raceState.profile
        legacyRacePlan.plan.sessions = (3...9).map { .rest(on: String(format: "2026-11-%02d", $0)) }
        raceState.revisions = [legacyRacePlan]
        let raceOverview = overview([], raceState, time: date("2026-11-02"))
        let raceDay = raceOverview.days[5]
        check(raceDay.raceGoal?.goal == "合肥马拉松" && raceDay.needsRaceUpdate, "legacy Nov 8 rest is a race calendar event pending course update")
        check(raceOverview.plannedCount == 0 && raceOverview.plannedMinutes == 0, "event does not invent workout duration or completion")
        check(!raceState.watchSessions(calendar: calendar).contains(where: { $0.date == "2026-11-08" }), "stale race-day model course withheld from Watch")
        check(raceState.revisions[0].plan.sessions[5].kind == .rest, "original generated snapshot preserved")
        raceState.manualOverrides = [.init(session: .rest(on: "2026-11-08"), editedAt: date("2026-11-02"))]
        let manualRace = overview([], raceState, time: date("2026-11-02")).days[5]
        check(manualRace.raceGoal != nil && manualRace.manuallyEdited && !manualRace.needsRaceUpdate, "explicit rest and race event coexist without silently undoing edit")
        check(raceState.watchSessions(calendar: calendar).contains(where: { $0.date == "2026-11-08" }), "manual rest respected by Watch input")
        raceState.manualOverrides = nil
        raceState.revisions[0].plan.sessions[5].kind = .race
        raceState.revisions[0].plan.sessions[5].distance_km = 5
        check(overview([], raceState, time: date("2026-11-02")).days[5].needsRaceUpdate, "old race with different distance also needs update")
        check(!raceState.watchSessions(calendar: calendar).contains(where: { $0.date == "2026-11-08" }), "wrong-distance race withheld from Watch")
        raceState.profile.targetDate = date("2026-11-09")
        let movedRace = overview([], raceState, time: date("2026-11-02"))
        check(movedRace.days[5].raceGoal == nil && movedRace.days[6].raceGoal != nil && movedRace.profileChanged, "changed target moves event and marks phase stale")
        raceState.revisions = []
        check(overview([], raceState, window: .upcoming, time: date("2026-11-03")).days[6].raceGoal != nil, "race event exists even without generated plan")
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(editState)
        _ = overview([run], editState)
        let after = try encoder.encode(editState)
        check(before == after, "overview never mutates completion/plan/Watch state")

        var dst = Calendar(identifier: .gregorian); dst.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let dstNow = AIDate.parse("2026-11-01", calendar: dst)!.addingTimeInterval(12 * 3600)
        let dstView = TrainingPhaseOverview(state: .init(), activities: [], window: .upcoming, now: dstNow, calendar: dst)
        check(dstView.days.map(\.id) == (1...7).map { String(format: "2026-11-%02d", $0) }, "DST calendar addition, not seconds")
        check(dstView.days[1].date.timeIntervalSince(dstView.days[0].date) == 90000, "DST 25-hour day respected")
        for (monday, nextMonday, expectedSeconds) in [("2026-03-02", "2026-03-09", 7 * 86400 - 3600), ("2026-10-26", "2026-11-02", 7 * 86400 + 3600)] {
            let localMonday = AIDate.parse(monday, calendar: dst)!
            let followingWeek = TrainingPhaseOverview(state: .init(), activities: [], window: .nextWeek, now: localMonday, calendar: dst)
            check(followingWeek.days.first?.id == nextMonday && dst.component(.hour, from: followingWeek.days.first!.date) == 0,
                  "next week preserves local Monday midnight across DST from \(monday)")
            check(followingWeek.days.first!.date.timeIntervalSince(localMonday) == Double(expectedSeconds),
                  "next-week start uses calendar days across the changed UTC offset from \(monday)")
            check(followingWeek.days.count == 7 && Set(followingWeek.days.map(\.id)).count == 7 && followingWeek.days.allSatisfy { dst.component(.hour, from: $0.date) == 0 },
                  "next week contains seven distinct local-midnight dates after DST from \(monday)")
        }
        let boundary = activity("boundary", day: "2026-10-21", hour: 0)
        check(overview([boundary]).days[0].actual.count == 1, "local midnight belongs to starting day")
        // Updating after today's run must not erase the course or its explicit completion.
        var continuity = AITrainingDiskState()
        continuity.revisions = [AIPlanRevision(createdAt: start, model: "test", promptVersion: "test", inputFingerprint: "test",
            plan: .init(schema_version: 2, stage: "基础", summary: "", run_review: "", sessions: sessions, adjustments: [], limitations: []), profileContext: continuity.profile)]
        let todayRun = activity("today", day: "2026-10-23")
        func focus(_ source: AITrainingDiskState, _ actual: [ArchiveActivity] = []) -> TrainingTodayOverview {
            TrainingTodayOverview(state: source, activities: actual, now: now, calendar: calendar)
        }
        check(focus(continuity).action == .course && focus(continuity).title == "轻松跑", "today course opens directly")
        check(focus(continuity, [todayRun]).action == .review, "finished run asks for review rather than another workout")
        try continuity.associate(sessions[2], activity: todayRun)
        try continuity.confirmCompletion(sessions[2], activity: todayRun, now: now)
        check(focus(continuity, [todayRun]).title == "今日课程已确认完成", "completed today remains visible before next course")
        var tomorrowRevision = continuity.revisions[0]
        tomorrowRevision.id = "tomorrow"; tomorrowRevision.createdAt = now
        tomorrowRevision.plan.sessions = (24...30).map { .rest(on: "2026-10-\($0)") }
        continuity.revisions.append(tomorrowRevision)
        let retained = overview([todayRun], continuity, window: .recent)
        check(retained.days.last?.session == sessions[2] && retained.days.last?.status == .confirmed, "new tomorrow plan retains today's confirmed course")
        check(focus(continuity, [todayRun]).day.session == sessions[2], "home reads same historical course as calendar")
        check(continuity.effectiveRevision?.plan.sessions.first?.date == "2026-10-24", "Watch current revision remains future only")
        var manualCourse = sessions[2]; manualCourse.purpose = "我调整过的课"
        continuity.manualOverrides = [.init(session: manualCourse, editedAt: now)]
        check(focus(continuity, [todayRun]).day.session == manualCourse, "past manual override retained across new revision")
        check(focus(continuity, [todayRun]).day.status != .confirmed, "different manual course does not inherit completion")
        var emptyToday = AITrainingDiskState()
        check(focus(emptyToday).title == "今天未安排课程", "no plan is not called expired or resting")
        check(focus(emptyToday, [todayRun]).title == "今天已记录 1 次跑步", "runs without plan still have a daily entry")
        emptyToday.profile = raceState.profile
        emptyToday.profile.targetDate = date("2026-10-23")
        check(focus(emptyToday).title == "今天是比赛日", "race is shown even without AI plan")
        var restState = continuity
        restState.manualOverrides = [.init(session: .rest(on: "2026-10-23"), editedAt: now)]
        check(focus(restState).title == "今天休息", "explicit rest is distinct from unplanned")
        check(focus(restState, [todayRun]).detail.contains("原定休息"), "rest-day run remains visible")
        check(TrainingPlanContext(state: continuity, activities: [], now: now, calendar: calendar).notice == nil, "current snapshot no stale notice")
        var revised = continuity; revised.profile.goal = "新目标"
        check(TrainingPlanContext(state: revised, activities: [], now: now, calendar: calendar).notice?.contains("目标") == true, "changed profile warns in shared context")
        revised = continuity; revised.manualOverrides = [.init(session: .rest(on: "2026-10-24"), editedAt: now)]
        revised.manualOverrides![0].session.purpose = "自己调整的休息"
        check(TrainingPlanContext(state: revised, activities: [], now: now, calendar: calendar).manuallyEdited, "manual change marks original brief as historical")
        check(TrainingPlanContext(state: continuity, activities: [activity("new", day: "2026-10-24")], now: now, calendar: calendar).notice == nil, "future workout does not invalidate plan")
        check(TrainingPlanContext(state: continuity, activities: [], now: date("2026-11-01"), calendar: calendar).notice?.contains("到期") == true, "expired is based on dates not confirmation count")
        var migratedManual = continuity
        migratedManual.completed = [.init(session: manualCourse, activityIDs: [todayRun.id], confirmedAt: now)]
        migratedManual.associations = [.init(session: manualCourse, activityID: todayRun.id, activitySignature: TrainingExecution.activitySignature(todayRun))]
        migratedManual.manualOverrides = nil
        check(focus(migratedManual, [todayRun]).day.session == manualCourse && focus(migratedManual, [todayRun]).day.status == .confirmed, "legacy pruned override recovered from confirmed exact snapshot")
        var ranOnRace = emptyToday
        check(focus(ranOnRace, [todayRun]).title == "今天已记录 1 次跑步", "race with actual but no course does not ask to plan today's race again")
        ranOnRace.revisions = continuity.revisions
        ranOnRace.profile.targetDate = date("2026-10-23")
        check(focus(ranOnRace, [todayRun]).action == .review, "actual on race date can review original course without claiming race completion")
        print("Training phase tests passed (\(checks) checks)")
    }
}
