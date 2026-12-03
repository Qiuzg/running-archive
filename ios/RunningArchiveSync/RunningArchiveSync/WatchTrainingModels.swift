import Foundation

enum RunStepGoal: String, Codable, CaseIterable {
    case time, distance
    var title: String { self == .time ? "按时间" : "按距离" }
}

enum RunStepPurpose: String, Codable, CaseIterable {
    case work, recovery
    var title: String { self == .work ? "跑步段" : "恢复段" }
}

/// Seconds for time goals, meters for distance goals. Distance estimates never become watch time goals.
struct RunWorkoutStep: Codable, Equatable {
    var goal: RunStepGoal = .time
    var value: Double = 300
    var estimated_seconds: Double? = nil
    var instructions: String = "轻松跑，保持自然呼吸"
    var pace_min: Double? = nil
    var pace_max: Double? = nil
    var heart_rate_min: Double? = nil
    var heart_rate_max: Double? = nil

    var seconds: Double { goal == .time ? value : (estimated_seconds ?? 0) }
    var goalText: String {
        goal == .time ? String(format: "%g 分钟", value / 60) : String(format: "%g 米", value)
    }
    var targetText: String? {
        if let a = pace_min, let b = pace_max {
            func pace(_ v: Double) -> String { let s = Int(v.rounded()); return String(format: "%d:%02d", s / 60, s % 60) }
            return "配速 \(pace(a))–\(pace(b)) /km"
        }
        if let a = heart_rate_min, let b = heart_rate_max { return "心率 \(Int(a))–\(Int(b)) 次/分" }
        return nil
    }

    func validate() throws {
        guard value.isFinite, value >= 1,
              value <= (goal == .time ? 28800 : 100000),
              seconds.isFinite, seconds > 0, seconds <= 28800,
              (goal == .distance || estimated_seconds == nil),
              !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              instructions.count <= 1000 else {
            throw AITrainingError.invalid("请填写有效分段目标；距离段还需要预计用时。")
        }
        func validRange(_ a: Double?, _ b: Double?, _ range: ClosedRange<Double>) -> Bool {
            guard let a else { return b == nil }
            guard let b else { return false }
            return a.isFinite && b.isFinite && range.contains(a) && range.contains(b) && a <= b
        }
        guard validRange(pace_min, pace_max, 120...1200),
              validRange(heart_rate_min, heart_rate_max, 40...240),
              pace_min == nil || heart_rate_min == nil else {
            throw AITrainingError.invalid("每段只能设置一种提醒，请填写有效的配速或心率上下限。")
        }
    }
}

struct RunWorkoutInterval: Codable, Equatable {
    var purpose: RunStepPurpose = .work
    var step = RunWorkoutStep()
}

struct RunWorkoutBlock: Codable, Equatable {
    var repetitions: Int = 1
    var steps: [RunWorkoutInterval] = [RunWorkoutInterval()]
    var seconds: Double { steps.reduce(0) { $0 + $1.step.seconds } * Double(repetitions) }
}

struct RunWorkoutStructure: Codable, Equatable {
    var warmup = RunWorkoutStep()
    var blocks = [RunWorkoutBlock()]
    var cooldown = RunWorkoutStep()
    var seconds: Double { warmup.seconds + blocks.reduce(0) { $0 + $1.seconds } + cooldown.seconds }
    var allSteps: [RunWorkoutStep] { [warmup] + blocks.flatMap { $0.steps.map(\.step) } + [cooldown] }
    var hasPace: Bool { allSteps.contains { $0.pace_min != nil } }

