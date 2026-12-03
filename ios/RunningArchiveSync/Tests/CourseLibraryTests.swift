import Foundation

@main struct CourseLibraryTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) { precondition(condition(), label); checks += 1 }
    static func rejects(_ label: String, _ work: () throws -> Void) {
        do { try work(); preconditionFailure(label) } catch { checks += 1 }
    }
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = AIDate.parse("2026-11-05", calendar: calendar)!.addingTimeInterval(36000)
        var state = AITrainingDiskState()
        let workout = RunWorkoutStructure(warmup: .init(value: 600), blocks: [.init(repetitions: 6,
            steps: [.init(step: .init(value: 120)), .init(purpose: .recovery, step: .init(value: 120))])], cooldown: .init(value: 600))
        var session = AITrainingSession(date: "2026-11-01", kind: .intervals, duration_minutes: 44,
            intensity: "均匀快跑", purpose: "练习稳定动作", steps: [], evidence_ids: ["original-run"], workout: workout)
        let first = try state.saveCourse(name: "  六组两分钟  ", session: session, now: now)
        check(state.courseTemplates?.first?.name == "六组两分钟", "course name is trimmed")
        check(state.courseTemplates?.first?.session.evidence_ids.isEmpty == true, "template never retains old analysis evidence")
        check(state.courseTemplates?.first?.session.date == "2000-01-01", "template is independent of source date")
        check(state.courseTemplates?.first?.session.workout == workout, "executable structure preserved exactly")
        check(state.revisions.isEmpty, "saving course does not create fictional model plan")
        rejects("blank name rejected") { _ = try state.saveCourse(name: " ", session: session) }
        rejects("long name rejected") { _ = try state.saveCourse(name: String(repeating: "课", count: 61), session: session) }
        rejects("rest is not reusable running course") { _ = try state.saveCourse(name: "休息", session: .rest(on: "2026-11-05")) }
        var invalid = session; invalid.workout = nil
        rejects("text-only course requires explicit executable structure") { _ = try state.saveCourse(name: "旧课", session: invalid) }
        invalid = session; invalid.duration_minutes = 1
        rejects("duration mismatch rejected") { _ = try state.saveCourse(name: "错课", session: invalid) }
        rejects("missing template cannot be edited") { _ = try state.saveCourse(name: "课", session: session, replacing: "missing") }
        let copied = try state.saveCourse(name: "副本", session: state.courseTemplates![0].session, now: now)
        check(copied != first && state.courseTemplates?.count == 2, "copy creates independent identity")

        try state.scheduleCourse(id: first, on: "2026-11-05", now: now, calendar: calendar)
        let placed = state.scheduledSessions.first!
        check(state.effectiveRevision == nil, "manual scheduling does not depend on AI")
        check(placed.date == "2026-11-05" && placed.evidence_ids.isEmpty, "placed course uses selected local date")
        check(state.watchSessions(calendar: calendar) == [placed], "course is available to Watch")
        check(TrainingPhaseOverview(state: state, activities: [], window: .upcoming, now: now, calendar: calendar).days.first?.session == placed, "calendar shows manual course without AI")
        check(TrainingPhaseOverview(state: state, activities: [], window: .plan, now: now, calendar: calendar).days.first?.session == placed, "plan window shows standalone course")
        rejects("past date rejected") { try state.scheduleCourse(id: first, on: "2026-11-04", now: now, calendar: calendar) }
        rejects("bad date rejected") { try state.scheduleCourse(id: first, on: "2026-99-31", now: now, calendar: calendar) }
        rejects("existing course cannot be silently replaced") { try state.scheduleCourse(id: copied, on: placed.date, now: now, calendar: calendar) }
        session.purpose = "副本修改"
        _ = try state.saveCourse(name: "副本修改", session: session, replacing: copied, now: now)
        check(state.scheduledSessions.first == placed, "editing template does not mutate placed course")
        try state.scheduleCourse(id: copied, on: placed.date, replacing: placed, now: now, calendar: calendar)
        let replacement = state.scheduledSessions.first!
        check(replacement.purpose == "副本修改", "explicit replacement applies changed template")
        rejects("stale preview cannot replace newer course") { try state.scheduleCourse(id: first, on: placed.date, replacing: placed, now: now, calendar: calendar) }

        state.profile.targetDate = AIDate.parse("2026-11-08", calendar: calendar)
        state.profile.targetDistanceKm = 42.195
        rejects("race day must be explicitly acknowledged") { try state.scheduleCourse(id: first, on: "2026-11-08", now: now, calendar: calendar) }
        try state.scheduleCourse(id: first, on: "2026-11-08", allowRaceOverride: true, now: now, calendar: calendar)
        check(state.watchSessions(calendar: calendar).contains { $0.date == "2026-11-08" }, "confirmed manual race-date arrangement keeps established precedence")
        let run = ArchiveActivity(preview: WorkoutPreview(id: "actual", date: now.addingTimeInterval(-7200), distanceKm: 7,
            duration: 2640, avgHeartRate: 150, maxHeartRate: 170, avgPower: nil))
        _ = state.reconcileTraining(activities: [run], calendar: calendar)
        check(state.association(for: replacement) != nil, "standalone manual course participates in execution matching")
        try state.associate(replacement, activity: run)
        try state.confirmCompletion(replacement, activity: run, now: now)
        check(state.completedCurrentDates.contains(placed.date), "manual completion enters same Watch completion set")
        rejects("completed date cannot be replaced") { try state.scheduleCourse(id: first, on: placed.date, replacing: replacement, now: now, calendar: calendar) }
        var moved = replacement; moved.date = "2026-11-09"
        rejects("completed course cannot be moved") { try state.editSession(originalDate: replacement.date, session: moved, now: now, calendar: calendar) }
        state.deleteCourse(id: first)
        check(state.scheduledSessions.count == 2 && state.courseTemplates?.count == 1, "deleting template preserves all schedules")
        rejects("deleted template cannot be scheduled") { try state.scheduleCourse(id: first, on: "2026-11-09", now: now, calendar: calendar) }
        let restored = try JSONDecoder().decode(AITrainingDiskState.self, from: JSONEncoder().encode(state))
        check(restored.courseTemplates == state.courseTemplates && restored.scheduledSessions == state.scheduledSessions, "storage roundtrip preserves templates and schedules")
        var encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        encoded.removeValue(forKey: "courseTemplates")
        let legacy = try JSONDecoder().decode(AITrainingDiskState.self, from: JSONSerialization.data(withJSONObject: encoded))
        check(legacy.courseTemplates == nil && legacy.completed.count == state.completed.count, "old state decodes without new field")
        print("PASS: \(checks) course-library scheduling, conflict, completion and compatibility checks")
    }
}
