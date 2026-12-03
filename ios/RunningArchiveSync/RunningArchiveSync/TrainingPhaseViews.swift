import SwiftUI

struct TrainingPhaseGoalCard: View {
    let profile: AITrainingProfile
    var configure: () -> Void
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text(profile.goal).font(.headline)
                if let date = profile.targetDate {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        let days = AIDate.localCalendar.dateComponents([.day], from: AIDate.localCalendar.startOfDay(for: context.date),
                            to: AIDate.localCalendar.startOfDay(for: date)).day ?? 0
                        Text(date.formatted(.dateTime.year().month().day()) + " · " + (days < 0 ? "目标日期已过" : days == 0 ? "比赛日" : "还有 \(days) 天"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let km = profile.targetDistanceKm { LabeledContent("目标距离", value: String(format: "%g km", km)) }
                if let seconds = profile.targetSeconds { LabeledContent("目标用时", value: TrainingFormat.duration(seconds)) }
                Button("修改目标与可训练时间", action: configure).font(.subheadline)
            }.padding(.top, 10)
        } label: {
            Label(profile.goal, systemImage: "flag.checkered").font(.subheadline).lineLimit(1)
        }.nativeCard()
    }
}

struct TrainingPhaseDashboard: View {
    @EnvironmentObject private var training: AITrainingStore
    @EnvironmentObject private var archive: ArchiveStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var window: TrainingPhaseOverview.Window = .upcoming
    @Binding var selectedDay: String?
    @State private var editingSession: AITrainingSession?
    let revision: AIPlanRevision?
    init(revision: AIPlanRevision?, selectedDay: Binding<String?>) {
        self.revision = revision
        _selectedDay = selectedDay
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let overview = TrainingPhaseOverview(state: training.state, activities: archive.activities, window: window, now: context.date)
            VStack(alignment: .leading, spacing: 16) {
                calendarCard(overview, now: context.date)
                if let revision {
                    DisclosureGroup("本期重点与依据") {
                        phaseCard(revision).padding(.top, 10)
                        NavigationLink("安排依据与历史") { TrainingPlanExplanationView(revision: revision) }
                            .font(.subheadline).padding(.top, 8)
                        Text("生成于 " + revision.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                    }.nativeCard()
                }
            }
        }
        .sheet(item: $editingSession) { session in
            AITrainingSessionEditor(session: session) { selectedDay = $0 }
        }
    }
    private func phaseCard(_ revision: AIPlanRevision) -> some View {
        let context = TrainingPlanContext(state: training.state, activities: archive.activities)
        return VStack(alignment: .leading, spacing: 10) {
            Text(context.notice == nil && !context.manuallyEdited ? "本期重点" : "生成时的训练重点").font(.caption).foregroundStyle(.secondary)
            Text(revision.plan.stage).font(.headline)
            if let notice = context.notice { Text(notice).font(.subheadline).foregroundStyle(.secondary) }
            if context.manuallyEdited {
                Text("课程已手动调整，下方解读保留生成时的判断。").font(.subheadline).foregroundStyle(.secondary)
            }
            if context.notice == nil && !context.manuallyEdited, let brief = revision.plan.brief {
                Text(brief.focus).font(.subheadline)
            }
            if context.notice != nil {
                Button("更新后续安排") { RunningArchiveRuntime.shared.scheduleAnalysis(force: true) }
                    .disabled(training.isWorking || !training.configured)
            }
        }
    }
    private func calendarCard(_ overview: TrainingPhaseOverview, now: Date) -> some View {
        let today = AIDate.key(now, calendar: AIDate.localCalendar)
        let selected = overview.days.first { $0.id == selectedDay }
            ?? overview.days.first { $0.id == today } ?? overview.days[0]
        return VStack(alignment: .leading, spacing: 16) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Text("七天安排").font(.headline)
                    windowMenu
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack {
                    Text("七天安排").font(.headline)
                    Spacer()
                    windowMenu
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(range(overview.days.first!.date, overview.days.last!.date)).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                if !overview.days.contains(where: { $0.id == today }) {
                    Button("回到今天") { window = .upcoming; selectedDay = today }
                        .font(.caption.weight(.semibold))
                }
            }
            if let notice = planNotice(overview) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if training.configured && !training.isWorking {
                        Button(overview.expired ? "生成新安排" : "更新安排") {
                            RunningArchiveRuntime.shared.scheduleAnalysis(force: true)
                        }.font(.caption.weight(.semibold))
                    }
                }
            }
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(overview.days) { day in dayButton(day, selected: day.id == selected.id, today: today).frame(width: 88) }
                    }
                }
            } else {
                HStack(spacing: 4) {
                    ForEach(overview.days) { day in dayButton(day, selected: day.id == selected.id, today: today) }
                }
            }
            Divider()
            dayDetail(selected, now: now)
            DisclosureGroup("七天统计 · 已确认 \(overview.confirmedCount)/\(overview.plannedCount) 课") {
                HStack(alignment: .top, spacing: 24) { totals(overview) }.padding(.vertical, 6)

                Text("实际按跑步开始日汇总，包含本期课程以外的跑步；跨日关联不重复计入。课数只统计已安排课程，比赛课程待更新时不计入。未读取到记录不等于没有训练。")
                    .font(.caption).foregroundStyle(.secondary)
            }.font(.caption)
        }.nativeCard()
        .onAppear {
            if let selectedDay, overview.days.contains(where: { $0.id == selectedDay }) { return }
            selectedDay = selected.id
        }
        .onChange(of: window) { _, _ in
            selectedDay = overview.days.first { $0.id == today }?.id ?? overview.days.first?.id
        }
        .onChange(of: overview.days.map(\.id)) { _, dates in
            if !dates.contains(selectedDay ?? "") { selectedDay = dates.contains(today) ? today : dates.first }
        }
        .onChange(of: selectedDay) { _, date in
            if !overview.days.contains(where: { $0.id == date }) { selectedDay = selected.id }
        }
    }
    private func planNotice(_ overview: TrainingPhaseOverview) -> String? {
        if overview.expired { return "本期计划已结束，可生成新的七天安排。" }
        if overview.profileChanged { return "目标或可训练时间已变化，当前课程仍按旧设置生成。" }
        if overview.profileUnknown { return "这是旧版计划，未保存生成时的目标，无法核对。" }
        return nil
    }
    private var windowMenu: some View {
        Menu {
            Picker("七天范围", selection: $window) {
                ForEach(TrainingPhaseOverview.Window.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: { Label(window.rawValue, systemImage: "calendar").font(.subheadline) }
    }
    private func dayButton(_ day: TrainingPhaseOverview.Day, selected: Bool, today: String) -> some View {
        let title = day.manuallyEdited ? (day.session?.kind.title ?? "未安排") : day.raceGoal != nil ? "比赛" : (day.session?.kind.title ?? "未安排")
        let accessibility = day.date.formatted(date: .complete, time: .omitted) + "，" + title + "，" + (day.needsRaceUpdate ? "比赛课程待更新" : day.status.rawValue)
        return Button { selectedDay = day.id } label: {
            VStack(spacing: 5) {
                Text(day.id == today ? "今天" : day.date.formatted(.dateTime.weekday(.abbreviated))).font(.caption2)
                Text(String(AIDate.localCalendar.component(.day, from: day.date))).font(.title3.bold())
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 76).padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? RunTheme.accent : RunTheme.page, in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) {
                if day.status == .confirmed {
                    Image(systemName: "checkmark.circle.fill").font(.caption2)
                        .foregroundStyle(selected ? Color.white : RunTheme.route).padding(4)
                } else if let symbol = statusSymbol(day.status) {
                    Image(systemName: symbol).font(.caption2)
                        .foregroundStyle(selected ? Color.white : RunTheme.accent).padding(4)
                        .accessibilityHidden(true)
                }
            }
        }.buttonStyle(.plain)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func statusSymbol(_ status: TrainingPhaseOverview.Status) -> String? {
        switch status {
        case .linked: return "questionmark.circle.fill"
        case .candidate, .unlinked, .changed, .missing: return "exclamationmark.circle.fill"
        default: return nil
        }
    }

    @ViewBuilder private func totals(_ overview: TrainingPhaseOverview) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("当前计划 · \(overview.plannedCount) 课").font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%g 分钟", overview.plannedMinutes)).font(.headline)
            Text("含距离课预计用时").font(.caption2).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 5) {
            Text("实际跑步 · \(overview.actual.count) 次").font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%.0f 分钟", overview.actualMinutes)).font(.headline)
            Text(String(format: "%.2f km", overview.actualDistance)).font(.caption)
        }
    }
    private func dayDetail(_ day: TrainingPhaseOverview.Day, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(day.date.formatted(.dateTime.month().day().weekday())).font(.subheadline).foregroundStyle(.secondary)
            if let race = day.raceGoal {
                Label(race.goal, systemImage: "flag.checkered").font(.title3.bold())
                Text(String(format: "%g km", race.targetDistanceKm ?? 0) + (race.targetSeconds.map { " · 目标 " + TrainingFormat.duration($0) } ?? ""))
                    .font(.subheadline)
                if day.needsRaceUpdate {
                    if !day.actual.isEmpty || day.date < AIDate.localCalendar.startOfDay(for: now) {
                        Text("原计划未安排对应的比赛课程。以当天实际记录核对，不为过去的跑步补写计划。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("比赛课程待安排，更新后可核对分段或同步到手表。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("更新比赛周安排") { RunningArchiveRuntime.shared.scheduleAnalysis(force: true) }
                            .disabled(training.isWorking || !training.configured)
                    }
                } else if day.manuallyEdited && day.session?.kind != .race {
                    Text("这天有目标赛事，也有你手动修改的安排。请确认是否参赛，或修改目标日期。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let session = day.session, day.canReviewCourse {
                let canEdit = day.date >= AIDate.localCalendar.startOfDay(for: now)
                    && training.state.scheduledSessions.contains(where: { $0 == session })
                    && !training.state.completed.contains(where: { $0.id == day.id })
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        if day.raceGoal == nil || session.kind != .race {
                            Label(session.kind.title, systemImage: session.kind == .rest ? "moon" : "figure.run")
                                .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if day.manuallyEdited || canEdit {
                            HStack(alignment: .firstTextBaseline) {
                                if day.manuallyEdited { Text("固定安排").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if canEdit {
                                    Button("修改") { editingSession = session }.font(.subheadline)
                                        .accessibilityIdentifier("training.calendar.edit")
                                }
                            }
                        }
                    }
                } else {
                    HStack(alignment: .top) {
                        if day.raceGoal == nil || session.kind != .race {
                            Label(session.kind.title, systemImage: session.kind == .rest ? "moon" : "figure.run").font(.headline)
                        }
                        Spacer()
                        if day.manuallyEdited { Text("固定安排").font(.caption).foregroundStyle(.secondary) }
                        if canEdit {
                            Button("修改") { editingSession = session }.font(.subheadline)
                                .accessibilityIdentifier("training.calendar.edit")
                        }
                    }
                }
                Text((session.kind == .rest ? "" : session.plannedDurationText + " · ") + day.status.rawValue)
                    .font(.caption).foregroundStyle(day.status == .confirmed ? RunTheme.route : .secondary)
                NavigationLink { AITrainingSessionView(session: session, editable: true) } label: {
                    Label(session.kind == .rest ? "休息安排与更多" : [.candidate, .linked, .unlinked, .changed, .missing].contains(day.status) ? "核对实际跑步" : day.status == .confirmed ? "回看执行对照" : "实际执行与更多", systemImage: "chevron.right")
                        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.bordered).tint(RunTheme.accent)
                if session.kind != .rest {
                    if let workout = session.workout {
                        TrainingDayWorkoutOutline(workout: workout)
                    } else if !session.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(session.steps.enumerated()), id: \.offset) { _, step in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(step.phase) · \(Int(step.minutes)) 分钟").font(.subheadline.weight(.medium))
                                    Text(step.instructions).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    DisclosureGroup("强度与目的") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(session.intensity)
                            Text(session.purpose)
                            if let km = session.distance_km { Text(String(format: "参考距离 %.1f km", km)) }
                        }.font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                    }.font(.subheadline)
                } else {
                    Text(session.purpose).font(.subheadline).foregroundStyle(.secondary)
                }
            } else if day.raceGoal == nil {
                Text("这一天未安排课程").font(.headline)
            }
            if day.date >= AIDate.localCalendar.startOfDay(for: now), day.status != .confirmed {
                NavigationLink { CourseLibraryView(initialDate: day.id) } label: {
                    Label(day.session == nil ? "选择常练课程" : "换一节常练课程", systemImage: "calendar.badge.plus")
                        .font(.subheadline)
                }.buttonStyle(.borderedProminent)
            }
            if let linked = day.linked, !day.actual.contains(where: { $0.id == linked.id }) {
                Text("跨日关联的跑步（计入其开始日）").font(.caption).foregroundStyle(.secondary)
                activityRow(linked, linked: true)
            }
            if !day.actual.isEmpty {
                Divider()
                Text("当天实际跑步").font(.subheadline.bold())
                ForEach(day.actual) { activity in activityRow(activity, linked: day.linked?.id == activity.id) }
            }
        }
    }
    private func activityRow(_ activity: ArchiveActivity, linked: Bool) -> some View {
        NavigationLink { ActivityDetailView(activity: activity) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(activity.date.formatted(.dateTime.hour().minute()) + String(format: " · %.2f km · ", activity.distanceKm) + activity.duration)
                    .font(.subheadline).foregroundStyle(.primary)
                if linked { Text("已关联本课").font(.caption).foregroundStyle(.secondary) }
            }.padding(.vertical, 4)
        }
    }
    private func range(_ start: Date, _ end: Date) -> String {
        start.formatted(.dateTime.month().day()) + " – " + end.formatted(.dateTime.month().day())
    }
}