    func validate(kind: AITrainingKind) throws {
        guard kind != .rest, (1...20).contains(blocks.count),
              blocks.allSatisfy({ (1...50).contains($0.repetitions) && (1...20).contains($0.steps.count)
                  && $0.steps.contains(where: { $0.purpose == .work }) }),
              blocks.reduce(0, { $0 + $1.steps.count * $1.repetitions }) <= 200 else {
            throw AITrainingError.invalid("请设置有效训练组、分段和重复次数（展开后最多 200 段）。")
        }
        if kind == .intervals {
            guard blocks.reduce(0, { $0 + $1.repetitions * $1.steps.filter { $0.purpose == .work }.count }) >= 2,
                  blocks.contains(where: { $0.steps.contains(where: { $0.purpose == .recovery }) }) else {
                throw AITrainingError.invalid("间歇训练必须明确至少两个跑步段及段间恢复，不能只写文字说明。")
            }
        }
        try allSteps.forEach { try $0.validate() }
        guard seconds.isFinite, (60...28800).contains(seconds) else {
            throw AITrainingError.invalid("含重复次数的训练总用时需要在 1 分钟至 8 小时内。")
        }
    }

    /// Only an unambiguous legacy continuous run can be migrated. Never guess interval repetitions.
    static func legacy(_ session: AITrainingSession) throws -> Self {
        guard session.kind != .intervals, session.kind != .rest,
              session.steps.map(\.phase) == ["热身", "主体", "放松"] else {
            throw AITrainingError.invalid("这份旧计划没有明确分段，请重新生成，或手动设置完整分段后再发送。")
        }
        func step(_ index: Int) -> RunWorkoutStep {
            RunWorkoutStep(value: session.steps[index].minutes * 60, instructions: session.steps[index].instructions)
        }
        return Self(warmup: step(0), blocks: [RunWorkoutBlock(steps: [RunWorkoutInterval(step: step(1))])], cooldown: step(2))
    }
}

struct AITrainingSessionOverride: Codable {
    var session: AITrainingSession
    var editedAt: Date
}

extension AITrainingDiskState {
    var effectiveRevision: AIPlanRevision? {
        guard var revision = revisions.last else { return nil }
        let overrides = (manualOverrides ?? []).reduce(into: [String: AITrainingSession]()) { $0[$1.session.date] = $1.session }
        revision.plan.sessions = revision.plan.sessions.map { overrides[$0.date] ?? $0 }
        return revision
    }

    /// Includes manually scheduled courses even when no model plan exists.
    var scheduledSessions: [AITrainingSession] {
        var byDay = Dictionary((revisions.last?.plan.sessions ?? []).map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        for edit in manualOverrides ?? [] { byDay[edit.session.date] = edit.session }
        return byDay.values.sorted { $0.date < $1.date }
    }

    /// Do not send an obsolete model workout on a target race date; explicit edits still win.
    func watchSessions(calendar: Calendar = AIDate.localCalendar) -> [AITrainingSession] {
        scheduledSessions.filter { session in
            session.date != profile.raceDayKey(calendar: calendar) || (session.kind == .race && session.distance_km == profile.targetDistanceKm) ||
                manualOverrides?.contains(where: { $0.session == session }) == true
        }
    }

    mutating func editSession(originalDate: String, session: AITrainingSession, now: Date = .now,
                              calendar: Calendar = AIDate.localCalendar) throws {
        guard scheduledSessions.contains(where: { $0.date == originalDate }),
              let day = AIDate.parse(session.date, calendar: calendar), day >= calendar.startOfDay(for: now),
              let originalDay = AIDate.parse(originalDate, calendar: calendar), originalDay >= calendar.startOfDay(for: now),
              !completed.contains(where: { $0.id == originalDate || $0.id == session.date }),
              !session.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !session.intensity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AITrainingError.invalid("只能修改尚未完成的未来训练，请检查日期、目的和强度。")
        }
        if session.date != originalDate,
           scheduledSessions.first(where: { $0.date == session.date }).map({ $0.kind != .rest }) == true {
            throw AITrainingError.invalid("目标日期已有训练，请先调整该日安排。")
        }
        if session.kind == .rest {
            guard session.workout == nil, session.steps.isEmpty, session.duration_minutes == 0,
                  session.distance_km == nil, session.pace_seconds_per_km_min == nil, session.pace_seconds_per_km_max == nil else {
                throw AITrainingError.invalid("休息日不能包含训练分段。")
            }
        } else { _ = try session.resolvedWorkout() }
        var overrides = manualOverrides ?? []
        overrides.removeAll { $0.session.date == originalDate || $0.session.date == session.date }
        if session.date != originalDate { overrides.append(.init(session: .rest(on: originalDate), editedAt: now)) }
        overrides.append(.init(session: session, editedAt: now))
        manualOverrides = overrides
    }
}

