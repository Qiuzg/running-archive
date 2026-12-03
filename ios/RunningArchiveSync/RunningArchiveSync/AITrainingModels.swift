import Foundation

struct AITrainingProfile: Codable, Equatable {
    var goal = "保持规律跑步，逐步提升耐力"
    var targetDistanceKm: Double? = nil
    var targetDate: Date? = nil
    var targetSeconds: Double? = nil
    // ISO weekday: Monday = 1, Sunday = 7.
    var availableDays = [2, 4, 6, 7]
    var minutesPerDay: Double = 60
    var longRunDay = 7
    var longRunMinutes: Double = 120

    mutating func useRaceGoal(_ race: RaceGoal) {
        goal = race.name
        targetDistanceKm = race.distanceKm
        targetDate = race.date
        targetSeconds = race.targetSeconds
    }

    func validate(now _: Date = .now) throws {
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              goal.count <= 1000, !availableDays.isEmpty,
              Set(availableDays).count == availableDays.count,
              availableDays.allSatisfy({ (1...7).contains($0) }),
              availableDays.contains(longRunDay),
              minutesPerDay.isFinite, (10...300).contains(minutesPerDay),
              longRunMinutes.isFinite, (10...480).contains(longRunMinutes) else {
            throw AITrainingError.invalid("请填写目标、可训练日期及有效的训练时长。")
        }
        if let km = targetDistanceKm, !km.isFinite || !(0.1...300).contains(km) {
            throw AITrainingError.invalid("目标距离无效。")
        }
        if let seconds = targetSeconds, !seconds.isFinite || !(1...604800).contains(seconds) || targetDistanceKm == nil {
            throw AITrainingError.invalid("目标成绩需要同时设置目标距离。")
        }
        // A saved target remains context after its date passes. It neither proves participation
        // nor blocks the next plan; session dates are validated against the future plan window.
    }

    /// An explicit dated distance goal is a calendar event, independent of weekly availability.
    func raceDayKey(calendar: Calendar) -> String? {
        guard let date = targetDate, let km = targetDistanceKm, km.isFinite, km > 0 else { return nil }
        return AIDate.key(date, calendar: calendar)
    }

    static func targetTime(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              values.last! < 60, values[values.count - 2] < 60 else { return nil }
        let seconds = values.reduce(0) { $0 * 60 + $1 }
        return (1...604800).contains(seconds) ? seconds : nil
    }
}

struct AITrainingConfiguration: Codable, Equatable {
    static let defaultBaseURL = "https://api.deepseek.com"
    // Official API alias for DeepSeek-V4.1-Flash; not "deepseek-v4.1-flash".
    static let defaultModel = "deepseek-flash"
    var baseURL = defaultBaseURL
    var model = defaultModel
    var enabled = false
    var automatic = true

    var endpoint: URL? { apiBase?.appendingPathComponent("chat/completions") }
    var modelsEndpoint: URL? { apiBase?.appendingPathComponent("models") }

    private var apiBase: URL? {
        guard let base = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              base.scheme == "https", base.host != nil, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil else { return nil }
        return base
    }
}

enum AITrainingError: LocalizedError {
    case invalid(String)
    case http(Int)
    case emptyResponse
    case responseFormat
    case truncatedResponse
    case filteredResponse
    case unreadable
    var errorDescription: String? {
        switch self {
        case .invalid(let text): text
        case .http(401), .http(403): "DeepSeek 鉴权失败，请检查 API Key 和账户权限。"
        case .http(402): "DeepSeek 账户余额不足，请充值后重试。"
        case .http(429): "DeepSeek 请求繁忙，请稍后重试。"
        case .http(let code): "DeepSeek 请求失败（HTTP \(code)），已保留原计划。"
        case .emptyResponse: "接口未返回完整的模型回复，请重试；原计划已保留。"
        case .responseFormat: "接口返回的数据不符合 Chat Completions 响应格式，无法读取模型回复。请重试或检查基础地址。"
        case .truncatedResponse: "模型回复达到输出长度上限，内容不完整，请重试；原计划已保留。"
        case .filteredResponse: "模型回复被服务端过滤，没有生成可用内容；原计划已保留。"
        case .unreadable: "本机 AI 计划无法读取，已保留原文件，请先备份并检查。"
        }
    }
}

