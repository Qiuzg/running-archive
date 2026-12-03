import Foundation

/// Presentation only: reuse the saved phase, effective courses and explicit completion evidence.
/// No inferred phase boundaries, performance forecast, or new training-load calculation.
struct TrainingPhaseOverview {
    enum Window: String, CaseIterable, Identifiable {
        case plan = "本期七天", recent = "最近七天", upcoming = "未来七天", nextWeek = "下周"
        var id: String { rawValue }
    }
    enum Status: String {
        case unplanned = "本期未安排", rest = "计划休息", scheduled = "待执行"
        case noRecord = "未见跑步记录", unlinked = "跑步未关联", candidate = "有跑步待核对", linked = "已关联 · 待确认"
        case missing = "关联记录不可用", changed = "记录变化 · 待核对", confirmed = "已确认完成"
    }
    struct Day: Identifiable {
        var date: Date
        var id: String
        var session: AITrainingSession?
        var actual: [ArchiveActivity]
        var linked: ArchiveActivity?
        var status: Status
        var manuallyEdited: Bool
        var raceGoal: AITrainingProfile?
        var canReviewCourse: Bool { session != nil && (!needsRaceUpdate || status == .confirmed || (!actual.isEmpty && session?.kind != .rest)) }
        var needsRaceUpdate: Bool { raceGoal != nil && !manuallyEdited && (session?.kind != .race || session?.distance_km != raceGoal?.targetDistanceKm) }
    }
    var days: [Day]
    var planStart: Date?
    var planEnd: Date?
    var expired: Bool
    var profileChanged: Bool
    var profileUnknown: Bool
    private var scheduled: [Day] { days.filter(\.canReviewCourse) }
    var plannedCount: Int { scheduled.filter { $0.session.map { $0.kind != .rest } == true }.count }
    var confirmedCount: Int { scheduled.filter { $0.status == .confirmed }.count }
    var plannedMinutes: Double { scheduled.compactMap(\.session).reduce(0) { $0 + $1.duration_minutes } }
    var specifiedDistanceCount: Int { scheduled.filter { $0.session?.kind != .rest && $0.session?.distance_km != nil }.count }
    var plannedDistance: Double { scheduled.compactMap { $0.session?.distance_km }.reduce(0, +) }
    var actual: [ArchiveActivity] { days.flatMap(\.actual) }
    var actualDistance: Double { actual.reduce(0) { $0 + $1.distanceKm } }
    var actualMinutes: Double { actual.reduce(0) { $0 + TrainingFormat.seconds($1.duration) / 60 } }

    init(state: AITrainingDiskState, activities: [ArchiveActivity], window: Window = .plan,
         now: Date = .now, calendar: Calendar = AIDate.localCalendar) {
        let revision = state.effectiveRevision
        let latestSessions = revision?.plan.sessions ?? []
        let sessions = state.calendarSessions
        let dates = latestSessions.compactMap { AIDate.parse($0.date, calendar: calendar) }.sorted()
        planStart = dates.first
        planEnd = dates.last
        let today = calendar.startOfDay(for: now)
        expired = dates.last.map { $0 < today } ?? false
        profileChanged = revision?.profileContext.map { $0 != state.profile } ?? false
        profileUnknown = revision != nil && revision?.profileContext == nil
        let start: Date
        switch window {
        case .plan: start = dates.first ?? today
        case .recent: start = calendar.date(byAdding: .day, value: -6, to: today)!
        case .upcoming: start = today
        case .nextWeek:
            start = calendar.date(byAdding: .day, value: 8 - AIDate.weekday(today, calendar: calendar), to: today)!
        }
        // A HealthKit workout belongs to the calendar day on which it started, even if linked across midnight.
        var seen = Set<String>()
        let finished = activities.filter { TrainingFeedback.finished($0, now: now) && seen.insert($0.id).inserted }
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        let byDay = Dictionary(grouping: finished) { AIDate.key($0.date, calendar: calendar) }
        let byID = Dictionary(uniqueKeysWithValues: finished.map { ($0.id, $0) })
        days = (0..<7).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let key = AIDate.key(date, calendar: calendar)
            let session = sessions.first { $0.date == key }
            let actual = byDay[key] ?? []
            let association = session.flatMap { state.association(for: $0) }
            let linked = association?.activityID.flatMap { byID[$0] }
            let status: Status
            if let session, session.kind != .rest {
                if let association, association.activityID != nil {
                    if let linked {
                        if association.activitySignature != TrainingExecution.activitySignature(linked) { status = .changed }
                        else { status = state.isCompleted(session) ? .confirmed : .linked }
                    } else { status = .missing }
                } else if association?.dismissed != true && !TrainingExecution.candidates(for: session, activities: finished, calendar: calendar).isEmpty {
                    status = .candidate
                } else if !actual.isEmpty { status = .unlinked }
                else { status = date < today ? .noRecord : .scheduled }
            } else { status = session == nil ? .unplanned : .rest }
            return Day(date: date, id: key, session: session, actual: actual, linked: linked, status: status,
                manuallyEdited: session.map { s in state.manualOverrides?.contains { $0.session == s } == true } ?? false,
                raceGoal: state.profile.raceDayKey(calendar: calendar) == key ? state.profile : nil)
        }
    }
}