extension AITrainingSession {
    var plannedDurationText: String {
        let estimated = workout?.allSteps.contains(where: { $0.goal == .distance }) == true
        return (estimated ? "预计 " : "") + String(format: "%g 分钟", duration_minutes)
    }

    func resolvedWorkout() throws -> RunWorkoutStructure {
        guard let result = workout else {
            throw AITrainingError.invalid("这份旧计划尚未确认可执行分段，请重新生成，或手动检查并保存分段后再发送。")
        }
        try result.validate(kind: kind)
        guard abs(result.seconds - duration_minutes * 60) <= 1 else {
            throw AITrainingError.invalid("分段乘以重复次数后的总用时与计划不一致，请修改后再发送。")
        }
        return result
    }

    mutating func applyWorkout(_ structure: RunWorkoutStructure) {
        workout = structure
        duration_minutes = structure.seconds / 60
        // The executable structure is authoritative. Old overview fields must not contradict it.
        pace_seconds_per_km_min = nil
        pace_seconds_per_km_max = nil
        distance_km = nil
        steps = []
    }

    static func rest(on day: String) -> Self {
        Self(date: day, kind: .rest, duration_minutes: 0, intensity: "休息", purpose: "恢复与休息", steps: [], evidence_ids: [])
    }
}


extension AITrainingDiskState {
    @discardableResult mutating func saveCourse(name: String, session: AITrainingSession, replacing id: String? = nil, now: Date = .now) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, session.kind != .rest,
              !session.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !session.intensity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AITrainingError.invalid("请填写60字以内的课程名称，并保留训练目的、强度和有效跑步分段。")
        }
        _ = try session.resolvedWorkout()
        var templates = courseTemplates ?? []
        if let id, !templates.contains(where: { $0.id == id }) { throw AITrainingError.invalid("这节常练课程已不存在，请返回课程库。") }
        var reusable = session
        reusable.date = "2000-01-01"
        reusable.evidence_ids = []
        let savedID = id ?? UUID().uuidString
        templates.removeAll { $0.id == savedID }
        templates.append(CourseTemplate(id: savedID, name: name, session: reusable, updatedAt: now))
        courseTemplates = templates
        return savedID
    }

    mutating func deleteCourse(id: String) { courseTemplates?.removeAll { $0.id == id } }

    mutating func scheduleCourse(id: String, on day: String, replacing expected: AITrainingSession? = nil,
                                 allowRaceOverride: Bool = false, now: Date = .now, calendar: Calendar = AIDate.localCalendar) throws {
        guard let template = courseTemplates?.first(where: { $0.id == id }),
              let date = AIDate.parse(day, calendar: calendar), date >= calendar.startOfDay(for: now),
              !completed.contains(where: { $0.id == day }) else {
            throw AITrainingError.invalid("请选择尚未完成的今天或未来日期，并确认课程仍在课程库中。")
        }
        let existing = scheduledSessions.first { $0.date == day }
        guard existing == expected else { throw AITrainingError.invalid("这一天的安排已变化，请重新预览后确认替换。") }
        var session = template.session
        session.date = day
        session.evidence_ids = []
        _ = try session.resolvedWorkout()
        if day == profile.raceDayKey(calendar: calendar),
           (session.kind != .race || session.distance_km != profile.targetDistanceKm), !allowRaceOverride {
            throw AITrainingError.invalid("这一天是目标比赛日，请明确确认是否改为这节常练课程。")
        }
        var overrides = manualOverrides ?? []
        overrides.removeAll { $0.session.date == day }
        overrides.append(.init(session: session, editedAt: now))
        manualOverrides = overrides
    }
}