enum AITrainingKind: String, Codable, CaseIterable {
    case rest, easy, recovery, long, tempo, intervals, race
    var title: String {
        switch self {
        case .rest: "休息"; case .easy: "轻松跑"; case .recovery: "恢复跑"
        case .long: "长距离"; case .tempo: "节奏跑"; case .intervals: "间歇跑"; case .race: "比赛"
        }
    }
}

struct AITrainingStep: Codable, Equatable {
    var phase: String
    var minutes: Double
    var instructions: String
}

struct AITrainingSession: Codable, Identifiable, Equatable {
    var date: String
    var kind: AITrainingKind
    var duration_minutes: Double
    var distance_km: Double?
    var pace_seconds_per_km_min: Double?
    var pace_seconds_per_km_max: Double?
    var intensity: String
    var purpose: String
    var steps: [AITrainingStep]
    var evidence_ids: [String]
    var workout: RunWorkoutStructure? = nil
    var id: String { date }
}

struct AITrainingAdjustment: Codable, Equatable {
    var date: String
    var change: String
    var reason: String
    var evidence_ids: [String]
}

struct AITrainingBrief: Codable, Equatable {
    var focus: String
    var observations: [String]
    var actions: [String]

    func validate() throws {
        let texts = [focus] + observations + actions
        guard !focus.isEmpty, focus.count <= 60,
              (1...3).contains(observations.count), (1...3).contains(actions.count),
              texts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 90 && !$0.contains("\n") }),
              !texts.contains(where: { text in
                  ["whole_activity", "fullEffortConfirmed", "minutesPerDay", "longRunDay", "evidence_ids", "null", "schema_version"].contains { text.contains($0) }
              }) else {
            throw AITrainingError.invalid("训练解读过长或包含内部字段，请重新生成；原计划已保留。")
        }
    }
}

struct AITrainingPlan: Codable, Equatable {
    var schema_version: Int
    var stage: String
    var summary: String
    var run_review: String
    var sessions: [AITrainingSession]
    var adjustments: [AITrainingAdjustment]
    var limitations: [String]
    var feedback_review: [AITrainingFeedbackReview]? = nil
    var brief: AITrainingBrief? = nil