private struct TrainingDayWorkoutOutline: View {
    let workout: RunWorkoutStructure

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            step("热身", workout.warmup)
            ForEach(Array(workout.blocks.enumerated()), id: \.offset) { index, block in
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("训练组 \(index + 1)").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(block.repetitions > 1 ? "\(block.repetitions) 轮" : "1 轮").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(block.steps.enumerated()), id: \.offset) { _, interval in
                        step(interval.purpose.title, interval.step)
                    }
                }.padding(12).background(RunTheme.page, in: RoundedRectangle(cornerRadius: 12))
            }
            step("放松", workout.cooldown)
        }.padding(.vertical, 4)
    }

    private func step(_ title: String, _ step: RunWorkoutStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.subheadline.weight(.medium))
                    Spacer()
                    Text(step.goalText).font(.subheadline).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text(step.goalText).font(.subheadline).monospacedDigit()
                }
            }
            Text(step.instructions).font(.caption).foregroundStyle(.secondary)
            if let target = step.targetText { Text(target).font(.caption).foregroundStyle(RunTheme.accent) }
        }
    }
}

/// Detailed reasoning is deliberately separate from the execution calendar.
struct TrainingPlanExplanationView: View {
    @EnvironmentObject private var training: AITrainingStore
    @EnvironmentObject private var archive: ArchiveStore
    let revision: AIPlanRevision
    var body: some View {
        let context = TrainingPlanContext(state: training.state, activities: archive.activities)
        List {
            Section {
                Text("生成于 " + revision.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                if training.current?.id != revision.id {
                    Text("这是历史版本，当前安排请查看训练日历。").font(.subheadline)
                } else {
                    if context.manuallyEdited { Text("课程已手动调整：以下为生成时的依据，实际安排以当前日历为准。").font(.subheadline) }
                    if let notice = context.notice { Text(notice).font(.subheadline) }
                }
            }
            if let brief = revision.plan.brief {
                Section("近期观察") {
                    ForEach(Array(brief.observations.enumerated()), id: \.offset) { _, text in Text(text) }
                }
                Section("生成时的安排建议") {
                    ForEach(Array(brief.actions.enumerated()), id: \.offset) { _, text in Text(text) }
                }
            }
            Section {
                DisclosureGroup(revision.plan.brief == nil ? "旧版分析原文" : "完整分析") {
                    Text("生成时的分析记录；课程调整以当前日历为准。").font(.caption).foregroundStyle(.secondary)
                    Text(revision.plan.summary)
                    Text(revision.plan.run_review)
                }
                if let context = revision.analysisContext {
                    NavigationLink("数据依据") { AIAnalysisEvidenceView(context: context) }
                }
                DisclosureGroup("数据局限") {
                    ForEach(revision.plan.limitations, id: \.self) { Text($0).font(.subheadline) }
                }
                NavigationLink("计划历史") { AITrainingHistoryView() }
            }
        }.navigationTitle("安排依据").navigationBarTitleDisplayMode(.inline)
    }
}