extension AITrainingDiskState {
    /// New revisions replace overlapping dates; older days remain available for review.
    /// Manual courses keep their identity so completion evidence continues to match.
    var calendarSessions: [AITrainingSession] {
        var byDay: [String: AITrainingSession] = [:]
        for item in completed { byDay[item.session.date] = item.session }
        for revision in revisions {
            for session in revision.plan.sessions { byDay[session.date] = session }
        }
        // Older versions pruned past overrides: confirmed snapshots are the remaining exact record.
        let latestStart = revisions.last?.plan.sessions.map(\.date).min()
        for item in completed where item.confirmedAt != nil && (latestStart == nil || item.session.date < latestStart!) {
            byDay[item.session.date] = item.session
        }
        for edit in manualOverrides ?? [] { byDay[edit.session.date] = edit.session }
        return byDay.values.sorted { $0.date < $1.date }
    }
}

enum TrainingScheduleAdjustmentMode {
    case swap, copyWeek
    var title: String { self == .swap ? "交换两天" : "复制到下周" }
}

enum TrainingScheduleAdjustmentOperation: Equatable {
    case swap(first: String, second: String)
    case copyWeek(starting: String)
}

struct TrainingScheduleAdjustmentChange: Identifiable, Equatable {
    let date: String
    let sourceDate: String
    let before: AITrainingSession?
    let after: AITrainingSession
    let replacesExisting: Bool
    let raceDay: Bool
    var id: String { date }
}

struct TrainingScheduleAdjustmentTotals: Equatable {
    let sessions: Int
    let minutes: Double
    let distanceKm: Double
    let distanceCount: Int

    fileprivate init(_ sessions: [AITrainingSession]) {
        let runs = sessions.filter { $0.kind != .rest }
        self.sessions = runs.count
        minutes = runs.reduce(0) { $0 + ($1.duration_minutes.isFinite ? max(0, $1.duration_minutes) : 0) }
        let distances = runs.compactMap { session -> Double? in
            if let km = session.distance_km, km.isFinite, km > 0 { return km }
            guard let workout = session.workout, workout.allSteps.allSatisfy({ $0.goal == .distance }) else { return nil }
            let meters = workout.warmup.value + workout.cooldown.value + workout.blocks.reduce(0) { total, block in
                total + block.steps.reduce(0) { $0 + $1.step.value } * Double(block.repetitions)
            }
            return meters.isFinite && meters > 0 ? meters / 1000 : nil
        }
        distanceKm = distances.reduce(0, +)
        distanceCount = distances.count
    }
}

struct TrainingScheduleAdjustmentWeek: Identifiable, Equatable {
    let start: String
    let end: String
    let before: TrainingScheduleAdjustmentTotals
    let after: TrainingScheduleAdjustmentTotals
    var id: String { start }
}

struct TrainingScheduleAdjustmentPreview {
    let operation: TrainingScheduleAdjustmentOperation
    let changes: [TrainingScheduleAdjustmentChange]
    let weeks: [TrainingScheduleAdjustmentWeek]
    let warnings: [String]
    let watchUpdateDays: [String]
    fileprivate let snapshot: Data
    var replacesExisting: Bool { changes.contains(where: \.replacesExisting) }
    var raceDays: [String] { changes.filter(\.raceDay).map(\.date) }
}

private struct TrainingScheduleAdjustmentSnapshot: Encodable {
    struct Day: Encodable {
        let date: String
        let session: AITrainingSession?
        let overrides: [AITrainingSessionOverride]
        let completed: [AICompletedSession]
        let associations: [TrainingSessionAssociation]
    }
    let timeZone: String
    let today: String
    let profile: AITrainingProfile
    let latestRevisionID: String?
    let days: [Day]
}

