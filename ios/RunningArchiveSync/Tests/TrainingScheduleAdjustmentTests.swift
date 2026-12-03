import Foundation

@main @MainActor
struct TrainingScheduleAdjustmentTests {
    static var checks = 0
    static var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        result.firstWeekday = 2
        return result
    }
    static let today = "2026-11-11"
    static var now: Date { AIDate.parse(today, calendar: calendar)!.addingTimeInterval(36000) }
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        checks += 1; precondition(condition(), label)
    }
    static func encoded<Value: Encodable>(_ state: Value) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }
    static func rejects(_ label: String, state: inout AITrainingDiskState, _ action: (inout AITrainingDiskState) throws -> Void) throws {
        let before = try encoded(state)
        do { try action(&state); preconditionFailure(label) }
        catch { let after = try encoded(state); check(after == before, label + ": rejected atomically") }
    }
    static func session(_ day: String, minutes: Double = 30, kind: AITrainingKind = .easy) -> AITrainingSession {
        let workout = RunWorkoutStructure(warmup: .init(value: 60),
            blocks: [.init(steps: [.init(step: .init(value: minutes * 60 - 120))])], cooldown: .init(value: 60))
        return .init(date: day, kind: kind, duration_minutes: minutes, intensity: "轻松",
            purpose: "课程 " + day, steps: [], evidence_ids: ["basis-" + day], workout: workout)
    }
    static func manual(_ sessions: [AITrainingSession]) -> AITrainingDiskState {
        var state = AITrainingDiskState()
        state.profile.availableDays = [1, 2, 3, 4, 5, 6, 7]
        state.manualOverrides = sessions.map { .init(session: $0, editedAt: now) }
        return state
    }
    static func revision(start: String, courses: [AITrainingSession]) -> AIPlanRevision {
        let date = AIDate.parse(start, calendar: calendar)!
        let days = (0..<7).map { offset -> AITrainingSession in
            let day = AIDate.key(calendar.date(byAdding: .day, value: offset, to: date)!, calendar: calendar)
            return courses.first { $0.date == day } ?? .rest(on: day)
        }
        return .init(createdAt: now, model: "fixture", promptVersion: "fixture", inputFingerprint: "fixture",
            plan: .init(schema_version: 2, stage: "测试", summary: "测试", run_review: "测试",
                        sessions: days, adjustments: [], limitations: []))
    }

    static func main() throws {
        let first = session("2026-11-12", minutes: 20), second = session("2026-11-13", minutes: 50)
        var state = manual([first, second])
        let swap = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        check(swap.changes.count == 2 && !swap.replacesExisting, "exchange is not a destructive replacement conflict")
        check(swap.weeks.count == 1 && swap.weeks[0].before.minutes == 70 && swap.weeks[0].after.minutes == 70,
              "same-week swap previews unchanged weekly total")
        check(swap.watchUpdateDays == [first.date, second.date], "Watch preview lists both upcoming date identifiers")
        try state.applyScheduleAdjustment(swap, now: now, calendar: calendar)
        check(state.scheduledSessions.first { $0.date == first.date }?.duration_minutes == 50, "first date receives second course")
        check(state.scheduledSessions.first { $0.date == second.date }?.duration_minutes == 20, "second date receives first course")
        check(state.scheduledSessions.first { $0.date == first.date }?.workout == second.workout, "swap preserves executable structure exactly")
        check(state.revisions.isEmpty, "manual adjustments work without creating an AI revision")
        check(Set(state.manualOverrides!.map { $0.session.date }).count == 2, "same-day overrides have one owner")
        check(state.watchSessions(calendar: calendar).count == 2, "adjusted courses reuse the existing Watch session list")
        let boundaryIncluded = try state.previewScheduleAdjustment(.swap(first: first.date, second: "2026-11-18"), now: now, calendar: calendar)
        check(boundaryIncluded.watchUpdateDays.contains("2026-11-18"), "Watch preview includes today plus seven days like the existing scheduler")
        let boundaryExcluded = try state.previewScheduleAdjustment(.swap(first: first.date, second: "2026-11-19"), now: now, calendar: calendar)
        check(!boundaryExcluded.watchUpdateDays.contains("2026-11-19"), "Watch preview excludes today plus eight days")
        let identifier = WatchPlanSyncStore.identifier(for: first.date)
        check(identifier == WatchPlanSyncStore.identifier(for: state.scheduledSessions.first { $0.date == first.date }!.date),
              "changing a course retains its date-based Watch identifier")

        state = manual([first])
        let toEmpty = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        try state.applyScheduleAdjustment(toEmpty, now: now, calendar: calendar)
        check(state.scheduledSessions.first { $0.date == first.date }?.kind == .rest, "moving into an empty day explicitly rests the source date")
        check(state.scheduledSessions.first { $0.date == second.date }?.workout == first.workout, "empty destination receives the original course")
        let acrossWeeks = try state.previewScheduleAdjustment(.swap(first: second.date, second: "2026-11-20"), now: now, calendar: calendar)
        check(acrossWeeks.weeks.count == 2 && acrossWeeks.weeks[0].after.minutes == 0 && acrossWeeks.weeks[1].after.minutes == 20,
              "cross-week swap previews each week's shifted training amount")

        state = manual([first, second])
        try rejects("same date cannot be swapped", state: &state) { _ = try $0.previewScheduleAdjustment(.swap(first: first.date, second: first.date), now: now, calendar: calendar) }
        try rejects("past date cannot be changed", state: &state) { _ = try $0.previewScheduleAdjustment(.swap(first: first.date, second: "2026-11-10"), now: now, calendar: calendar) }
        try rejects("malformed date is rejected", state: &state) { _ = try $0.previewScheduleAdjustment(.swap(first: first.date, second: "2026-02-30"), now: now, calendar: calendar) }
        var completed = state
        completed.completed = [.init(session: first, activityIDs: ["actual"], confirmedAt: now)]
        try rejects("confirmed first day is protected", state: &completed) { _ = try $0.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar) }
        try rejects("confirmed destination day is protected", state: &completed) { _ = try $0.previewScheduleAdjustment(.swap(first: second.date, second: first.date), now: now, calendar: calendar) }

        let stale = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        state.manualOverrides![0].session.purpose = "预览后修改"
        try rejects("changed source invalidates a preview", state: &state) { try $0.applyScheduleAdjustment(stale, now: now, calendar: calendar) }
        state = manual([first, second])
        let beforeCompletion = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        state.completed = [.init(session: second, activityIDs: ["actual"], confirmedAt: now)]
        try rejects("new confirmation invalidates a preview", state: &state) { try $0.applyScheduleAdjustment(beforeCompletion, now: now, calendar: calendar) }
        state = manual([first, second])
        let beforeLink = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        state.associations = [.init(session: first, activityID: "actual", activitySignature: "signature")]
        try rejects("new actual-run association requires another preview", state: &state) { try $0.applyScheduleAdjustment(beforeLink, now: now, calendar: calendar) }
        state = manual([first, second])
        let beforeRaceChange = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        state.profile.targetDate = AIDate.parse(second.date, calendar: calendar); state.profile.targetDistanceKm = 21.0975
        try rejects("changed race setting invalidates a preview", state: &state) { try $0.applyScheduleAdjustment(beforeRaceChange, allowRaceOverride: true, now: now, calendar: calendar) }
        let raceSwap = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        check(raceSwap.raceDays == [second.date], "race-day involvement appears explicitly")
        try rejects("race day requires its own confirmation", state: &state) { try $0.applyScheduleAdjustment(raceSwap, now: now, calendar: calendar) }
        try state.applyScheduleAdjustment(raceSwap, allowRaceOverride: true, now: now, calendar: calendar)
        check(state.profile.targetDate == AIDate.parse(second.date, calendar: calendar), "swapping a course never moves the target race date")

        let monday = session("2026-11-09", minutes: 30), thursday = session("2026-11-12", minutes: 45)
        let targetMonday = session("2026-11-16", minutes: 20), untouchedTuesday = session("2026-11-17", minutes: 25)
        let targetSunday = session("2026-11-22", minutes: 60)
        state = manual([monday, thursday, .rest(on: "2026-11-15"), targetMonday, untouchedTuesday, targetSunday])
        let copy = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        check(copy.changes.map(\.date) == ["2026-11-16", "2026-11-19", "2026-11-22"], "selected day resolves to a Monday-through-Sunday source week")
        check(copy.replacesExisting && copy.changes.filter(\.replacesExisting).count == 2, "copy previews existing courses including a course replaced by rest")
        check(copy.weeks[0].before.minutes == 105 && copy.weeks[0].after.minutes == 100, "copy previews complete target-week totals before and after")
        check(copy.watchUpdateDays == ["2026-11-16"], "Watch preview respects the existing Watch synchronization window")
        try rejects("copy cannot silently replace existing courses", state: &state) { try $0.applyScheduleAdjustment(copy, now: now, calendar: calendar) }
        let sourceBefore = state.calendarSessions.filter { $0.date >= "2026-11-09" && $0.date <= "2026-11-15" }
        try state.applyScheduleAdjustment(copy, replaceExisting: true, now: now, calendar: calendar)
        check(state.calendarSessions.filter { $0.date >= "2026-11-09" && $0.date <= "2026-11-15" } == sourceBefore, "copy preserves the source week")
        check(state.scheduledSessions.first { $0.date == "2026-11-17" } == untouchedTuesday, "unplanned source dates preserve existing target arrangements")
        check(state.scheduledSessions.first { $0.date == "2026-11-22" }?.kind == .rest, "explicit source rest replaces target course only with confirmation")
        let copiedCourse = state.scheduledSessions.first { $0.date == "2026-11-19" }!
        check(copiedCourse.workout == thursday.workout && copiedCourse.evidence_ids.isEmpty, "copy retains exact structure without transferring source evidence")
        check(state.isCompleted(copiedCourse) == false && state.association(for: copiedCourse) == nil, "copied course starts without actual association or completion")
        check(Set(state.scheduledSessions.map(\.date)).count == state.scheduledSessions.count, "copy preserves unique per-date course ownership")

        state = manual([monday, thursday])
        let copyBeforeNewTarget = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        state.manualOverrides!.append(.init(session: untouchedTuesday, editedAt: now))
        try rejects("new course on an originally empty target day invalidates preview", state: &state) { try $0.applyScheduleAdjustment(copyBeforeNewTarget, replaceExisting: true, now: now, calendar: calendar) }
        state = manual([monday, thursday])
        let copyBeforeSourceAddition = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        state.manualOverrides!.append(.init(session: session("2026-11-13"), editedAt: now))
        try rejects("new source-day course invalidates preview", state: &state) { try $0.applyScheduleAdjustment(copyBeforeSourceAddition, now: now, calendar: calendar) }
        state = manual([monday, thursday])
        let copyBeforeTargetCompletion = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        state.completed = [.init(session: session("2026-11-16"), activityIDs: ["actual"], confirmedAt: now)]
        try rejects("confirmed copy target is protected after preview", state: &state) { try $0.applyScheduleAdjustment(copyBeforeTargetCompletion, now: now, calendar: calendar) }

        state = manual([monday])
        state.profile.targetDate = AIDate.parse("2026-11-16", calendar: calendar); state.profile.targetDistanceKm = 42.195
        let copyRace = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        try rejects("copy onto target race day needs explicit acknowledgement", state: &state) { try $0.applyScheduleAdjustment(copyRace, now: now, calendar: calendar) }
        try state.applyScheduleAdjustment(copyRace, allowRaceOverride: true, now: now, calendar: calendar)
        check(state.watchSessions(calendar: calendar).contains { $0.date == "2026-11-16" }, "explicit race-date override follows existing Watch precedence")

        state = AITrainingDiskState()
        let oldRevision = revision(start: "2026-11-09", courses: [monday, thursday])
        let latestRevision = revision(start: "2026-11-23", courses: [session("2026-11-24")])
        state.revisions = [oldRevision, latestRevision]
        state.completed = [.init(session: monday, activityIDs: ["historic-actual"], confirmedAt: now)]
        state.associations = [.init(session: monday, candidates: ["historic-actual"], activityID: "historic-actual", activitySignature: "historic-signature")]
        let history = try encoded(state)
        let historicalCopy = try state.previewScheduleAdjustment(.copyWeek(starting: "2026-11-09"), now: now, calendar: calendar)
        check(historicalCopy.changes.contains { $0.date == "2026-11-16" && $0.after.duration_minutes == 30 }, "copy reads historical revisions even when latest plan covers another week")
        try state.applyScheduleAdjustment(historicalCopy, now: now, calendar: calendar)
        let baseline = try JSONDecoder().decode(AITrainingDiskState.self, from: history)
        let revisionsBefore = try encoded(baseline.revisions), revisionsAfter = try encoded(state.revisions)
        let completedBefore = try encoded(baseline.completed), completedAfter = try encoded(state.completed)
        check(revisionsBefore == revisionsAfter, "adjustment retains every original plan revision")
        check(completedBefore == completedAfter, "source completion history remains untouched")
        check(state.associations == baseline.associations, "source actual-run evidence remains untouched")
        check(state.association(for: state.scheduledSessions.first { $0.date == "2026-11-16" }!) == nil, "historical completion cannot be carried into the copied week")
        let roundtrip = try JSONDecoder().decode(AITrainingDiskState.self, from: encoded(state))
        check(roundtrip.manualOverrides?.map(\.session) == state.manualOverrides?.map(\.session), "adjustments persist through the existing manual-overrides schema")
        check(roundtrip.completed.count == 1 && roundtrip.revisions.count == 2, "existing disk schema preserves history after restart")

        var unknown = monday; unknown.workout = nil
        state = manual([unknown])
        try rejects("legacy text-only course cannot be silently copied as executable", state: &state) { _ = try $0.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar) }
        state = manual([.rest(on: today)])
        let restWeek = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        try state.applyScheduleAdjustment(restWeek, now: now, calendar: calendar)
        check(state.scheduledSessions.first { $0.date == "2026-11-18" }?.kind == .rest,
              "an explicitly planned recovery week can be copied without inventing a running course")
        state = manual([])
        try rejects("empty training week cannot create a fictional program", state: &state) { _ = try $0.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar) }
        state = manual([session(today)])
        let beforeMidnight = try state.previewScheduleAdjustment(.swap(first: today, second: "2026-11-12"), now: now, calendar: calendar)
        try rejects("midnight cannot make a previously valid transaction overwrite yesterday", state: &state) {
            try $0.applyScheduleAdjustment(beforeMidnight, now: AIDate.parse("2026-11-12", calendar: calendar)!, calendar: calendar)
        }
        state = manual([monday])
        let futureWeekBeforeMidnight = try state.previewScheduleAdjustment(.copyWeek(starting: today), now: now, calendar: calendar)
        try rejects("midnight requires a fresh Watch-range preview even when every changed date remains future", state: &state) {
            try $0.applyScheduleAdjustment(futureWeekBeforeMidnight, now: AIDate.parse("2026-11-12", calendar: calendar)!, calendar: calendar)
        }
        var distanceCourse = first
        distanceCourse.applyWorkout(.init(warmup: .init(goal: .distance, value: 500, estimated_seconds: 150),
            blocks: [.init(steps: [.init(step: .init(goal: .distance, value: 2000, estimated_seconds: 600))])],
            cooldown: .init(goal: .distance, value: 500, estimated_seconds: 150)))
        state = manual([distanceCourse])
        let knownDistance = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        check(knownDistance.weeks[0].before.distanceCount == 1 && knownDistance.weeks[0].before.distanceKm == 3,
              "fully distance-based executable courses retain measured planned distance without a pace conversion")
        state = manual([first, second]); state.profile.availableDays = [1]
        let unavailable = try state.previewScheduleAdjustment(.swap(first: first.date, second: second.date), now: now, calendar: calendar)
        check(unavailable.warnings.contains { $0.contains("不可训练日") }, "manual availability mismatch is visible in preview")
        check(unavailable.weeks[0].after.distanceCount == 0, "time-based courses do not invent weekly kilometers")
        print("PASS: \(checks) schedule-adjustment transaction, history, completion and Watch checks; no live IO")
    }
}