/// Shared presentation context; it never changes courses or infers readiness.
struct TrainingPlanContext {
    var notice: String?
    var manuallyEdited: Bool
    init(state: AITrainingDiskState, activities: [ArchiveActivity], now: Date = .now,
         calendar: Calendar = AIDate.localCalendar) {
        let revision = state.revisions.last
        manuallyEdited = state.manualOverrides?.contains { edit in
            revision?.plan.sessions.contains(where: { $0.date == edit.session.date && $0 != edit.session }) == true
        } ?? false
        guard let revision else { notice = nil; return }
        let today = AIDate.key(now, calendar: calendar)
        if (revision.plan.sessions.map(\.date).max() ?? "") < today {
            notice = "本期计划已到期，可更新后续七天"
        } else if revision.profileContext.map({ $0 != state.profile }) == true {
            notice = "目标或可训练时间已改变，旧计划待更新"
        } else if revision.profileContext == nil {
            notice = "旧计划缺少目标快照，更新后可核对安排"
        } else if activities.contains(where: { $0.date > revision.createdAt && TrainingFeedback.finished($0, now: now) }) {
            notice = "有新跑步尚未纳入这版计划"
        } else { notice = nil }
    }
}

struct TrainingTodayOverview {
    enum Action { case course, review, calendar }
    var day: TrainingPhaseOverview.Day
    var next: TrainingPhaseOverview.Day?
    var title: String
    var detail: String
    var action: Action
    var actionTitle: String
    init(state: AITrainingDiskState, activities: [ArchiveActivity], now: Date = .now,
         calendar: Calendar = AIDate.localCalendar) {
        let overview = TrainingPhaseOverview(state: state, activities: activities, window: .upcoming, now: now, calendar: calendar)
        day = overview.days[0]
        next = overview.days.dropFirst().first { day in
            day.raceGoal != nil || (day.session?.kind != nil && day.session?.kind != .rest && day.status != .confirmed)
        }
        action = .calendar; actionTitle = "查看训练日历"
        if day.status == .confirmed {
            title = "今日课程已确认完成"; detail = "可回看训练段与实际执行"
            action = .review; actionTitle = "回看执行对照"
        } else if [.candidate, .linked, .unlinked, .changed, .missing].contains(day.status) {
            title = day.status == .missing ? "关联记录暂不可用" : "今日跑步待核对"
            detail = day.status == .changed ? "跑步记录有变化，请重新核对执行" : "核对实际记录后，再确认课程是否完成"
            action = .review; actionTitle = "核对这次训练"
        } else if !day.actual.isEmpty {
            title = "今天已记录 \(day.actual.count) 次跑步"
            detail = day.session?.kind == .rest ? "原定休息，实际跑步已保留" : "当天没有对应课程，记录可在日历查看"
            actionTitle = "查看今天的记录"
        } else if day.needsRaceUpdate {
            title = "今天是比赛日"; detail = "赛事已在日历中，比赛课程仍待安排"
        } else if let session = day.session {
            title = session.kind == .rest ? "今天休息" : session.kind.title
            detail = session.kind == .rest ? "今天没有安排跑步课程" : session.plannedDurationText + " · " + session.intensity
            action = .course; actionTitle = session.kind == .rest ? "查看 / 调整休息日" : "查看今日课程"
        } else {
            title = "今天未安排课程"; detail = "未安排不等于计划休息，可在日历查看后续安排"
        }
    }
}