extension AITrainingDiskState {
    func previewScheduleAdjustment(_ operation: TrainingScheduleAdjustmentOperation, now: Date = .now,
                                   calendar: Calendar = AIDate.localCalendar) throws -> TrainingScheduleAdjustmentPreview {
        let today = calendar.startOfDay(for: now)
        let sessions = Dictionary(calendarSessions.map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        var sourceDays: [String] = [], changes: [TrainingScheduleAdjustmentChange] = []

        func moved(_ session: AITrainingSession?, to day: String, copying: Bool) throws -> AITrainingSession {
            var result = session ?? .rest(on: day)
            result.date = day
            if copying { result.evidence_ids = [] }
            guard !result.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !result.intensity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AITrainingError.invalid("课程缺少目的或强度说明，请先修改原课程。")
            }
            if result.kind == .rest {
                guard result.workout == nil, result.steps.isEmpty, result.duration_minutes == 0,
                      result.distance_km == nil, result.pace_seconds_per_km_min == nil,
                      result.pace_seconds_per_km_max == nil else {
                    throw AITrainingError.invalid("休息安排包含训练内容，请先修改原课程。")
                }
            } else { _ = try result.resolvedWorkout() }
            return result
        }
        func add(source: String, destination: String, session: AITrainingSession?, copying: Bool) throws {
            let before = sessions[destination], after = try moved(session, to: destination, copying: copying)
            guard before != after else { return }
            guard let date = AIDate.parse(destination, calendar: calendar), date >= today,
                  !completed.contains(where: { $0.id == destination }) else {
                throw AITrainingError.invalid("不能调整过去或已有完成记录的日期，请重新选择。")
            }
            changes.append(.init(date: destination, sourceDate: source, before: before, after: after,
                replacesExisting: copying && before.map { $0.kind != .rest } == true,
                raceDay: destination == profile.raceDayKey(calendar: calendar) || before?.kind == .race || after.kind == .race))
        }

        switch operation {
        case .swap(let first, let second):
            guard first != second, let firstDate = AIDate.parse(first, calendar: calendar),
                  let secondDate = AIDate.parse(second, calendar: calendar), firstDate >= today, secondDate >= today,
                  !completed.contains(where: { $0.id == first || $0.id == second }),
                  sessions[first] != nil || sessions[second] != nil else {
                throw AITrainingError.invalid("请选择两个不同的今天或未来日期，其中至少一天已有安排；已完成日期不能交换。")
            }
            sourceDays = [first, second]
            try add(source: second, destination: first, session: sessions[second], copying: false)
            try add(source: first, destination: second, session: sessions[first], copying: false)
        case .copyWeek(let selected):
            guard let date = AIDate.parse(selected, calendar: calendar) else { throw AITrainingError.invalid("请选择有效的来源周。") }
            let start = Self.adjustmentWeekStart(date, calendar: calendar)
            sourceDays = (0..<7).map { AIDate.key(calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar) }
            guard sourceDays.contains(where: { sessions[$0] != nil }) else {
                throw AITrainingError.invalid("所选周没有可复制的安排，请选择其他周。")
            }
            for (offset, source) in sourceDays.enumerated() {
                guard let session = sessions[source] else { continue }
                let destination = AIDate.key(calendar.date(byAdding: .day, value: offset + 7, to: start)!, calendar: calendar)
                try add(source: source, destination: destination, session: session, copying: true)
            }
        }
        changes.sort { $0.date < $1.date }
        guard !changes.isEmpty else { throw AITrainingError.invalid("所选安排没有变化，无需保存。") }
        let weekStarts = Set(changes.compactMap { AIDate.parse($0.date, calendar: calendar) }
            .map { Self.adjustmentWeekStart($0, calendar: calendar) }).sorted()
        var after = sessions
        for change in changes { after[change.date] = change.after }
        let weeks = weekStarts.map { start -> TrainingScheduleAdjustmentWeek in
            let days = (0..<7).map { AIDate.key(calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar) }
            return .init(start: days[0], end: days[6], before: .init(days.compactMap { sessions[$0] }),
                         after: .init(days.compactMap { after[$0] }))
        }
        var snapshotDays = Set(sourceDays + changes.map(\.date))
        for start in weekStarts {
            snapshotDays.formUnion((0..<7).map { AIDate.key(calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar) })
        }
        // Include all seven source/target days, including empty ones: a newly added course invalidates the preview.
        if case .copyWeek = operation, let source = sourceDays.first.flatMap({ AIDate.parse($0, calendar: calendar) }) {
            snapshotDays.formUnion((7..<14).map { AIDate.key(calendar.date(byAdding: .day, value: $0, to: source)!, calendar: calendar) })
        }
        let snapshot = TrainingScheduleAdjustmentSnapshot(timeZone: calendar.timeZone.identifier, today: AIDate.key(today, calendar: calendar),
            profile: profile, latestRevisionID: revisions.last?.id, days: snapshotDays.sorted().map { day in
                .init(date: day, session: sessions[day], overrides: (manualOverrides ?? []).filter { $0.session.date == day },
                      completed: completed.filter { $0.id == day }, associations: (associations ?? []).filter { $0.session.date == day })
            })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var warnings: [String] = []
        if case .copyWeek = operation { warnings.append("仅复制所选周已有课程和休息安排；未安排的日期保留下周原安排。") }
        if changes.contains(where: { change in
            change.before.map { session in (associations ?? []).contains { $0.session == session && $0.activityID != nil } } == true
        }) { warnings.append("部分原课程已关联跑步记录；关联保留在原课程，新安排需要重新核对。") }
        let unavailable = changes.filter { change in
            change.after.kind != .rest && change.after.kind != .race && AIDate.parse(change.date, calendar: calendar)
                .map { !profile.availableDays.contains(AIDate.weekday($0, calendar: calendar)) } == true
        }
        if !unavailable.isEmpty { warnings.append("部分课程落在设置的不可训练日，请确认这些日期可以训练。") }
        let watchEnd = calendar.date(byAdding: .day, value: 7, to: today)!
        let watchUpdateDays = changes.filter { AIDate.parse($0.date, calendar: calendar).map { $0 >= today && $0 <= watchEnd } == true }.map(\.date)
        return .init(operation: operation, changes: changes, weeks: weeks, warnings: warnings,
                     watchUpdateDays: watchUpdateDays, snapshot: try encoder.encode(snapshot))
    }

