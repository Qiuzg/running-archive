import Charts
import SwiftUI

struct TrainingAnalysisHome: View {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    @EnvironmentObject private var training: AITrainingStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingLoadEvidence = false
    @AppStorage("trainingOverview.showWeek") private var showWeek = true
    @AppStorage("trainingOverview.showLoad") private var showLoad = true
    private var dashboard: TrainingDashboard {
        TrainingDashboard(summaries: analytics.summaries, records: values, timeline: analytics.loadTimeline(now: .now), now: .now, calendar: analytics.calendar)
    }
    private var values: [RunTrainingAnalysis] { analytics.validRecords }
    private var loadInsight: AnalysisInsight {
        let days = analytics.loadTimeline(now: .now)
        return AnalysisInsights.load(days.last, hasMeasurements: values.contains { $0.load.usable })
    }
    var body: some View {
        let data = dashboard
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TimelineView(.periodic(from: .now, by: 60)) { context in adviceCard(now: context.date) }
                if analytics.isWorking || analytics.isPreparing || analytics.isPaused || analytics.errorMessage != nil {
                    TrainingAnalysisUpdateStatus().nativeCard()
                }
                if showWeek { weeklyCard(data) }
                if showLoad { loadCard(data) }
                NavigationLink { TrainingAnalysisDetailsView() } label: {
                    HStack {
                        Label("查看详细指标", systemImage: "chart.xyaxis.line")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.font(.subheadline).nativeCard()
                }.buttonStyle(.plain)
            }.padding(16)
        }
        .background(RunTheme.page).navigationTitle("训练分析").navigationBarTitleDisplayMode(.large)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            NavigationLink { TrainingAnalysisSettingsView() } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("分析设置")
        } }
        .task { await analytics.prepareHeartRateProfile(archive: archive, authorize: true); analytics.start(archive: archive, recoveryAccess: true) }
        .refreshable { await analytics.refresh(archive: archive) }
        .sheet(isPresented: $showingLoadEvidence) {
            NavigationStack {
                TrainingLoadEvidenceView(data: data, insight: loadInsight)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingLoadEvidence = false } } }
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }
    private func weeklyCard(_ data: TrainingDashboard) -> some View {
        NavigationLink { TrainingWeekHistoryView() } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("本周训练", systemImage: "calendar").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) { weekSummary(data) }
                    VStack(alignment: .leading, spacing: 4) { weekSummary(data) }
                }
                if data.weeks.contains(where: { $0.count > 0 }) {
                    Chart(data.weeks) { week in
                        BarMark(x: .value("周", week.start, unit: .weekOfYear), y: .value("公里", week.kilometers))
                            .foregroundStyle(week.start == data.current.start ? RunTheme.accent : RunTheme.route.opacity(0.55))
                    }
                    .environment(\.calendar, analytics.calendar)
                    .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 48)
                    .accessibilityLabel("近8周跑量，最后一柱为本周截至现在")
                } else {
                    Text("近8周暂无跑步记录").font(.caption).foregroundStyle(.secondary)
                }
                Text(String(format: "上周同期 %.1f km · %d 次", data.previousComparableKilometers, data.previousComparableCount))
                    .font(.caption).foregroundStyle(.secondary)
            }.foregroundStyle(.primary).nativeCard()
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func weekSummary(_ data: TrainingDashboard) -> some View {
        Text(String(format: "%.1f km", data.current.kilometers)).font(.title2.bold()).monospacedDigit()
        Text("\(data.current.count) 次 · 周一至今").font(.subheadline).foregroundStyle(.secondary)
    }
    private func loadCard(_ data: TrainingDashboard) -> some View {
        let insight = loadInsight
        return VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { loadHeader }
            } else {
                HStack { loadHeader }
            }
            Text(insight.headline).font(.title3.bold())
            if values.contains(where: { $0.load.usable }) {
                let days = Array(analytics.loadTimeline(now: .now).suffix(28)).filter { $0.shortLoad.isFinite && $0.longLoad.isFinite }
                let completeTrend = days.allSatisfy(\.completeHistory)
                Chart(days) { day in
                    LineMark(x: .value("日期", day.date), y: .value("负荷", day.shortLoad), series: .value("周期", "7日"))
                        .foregroundStyle(RunTheme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: completeTrend ? [] : [4, 3]))
                    LineMark(x: .value("日期", day.date), y: .value("负荷", day.longLoad), series: .value("周期", "42日"))
                        .foregroundStyle(RunTheme.route)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: completeTrend ? [] : [4, 3]))
                }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 48)
                    .accessibilityLabel("近28天的7日与42日加权负荷趋势，虚线表示此期间含不完整历史")
                HStack(spacing: 12) {
                    Label("7日", systemImage: "circle.fill").foregroundStyle(RunTheme.accent)
                    Label("42日", systemImage: "circle.fill").foregroundStyle(RunTheme.route)
                    Spacer()
                    if data.loadRatio == nil { Text("参照尚不完整").foregroundStyle(.secondary) }
                }.font(.caption2)
            } else {
                Text("心率数据整理后可查看趋势").font(.caption).foregroundStyle(.secondary)
            }
            NavigationLink { TrainingAnalysisModule(section: .load) } label: {
                HStack {
                    Text("查看负荷详情")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.font(.subheadline)
            }
        }.nativeCard()
    }
    @ViewBuilder private var loadHeader: some View {
        Label("近期负荷", systemImage: "waveform.path.ecg").font(.headline)
        if !dynamicTypeSize.isAccessibilitySize { Spacer() }
        Button { showingLoadEvidence = true } label: {
            Label("数据依据", systemImage: "info.circle").font(.caption)
        }.accessibilityIdentifier("training.loadEvidence")
    }
    private func adviceCard(now: Date) -> some View {
        let focus = TrainingTodayOverview(state: training.state, activities: archive.activities, now: now)
        let context = TrainingPlanContext(state: training.state, activities: archive.activities, now: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("今天").font(.headline)
                Spacer()
                Text(now.formatted(.dateTime.month().day().weekday())).font(.caption).foregroundStyle(.secondary)
                if training.isWorking { ProgressView().controlSize(.small) }
            }
            Text(focus.title).font(.title2.bold())
            Text(focus.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            if focus.day.manuallyEdited { Label("按你的手动安排", systemImage: "pencil").font(.caption).foregroundStyle(.secondary) }
            if let notice = context.notice {
                Label(notice, systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
            }
            if focus.action != .calendar, let session = focus.day.session {
                NavigationLink(focus.actionTitle) { AITrainingSessionView(session: session, editable: true) }
                    .buttonStyle(.borderedProminent)
            } else {
                NavigationLink(focus.actionTitle) { AITrainingView(selectedDay: focus.day.id) }.buttonStyle(.borderedProminent)
            }
            if let next = focus.next {
                HStack {
                    Text("随后").foregroundStyle(.secondary)
                    Text(next.date.formatted(.dateTime.month().day()) + " · " + (next.manuallyEdited ? (next.session?.kind.title ?? "未安排") : next.raceGoal != nil ? "比赛" : (next.session?.kind.title ?? "未安排")))
                    Spacer()
                    NavigationLink("日历") { AITrainingView(selectedDay: next.id) }
                }.font(.caption)
            }
            if let target = training.state.profile.targetDate {
                Divider()
                let days = AIDate.localCalendar.dateComponents([.day], from: AIDate.localCalendar.startOfDay(for: now), to: AIDate.localCalendar.startOfDay(for: target)).day ?? 0
                HStack(alignment: .firstTextBaseline) {
                    Text(training.state.profile.goal).font(.subheadline.bold())
                    Spacer()
                    Text(days < 0 ? "目标日期已过" : days == 0 ? "比赛日" : "还有 \(days) 天").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.nativeCard()
    }

}

struct TrainingAnalysisUpdateStatus: View {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    private var isUpdating: Bool { analytics.isWorking || analytics.isPreparing }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if isUpdating && !analytics.isPaused { ProgressView().controlSize(.small) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(analytics.requiresCacheRebuild ? "分析数据暂时无法读取" : analytics.isPaused ? "分析整理已暂停" : isUpdating ? "正在更新分析" : "部分分析未更新")
                        .font(.subheadline)
                    if isUpdating && !analytics.isPreparing && !analytics.progress.isEmpty {
                        Text(analytics.progress).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if analytics.requiresCacheRebuild {
                    NavigationLink("检查设置") { TrainingAnalysisSettingsView() }
                } else if analytics.isPaused {
                    Button("继续") { analytics.resume(archive: archive) }
                } else if isUpdating {
                    Button("暂停") { analytics.stop() }
                } else {
                    Button("重试") { Task { await analytics.refresh(archive: archive) } }
                }
            }
            if let error = analytics.errorMessage, !isUpdating {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }.font(.subheadline)
    }
}

struct TrainingWeekHistoryView: View {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    @State private var metric = "跑量"
    @State private var selectedWeek: Date?

    var body: some View {
        let data = TrainingDashboard(summaries: analytics.summaries, records: analytics.validRecords,
                                     timeline: analytics.loadTimeline(now: .now), now: .now, calendar: analytics.calendar)
        let week = data.week(containing: selectedWeek, calendar: analytics.calendar) ?? data.current
        let index = data.weeks.firstIndex { $0.id == week.id } ?? data.weeks.count - 1
        let ids = Set(week.activityIDs)
        let activities = archive.activities.filter { ids.contains($0.id) }
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Button { selectedWeek = data.weeks[index - 1].start } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }.disabled(index == 0).accessibilityLabel("前一周")
                        Spacer(minLength: 0)
                        VStack(spacing: 3) {
                            Text(week.start == data.current.start ? "本周至今" : "每周汇总").font(.headline)
                            Text(weekRange(week)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button { selectedWeek = data.weeks[index + 1].start } label: {
                            Image(systemName: "chevron.right").frame(width: 44, height: 44)
                        }.disabled(index == data.weeks.count - 1).accessibilityLabel("后一周")
                    }
                    Text(String(format: "%.1f km · %d 次", week.kilometers, week.count))
                        .font(.title2.bold()).monospacedDigit()
                    if week.start == data.current.start {
                        Text(String(format: "上周同期 %.1f km · %d 次", data.previousComparableKilometers, data.previousComparableCount))
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Button("回到本周") { selectedWeek = data.current.start }.font(.subheadline)
                    }
                    Divider()
                    LabeledContent(week.complete ? "心率负荷" : "已知心率负荷",
                                   value: week.measured == 0 && week.count > 0 ? "—" : String(format: "%.0f AU", week.knownLoad))
                    if !week.complete {
                        Text("\(week.measured)/\(week.count) 次具备完整负荷").font(.caption).foregroundStyle(.secondary)
                    }
                }.nativeCard()
                VStack(alignment: .leading, spacing: 14) {
                    Text("近8周趋势").font(.headline)
                    Picker("周趋势指标", selection: $metric) {
                        Text("跑量").tag("跑量")
                        Text("心率负荷").tag("负荷")
                    }.pickerStyle(.segmented)
                    Chart(data.weeks) { item in
                        BarMark(x: .value("周", item.start, unit: .weekOfYear),
                                y: .value(metric == "跑量" ? "公里" : "已知负荷", metric == "跑量" ? item.kilometers : item.knownLoad))
                            .foregroundStyle(item.start == week.start ? RunTheme.accent : RunTheme.route)
                            .opacity(metric == "负荷" && !item.complete ? 0.4 : 1)
                            .accessibilityLabel(weekRange(item))
                            .accessibilityValue(metric == "跑量" ? String(format: "%.1f 公里，%d 次跑步", item.kilometers, item.count) : item.measured == 0 && item.count > 0 ? "心率负荷暂不可用" : String(format: "%.0f AU，%d 次负荷完整", item.knownLoad, item.measured))
                    }
                    .environment(\.calendar, analytics.calendar)
                    .chartXAxis {
                        AxisMarks(values: data.weeks.enumerated().filter { $0.offset.isMultiple(of: 2) }.map { $0.element.start }) {
                            AxisGridLine()
                            AxisTick()
                            AxisValueLabel(format: .dateTime.month().day())
                        }
                    }.frame(height: 160).chartYAxisLabel(metric == "跑量" ? "km" : "AU")
                        .chartXSelection(value: Binding(get: { selectedWeek }, set: { if let date = $0 { selectedWeek = date } }))
                        .accessibilityLabel("近8周" + (metric == "跑量" ? "跑量" : "已知心率负荷") + "趋势")
                    Text(metric == "跑量" ? "点选一周，查看汇总和跑步记录。" : "浅色柱表示负荷有缺失；空白不一定代表休息。")
                        .font(.caption).foregroundStyle(.secondary)
                }.nativeCard()
                VStack(alignment: .leading, spacing: 12) {
                    Text("这周的跑步").font(.headline)
                    if activities.isEmpty {
                        Text("这周没有参与训练分析的跑步").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(activities.enumerated()), id: \.element.id) { index, activity in
                            if index > 0 { Divider() }
                            NavigationLink { ActivityDetailView(activity: activity) } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(activity.date.formatted(.dateTime.month().day().weekday())).font(.subheadline)
                                        Text(activity.duration + " · " + activity.pace + " /km").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(String(format: "%.1f km", activity.distanceKm)).font(.subheadline).monospacedDigit()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.nativeCard()
                NavigationLink("查看训练分布与历史") { TrainingAnalysisModule(section: .structure) }
                    .font(.subheadline).nativeCard()
            }.padding(16)
        }.background(RunTheme.page).navigationTitle("本周与历史").navigationBarTitleDisplayMode(.inline)
            .refreshable { await analytics.refresh(archive: archive) }
    }

    private func weekRange(_ week: TrainingDashboard.Week) -> String {
        let end = analytics.calendar.date(byAdding: .day, value: 6, to: week.start) ?? week.start
        return week.start.formatted(.dateTime.month().day()) + "–" + end.formatted(.dateTime.month().day())
    }
}

private struct TrainingLoadEvidenceView: View {
    let data: TrainingDashboard
    let insight: AnalysisInsight
    var body: some View {
        List {
            Section("当前结论") {
                Text(insight.headline).font(.headline)
                Text(insight.detail)
                Text(insight.note).font(.caption).foregroundStyle(.secondary)
            }
            Section("近28天数据") {
                LabeledContent("跑步记录", value: "\(data.recentCount) 次")
                LabeledContent("负荷完整", value: "\(data.measuredCount) 次")
                if data.measuredCount < data.recentCount {
                    Text("其余记录尚未形成完整的心率负荷。缺失不代表休息，也不会补零。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("长期参照") {
                if let ratio = data.loadRatio {
                    LabeledContent("短期 / 长期", value: String(format: "%.2f ×", ratio))
                } else {
                    Text("暂不可比较，等待完整且足够长的历史参照。")
                }
                Text("使用7日、42日时间常数对同一段历史负荷进行加权。历史需126日预热；首页虚线表示所示期间含不完整历史，仅反映已知负荷趋势。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("计算口径") {
                Text("Edwards心率负荷，只统计跑步。AU为相对单位；短长期比值不能单独表示恢复程度或受伤风险，也不能与其他产品的评分直接比较。")
                    .font(.caption).foregroundStyle(.secondary)
                NavigationLink("公式与数据来源") { TrainingAnalysisMethodsView() }
            }
        }.navigationTitle("负荷的数据依据").navigationBarTitleDisplayMode(.inline)
    }
}