    func validate(profile: AITrainingProfile, start: Date, evidenceIDs: Set<String>, calendar: Calendar,
                  fixedSessions: [AITrainingSession] = []) throws {
        guard (1...2).contains(schema_version), !stage.isEmpty, !summary.isEmpty, sessions.count == 7 else {
            throw AITrainingError.invalid("模型返回的计划结构不完整，原计划已保留。")
        }
        let expected = (0..<7).map { AIDate.key(calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar) }
        guard sessions.map(\.date).sorted() == expected.sorted() else {
            throw AITrainingError.invalid("模型返回的日期不符合未来七天窗口，原计划已保留。")
        }
        let fixedByDate = Dictionary(fixedSessions.map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        guard fixedByDate.count == fixedSessions.count, Set(fixedByDate.keys).isSubset(of: Set(expected)) else {
            throw AITrainingError.invalid("固定课程日期无效，请重新整理安排。")
        }
        for session in sessions {
            let fixed = fixedByDate[session.date]
            let isFixed = fixed == session
            guard fixed == nil || isFixed else { throw AITrainingError.invalid("新计划改变了固定课程，原安排已保留。") }
            let targetRace = !isFixed && session.date == profile.raceDayKey(calendar: calendar)
            if targetRace && (session.kind != .race || session.distance_km != profile.targetDistanceKm) {
                throw AITrainingError.invalid("目标比赛日必须安排对应距离的比赛，不能替换为休息或普通训练；原计划已保留。")
            }
            guard let date = AIDate.parse(session.date, calendar: calendar),
                  session.duration_minutes.isFinite, session.duration_minutes >= 0,
                  !session.purpose.isEmpty, !session.intensity.isEmpty,
                  (isFixed || Set(session.evidence_ids).isSubset(of: evidenceIDs)) else {
                throw AITrainingError.invalid("模型返回的训练字段或依据无效，原计划已保留。")
            }
            if let km = session.distance_km, !km.isFinite || km < 0 || km > 300 {
                throw AITrainingError.invalid("模型返回的距离无效。")
            }
            let paces = [session.pace_seconds_per_km_min, session.pace_seconds_per_km_max]
            guard paces.allSatisfy({ $0 == nil || ($0!.isFinite && (120...1200).contains($0!)) }),
                  (paces[0] == nil) == (paces[1] == nil),
                  paces[0] == nil || paces[0]! <= paces[1]! else {
                throw AITrainingError.invalid("模型返回的配速区间无效。")
            }
            if session.kind == .rest {
                guard session.duration_minutes == 0, (session.distance_km ?? 0) == 0,
                      session.steps.isEmpty, session.workout == nil, paces[0] == nil else {
                    throw AITrainingError.invalid("休息日包含了训练内容，原计划已保留。")
                }
            } else {
                let day = AIDate.weekday(date, calendar: calendar)
                let limit = day == profile.longRunDay ? profile.longRunMinutes : profile.minutesPerDay
                guard (targetRace || isFixed || profile.availableDays.contains(day)), session.duration_minutes > 0,
                      session.duration_minutes <= (targetRace || isFixed ? 10080 : limit) else {
                    throw AITrainingError.invalid("训练日期或时长不符合你的设置，原计划已保留。")
                }
                if schema_version == 2 || session.workout != nil {
                    guard session.workout != nil, session.steps.isEmpty, paces[0] == nil else {
                        throw AITrainingError.invalid("新计划必须使用明确分段，不能同时提供另一套步骤或配速。")
                    }
                    let workout = try session.resolvedWorkout()
                    if targetRace {
                        let work = workout.blocks.flatMap { block in
                            block.steps.filter { $0.purpose == .work }.map { ($0.step, block.repetitions) }
                        }
                        let meters = work.reduce(0.0) { $0 + $1.0.value * Double($1.1) }
                        guard work.allSatisfy({ $0.0.goal == .distance }),
                              abs(meters - (profile.targetDistanceKm ?? 0) * 1000) <= 1 else {
                            throw AITrainingError.invalid("比赛主体分段必须覆盖目标距离，原计划已保留。")
                        }
                    }
                } else {
                    guard !session.steps.isEmpty,
                      session.steps.allSatisfy({ $0.minutes.isFinite && $0.minutes > 0 && !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                      Set(["热身", "主体", "放松"]).isSubset(of: Set(session.steps.map(\.phase))),
                      abs(session.steps.reduce(0) { $0 + $1.minutes } - session.duration_minutes) <= 1 else {
                    throw AITrainingError.invalid("训练日期、时长或步骤不符合你的设置，原计划已保留。")
                    }
                }
            }
        }
        guard adjustments.allSatisfy({
            expected.contains($0.date) && !$0.change.isEmpty && !$0.reason.isEmpty &&
            Set($0.evidence_ids).isSubset(of: evidenceIDs)
        }) else { throw AITrainingError.invalid("计划调整的日期或依据无效。") }
    }
}

// Decode saved v1/v2 revisions while accepting fresh plans without the legacy adjustments field.
extension AITrainingPlan {
    private enum CodingKeys: String, CodingKey {
        case schema_version, stage, summary, run_review, sessions, adjustments, limitations, feedback_review, brief
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema_version = try values.decode(Int.self, forKey: .schema_version)
        stage = try values.decode(String.self, forKey: .stage)
        summary = try values.decode(String.self, forKey: .summary)
        run_review = try values.decode(String.self, forKey: .run_review)
        sessions = try values.decode([AITrainingSession].self, forKey: .sessions)
        adjustments = try values.decodeIfPresent([AITrainingAdjustment].self, forKey: .adjustments) ?? []
        limitations = try values.decode([String].self, forKey: .limitations)
        feedback_review = try values.decodeIfPresent([AITrainingFeedbackReview].self, forKey: .feedback_review)
        brief = try values.decodeIfPresent(AITrainingBrief.self, forKey: .brief)
    }
}

enum AIDate {
    static var localCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }
    static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    static func parse(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              self.key(date, calendar: calendar) == key else { return nil }
        return date
    }
    static func weekday(_ date: Date, calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7 + 1
    }
}

struct AICompletedSession: Codable, Identifiable {
    var session: AITrainingSession
    var activityIDs: [String]
    var confirmedAt: Date? = nil
    var id: String { session.date }
}

struct AIPlanRevision: Codable, Identifiable {
    var id = UUID().uuidString
    var createdAt: Date
    var model: String
    var promptVersion: String
    var inputFingerprint: String
    var plan: AITrainingPlan
    var analysisContext: TrainingAnalysisContext? = nil
    var feedbackContext: [RunSubjectiveFeedback]? = nil
    var profileContext: AITrainingProfile? = nil
    var fixedScheduleContext: AIFixedScheduleContext? = nil
}

/// A reusable local course carries structure, never the source activity's evidence or completion.
struct CourseTemplate: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var session: AITrainingSession
    var updatedAt: Date
}

struct AITrainingDiskState: Codable {
    var version = 1
    var profile = AITrainingProfile()
    var configuration = AITrainingConfiguration()
    var revisions: [AIPlanRevision] = []
    var completed: [AICompletedSession] = []
    var lastFingerprint = ""
    var lastSuccess: Date? = nil
    var nextRetry: Date? = nil
    var lastError: String? = nil
    var manualOverrides: [AITrainingSessionOverride]? = nil
    var associations: [TrainingSessionAssociation]? = nil
    var courseTemplates: [CourseTemplate]? = nil
}

extension AITrainingPlan {
    func validateAnalysis(_ context: TrainingAnalysisContext?, fixedSessions: [AITrainingSession] = []) throws {
        let generated = sessions.filter { !fixedSessions.contains($0) }
        if context?.hasPaceCalibration != true,
           generated.contains(where: { $0.pace_seconds_per_km_min != nil || $0.pace_seconds_per_km_max != nil || $0.workout?.hasPace == true }) {
            throw AITrainingError.invalid("缺少近期能力标定，模型仍返回精确配速；原计划已保留，请重试。")
        }
        if generated.contains(where: { $0.workout?.allSteps.contains(where: { $0.heart_rate_min != nil || $0.heart_rate_max != nil }) == true }) {
            throw AITrainingError.invalid("模型返回了尚未支持自动标定的精确心率目标，原计划已保留；如有需要可手动设置提醒。")
        }
    }
}

extension AITrainingPlan {
    /// Fresh output has a bounded reading layer; old revisions remain fully decodable.
    func validatePresentation(fixedSessions: [AITrainingSession] = []) throws {
        guard let brief, stage.count <= 24 else {
            throw AITrainingError.invalid("模型未返回简明训练解读，请重新生成；原计划已保留。")
        }
        try brief.validate()
        guard sessions.filter({ !fixedSessions.contains($0) }).allSatisfy({ $0.purpose.count <= 90 && $0.intensity.count <= 60 &&
            ($0.workout?.allSteps.allSatisfy { $0.instructions.count <= 100 } ?? true) }) else {
            throw AITrainingError.invalid("课程说明过长，请重新生成；原计划已保留。")
        }
    }
}


/// Only courses near this planning window constrain the next request. Completion evidence stays local.
struct AIFixedScheduleContext: Codable, Equatable {
    var sessions: [AITrainingSession] = []
    var nearby: [AITrainingSession] = []