    mutating func applyScheduleAdjustment(_ preview: TrainingScheduleAdjustmentPreview, replaceExisting: Bool = false,
                                         allowRaceOverride: Bool = false, now: Date = .now,
                                         calendar: Calendar = AIDate.localCalendar) throws {
        let current: TrainingScheduleAdjustmentPreview
        do { current = try previewScheduleAdjustment(preview.operation, now: now, calendar: calendar) }
        catch { throw AITrainingError.invalid("日历状态已变化，请重新预览。" + error.localizedDescription) }
        guard current.snapshot == preview.snapshot, current.changes == preview.changes, current.weeks == preview.weeks else {
            throw AITrainingError.invalid("课程、赛事或完成状态已变化，请重新预览后保存。")
        }
        guard !current.replacesExisting || replaceExisting else { throw AITrainingError.invalid("下周已有课程，请确认替换后再保存。") }
        guard current.raceDays.isEmpty || allowRaceOverride else { throw AITrainingError.invalid("本次调整涉及比赛日期，请明确确认后再保存。") }
        var overrides = manualOverrides ?? []
        let dates = Set(current.changes.map(\.date))
        overrides.removeAll { dates.contains($0.session.date) }
        overrides += current.changes.map { .init(session: $0.after, editedAt: now) }
        manualOverrides = overrides
    }

    private static func adjustmentWeekStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1 - AIDate.weekday(date, calendar: calendar), to: calendar.startOfDay(for: date))!
    }
}