    init(sessions: [AITrainingSession] = [], nearby: [AITrainingSession] = []) {
        self.sessions = sessions; self.nearby = nearby
    }

    init(state: AITrainingDiskState, start: Date, now: Date, calendar: Calendar) throws {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 6, to: start)!
        let lower = max(today, calendar.date(byAdding: .day, value: -1, to: start)!)
        let upper = calendar.date(byAdding: .day, value: 1, to: end)!
        var byDay = (state.manualOverrides ?? []).reduce(into: [String: AITrainingSession]()) { $0[$1.session.date] = $1.session }
        // A confirmed snapshot is protected even if a future date was explicitly selected.
        for completed in state.completed where completed.confirmedAt != nil { byDay[completed.id] = completed.session }
        for session in byDay.values.sorted(by: { $0.date < $1.date }) {
            guard let date = AIDate.parse(session.date, calendar: calendar), date >= lower, date <= upper else { continue }
            guard !session.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !session.intensity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AITrainingError.invalid("固定课程缺少目的或强度，请先检查这一天的安排。")
            }
            if session.kind == .rest {
                guard session.duration_minutes == 0, session.workout == nil, session.steps.isEmpty,
                      (session.distance_km ?? 0) == 0,
                      session.pace_seconds_per_km_min == nil, session.pace_seconds_per_km_max == nil else {
                    throw AITrainingError.invalid("固定休息日包含训练内容，请先检查安排。")
                }
            } else { _ = try session.resolvedWorkout() }
            if date >= start && date <= end { sessions.append(session) }
            else { nearby.append(session) }
        }
    }

    var requestSessions: [AITrainingSession] { sessions.map(Self.withoutEvidence) }
    var requestNearby: [AITrainingSession] { nearby.map(Self.withoutEvidence) }
    private static func withoutEvidence(_ original: AITrainingSession) -> AITrainingSession {
        var value = original; value.evidence_ids = []; return value
    }
}

extension AITrainingPlan {
    /// The model must acknowledge the executable constraint; local text and identity remain authoritative.
    func preservingFixedSchedule(_ context: AIFixedScheduleContext) throws -> Self {
        let dates = Set(sessions.map(\.date))
        guard sessions.count == 7, dates.count == 7,
              Set(context.sessions.map(\.date)).count == context.sessions.count,
              context.sessions.allSatisfy({ dates.contains($0.date) }) else {
            throw AITrainingError.invalid("新计划日期或固定课程不完整，原安排已保留。")
        }
        let fixed = Dictionary(uniqueKeysWithValues: context.sessions.map { ($0.date, $0) })
        var result = self
        result.sessions = try sessions.map { generated in
            guard let original = fixed[generated.date] else { return generated }
            guard Self.sameExecution(generated, original) else {
                throw AITrainingError.invalid("新计划未遵守 \(original.date) 的固定课程，原安排已保留，请重试。")
            }
            return original
        }
        return result
    }

    /// This is a scheduling guard for key courses, not a physiological load or recovery score.
    func validateScheduleSpacing(_ context: AIFixedScheduleContext, calendar: Calendar) throws -> [String] {
        let fixed = Set((context.sessions + context.nearby).map(\.date))
        let ordered = (sessions + context.nearby).sorted { $0.date < $1.date }
        var notices: [String] = []
        func isKey(_ session: AITrainingSession) -> Bool {
            [.long, .tempo, .intervals, .race].contains(session.kind)
        }
        for (a, b) in zip(ordered, ordered.dropFirst()) where isKey(a) && isKey(b) {
            guard let start = AIDate.parse(a.date, calendar: calendar),
                  let end = AIDate.parse(b.date, calendar: calendar),
                  calendar.dateComponents([.day], from: start, to: end).day == 1 else { continue }
            if fixed.contains(a.date) && fixed.contains(b.date) {
                notices.append("\(a.date) 与 \(b.date) 均有固定关键课程，本次保留你的安排。")
            } else {
                throw AITrainingError.invalid("\(a.date) 与 \(b.date) 连续安排了关键课程，请重新生成；固定课程和原计划已保留。")
            }
        }
        return notices
    }

    private static func sameExecution(_ a: AITrainingSession, _ b: AITrainingSession) -> Bool {
        guard a.date == b.date, a.kind == b.kind,
              abs(a.duration_minutes - b.duration_minutes) * 60 <= 1,
              a.distance_km == b.distance_km,
              a.pace_seconds_per_km_min == b.pace_seconds_per_km_min,
              a.pace_seconds_per_km_max == b.pace_seconds_per_km_max else { return false }
        func executable(_ value: RunWorkoutStructure?) -> RunWorkoutStructure? {
            guard var value else { return nil }
            value.warmup.instructions = ""; value.cooldown.instructions = ""
            for block in value.blocks.indices {
                for step in value.blocks[block].steps.indices { value.blocks[block].steps[step].step.instructions = "" }
            }
            return value
        }
        return executable(a.workout) == executable(b.workout) && a.steps == b.steps
    }
}
