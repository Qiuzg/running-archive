import Charts
import SwiftUI

enum TrainingAnalysisSection: String, CaseIterable, Identifiable {
    case load = "训练负荷", aerobic = "相似跑步对比", structure = "跑量与频率"
    case performance = "跑步表现", recovery = "睡眠与心率", form = "跑姿与功率"
    var id: Self { self }
    var icon: String {
        switch self {
        case .load: "waveform.path.ecg"; case .aerobic: "heart"; case .structure: "chart.bar"
        case .performance: "chart.line.uptrend.xyaxis"; case .recovery: "moon.zzz"; case .form: "figure.run"
        }
    }
    var detail: String {
        switch self {
        case .load: "最近是否比平常练得更多"
        case .aerobic: "同样的心率，能否跑得更快"
        case .structure: "跑了多少，训练如何分布"
        case .performance: "完成过什么成绩，如何理解换算"
        case .recovery: "最近睡眠和心率是否偏离平时"
        case .form: "相近配速下，动作有什么变化"
        }
    }
}

struct TrainingAnalysisEntry: View {
    var body: some View {
        NavigationLink { TrainingAnalysisHome() } label: {
            HStack(spacing: 14) {
                Image(systemName: "chart.xyaxis.line").font(.title2).foregroundStyle(RunTheme.route)
                VStack(alignment: .leading, spacing: 4) {
                    Text("训练分析").font(.headline).foregroundStyle(.primary)
                    Text("训练安排 · 周趋势 · 负荷变化").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.nativeCard()
        }.buttonStyle(.plain)
    }
}

struct TrainingAnalysisDetailsView: View {
    var body: some View {
        List {
            Section("训练趋势") {
                ForEach([TrainingAnalysisSection.load, .structure, .aerobic], id: \.self) { section in
                    metric(section)
                }
            }
            Section("其他指标") {
                NavigationLink { ReferenceMetricTrendsView() } label: {
                    Label("体能参考与长期趋势", systemImage: "heart.text.clipboard")
                }
                ForEach([TrainingAnalysisSection.performance, .recovery, .form], id: \.self) { section in
                    metric(section)
                }
            }
        }.navigationTitle("详细指标").navigationBarTitleDisplayMode(.inline)
    }
    private func metric(_ section: TrainingAnalysisSection) -> some View {
        NavigationLink { TrainingAnalysisModule(section: section) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(section.rawValue)
                Text(section.detail).font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        }
    }
}

struct TrainingAnalysisModule: View {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    let section: TrainingAnalysisSection
    var month: Date? = nil
    @State private var days = 84
    @State private var selectedDate: Date?
    @State private var selectedFormMetric: ExportMetric = .steps
    private var start: Date { month ?? (days == 366 ? analytics.calendar.dateInterval(of: .year, for: .now)!.start : analytics.calendar.date(byAdding: .day, value: -days, to: .now)!) }
    private var end: Date { month.flatMap { analytics.calendar.date(byAdding: .month, value: 1, to: $0) } ?? .now }
    private var records: [RunTrainingAnalysis] { analytics.validRecords.filter { $0.date >= start && $0.date < end } }
    private var runs: [AnalysisRunSummary] { analytics.summaries.filter { $0.date >= start && $0.date < end } }
    private var context: TrainingAnalysisContext { analytics.context(activities: archive.activities, now: .now) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if month == nil && section != .recovery {
                    Picker("观察范围", selection: $days) {
                        Text("四周").tag(28); Text("十二周").tag(84); Text("本年").tag(366)
                    }.pickerStyle(.segmented)
                }
                Group {
                    switch section {
                    case .load: loadBody
                    case .aerobic: aerobicBody
                    case .structure: structureBody
                    case .performance: performanceBody
                    case .recovery: recoveryBody
                    case .form: formBody
                    }
                }
                DisclosureGroup("数据状态") { coverageCard.padding(.top, 8) }.font(.caption)
            }.padding(16)
        }
        .background(RunTheme.page).navigationTitle(section.rawValue).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            NavigationLink { TrainingAnalysisSettingsView() } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("分析设置")
        } }
        .task {
            await analytics.prepareHeartRateProfile(archive: archive, authorize: true)
            analytics.start(archive: archive, recoveryAccess: section == .recovery)
            if let month {
                // Older monthly summaries stay immediate; only that month's raw records are requested here.
                for activity in archive.analysisActivities.filter({ $0.date >= month && $0.date < end }) {
                    if Task.isCancelled { break }
                    _ = try? await analytics.analyze(activity: activity, archive: archive)
                }
                analytics.flush()
            }
        }
        .onChange(of: days) { _, value in analytics.start(archive: archive, days: value == 366 ? (analytics.calendar.ordinality(of: .day, in: .year, for: .now) ?? 126) + 126 : 126) }
    }
    private var coverageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("数据覆盖").font(.subheadline.weight(.semibold))
            Text("\(runs.count) 次跑步 · \(records.count) 次已整理过程数据")
            if analytics.isWorking || analytics.isPreparing || analytics.isPaused || analytics.errorMessage != nil {
                TrainingAnalysisUpdateStatus()
            } else {
                if !analytics.progress.isEmpty { Text(analytics.progress) }
                Button("更新分析") { Task { await analytics.refresh(archive: archive) } }
            }
        }.font(.caption).foregroundStyle(.secondary).nativeCard()
    }
    @ViewBuilder private var loadBody: some View {
        if analytics.calibration.validMaximum(at: .now) == nil {
            VStack(alignment: .leading, spacing: 14) {
                Text("暂时缺少心率负荷参考").font(.headline)
                Text(analytics.heartRateProfile?.ageStatus ?? "正在读取健康年龄。未获得适用年龄时，Apple区间仍可独立展示。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("重新读取健康资料") { Task { await analytics.prepareHeartRateProfile(archive: archive, authorize: true, force: true); analytics.start(archive: archive) } }.buttonStyle(.bordered)
                Text("请在Apple健康中填写出生日期并允许读取。手动最大心率是可选覆盖，不要求额外测试。")
                    .font(.caption).foregroundStyle(.secondary)
            }.nativeCard()
            appleZoneOverview
        } else {
            let coverage = TrainingAnalysisMath.loadCoverage(runs, analyses: records)
            if coverage.calculated == 0 || coverage.pending > 0 || !coverage.reasons.isEmpty || coverage.complete < coverage.expected { loadCoverageCard(coverage) }
            let hasLoad = records.contains { $0.load.value != nil }
            let allDays = analytics.loadTimeline(now: .now)
            let shown = allDays.filter { $0.date >= start && $0.date < end }
            if hasLoad, let last = shown.last {
                VStack(alignment: .leading, spacing: 14) {
                    let insight = AnalysisInsights.load(last, hasMeasurements: true)
                    Text(insight.headline).font(.title3.bold())
                    Text(insight.detail).font(.subheadline)
                    Text(insight.note).font(.caption).foregroundStyle(.secondary)
                    Chart(shown) { day in
                        LineMark(x: .value("日期", day.date), y: .value("负荷", day.shortLoad), series: .value("类型", "短期"))
                            .foregroundStyle(by: .value("类型", "短期"))
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: day.completeHistory ? [] : [4, 3]))
                        LineMark(x: .value("日期", day.date), y: .value("负荷", day.longLoad), series: .value("类型", "长期"))
                            .foregroundStyle(by: .value("类型", "长期"))
                    }.frame(height: 200).chartForegroundStyleScale(["短期": RunTheme.accent, "长期": RunTheme.route])
                        .chartYAxisLabel("AU/日").chartXSelection(value: $selectedDate)
                    if let selectedDate, let picked = shown.min(by: { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }) {
                        Text(picked.date.formatted(.dateTime.month().day()) + String(format: " · 短期 %.1f / 长期 %.1f AU/日", picked.shortLoad, picked.longLoad)).font(.caption).monospacedDigit()
                    }
                    DisclosureGroup("查看负荷数值") {
                        HStack(spacing: 24) {
                            analysisNumber("短期", last.shortLoad, unit: "AU/日")
                            analysisNumber("长期", last.longLoad, unit: "AU/日")
                        }.padding(.top, 8)
                    }.font(.caption)
                    DisclosureGroup("曲线说明") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("7日更敏感，42日提供较长时间的训练背景。短期高于长期，表示最近的加权训练刺激更高；不等于疲劳或受伤风险。")
                            Text("只包含跑步。缺失数据不补零；历史需126日预热，未完整时不能判断是否已恢复。")
                        }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                    }.font(.caption)
                }.nativeCard()
            }
            appleZoneOverview
            DisclosureGroup("心率参考与估算依据") { maximumReferenceCard.padding(.top, 8) }.font(.caption)
            runRows(records.sorted { $0.date > $1.date }) { run in
                VStack(alignment: .leading, spacing: 12) {
                    let insight = AnalysisInsights.session(run, history: analytics.validRecords)
                    Text(insight.headline).font(.subheadline.weight(.medium))
                    Text(insight.detail).font(.caption).foregroundStyle(.secondary)
                    if let zones = run.appleHeartRateZones {
                        DisclosureGroup("Apple心率区间") { AppleHeartRateZonesContent(zones: zones).padding(.top, 10) }.font(.subheadline)
                    }
                }
            }
        }
    }
    @ViewBuilder private var appleZoneOverview: some View {
        if let latest = records.sorted(by: { $0.date > $1.date }).first(where: { $0.appleHeartRateZones != nil }), let zones = latest.appleHeartRateZones {
            VStack(alignment: .leading, spacing: 12) {
                Text("Apple心率区间").font(.headline)
                Text("最近一次 · " + latest.date.formatted(.dateTime.month().day())).font(.caption).foregroundStyle(.secondary)
                AppleHeartRateZonesContent(zones: zones, compact: true)
            }.nativeCard()
        } else if let zones = analytics.heartRateProfile?.preferredZones {
            VStack(alignment: .leading, spacing: 12) {
                Text("Apple当前心率区间").font(.headline)
                AppleHeartRateZonesContent(zones: zones, compact: true)
            }.nativeCard()
        } else {
            analysisMessage("Apple心率区间", analytics.heartRateProfile?.zoneStatus ?? "正在读取Apple心率区间；历史记录可能没有保存区间信息。")
        }
    }
    private var maximumReferenceCard: some View {
        let reference = analytics.calibration.reference(at: .now)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(reference.estimated ? "最大心率 · 自动估算" : "最大心率参考").font(.subheadline.weight(.semibold))
                Spacer()
                Text(reference.bpm.map { String(format: "%.1f bpm", $0) } ?? "—").font(.subheadline).monospacedDigit()
            }
            Text(reference.estimated ? "根据健康中的年龄估算，可能与实际最大心率有差异。" : "采用你设置的最大心率参考。")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("估算依据与用途") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(reference.explanation)
                    Text("只用于Edwards参考负荷；Apple心率区间单独读取，不由此公式生成。可在右上角设置中手动覆盖。")
                }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }.font(.caption)
        }.nativeCard()
    }
    private func loadCoverageCard(_ coverage: AnalysisLoadCoverage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(coverage.calculated > 0 ? "当前范围 · \(coverage.calculated) 次有负荷结果" : (analytics.isWorking ? "正在计算心率负荷" : "当前范围暂无可计算负荷"))
                .font(.headline)
            Text("已整理 \(coverage.processed)/\(coverage.expected) 次 · \(coverage.complete) 次满足计算条件")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(coverage.reasons, id: \.reason) { item in
                Text("\(item.count) 次：\(item.reason)").font(.caption).foregroundStyle(.secondary)
            }
            if coverage.pending > 0 {
                Text("\(coverage.pending) 次尚未得到过程结果，不会作为零负荷。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if coverage.expected == 0 {
                Text("当前日期范围没有跑步记录，可切换十二周或本年查看。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !analytics.isWorking && coverage.calculated < coverage.expected {
                Button("重新读取心率数据") { analytics.start(archive: archive, force: true) }.font(.subheadline)
            }
        }.nativeCard()
    }
    @ViewBuilder private var aerobicBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相似跑步中的效率变化").font(.headline)
            if let trend = context.aerobic.first {
                AnalysisTrendRow(title: "速度 / 心率效率", trend: trend, showGuide: false)
            }
            Text("比较窗口：近28天与此前28天；上方范围仅控制下面的记录图表。")
                .font(.caption).foregroundStyle(.secondary)
            if analytics.calibration.reference(at: .now).bpm == nil {
                Text("尚未获得适用年龄或手动最大心率，无法确认低强度条件。可在右上角检查健康资料授权与参考设置。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if analytics.calibration.reference(at: .now).estimated {
                Text("低强度筛选依赖年龄估算最大心率，存在个体误差；不代表实测强度分区。").font(.caption).foregroundStyle(.secondary)
            }
        }.nativeCard()
        let points = records.filter { $0.efficiency.usable }
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("每次跑步的效率").font(.headline)
                Chart(points) { run in
                    PointMark(x: .value("日期", run.date), y: .value("米/心跳", run.efficiency.value!))
                        .foregroundStyle(run.efficiency.complete ? RunTheme.route : .gray)
                }.frame(height: 180).chartYScale(domain: analysisChartDomain(points.compactMap { $0.efficiency.value }, minimumSpan: 0.1))
                    .chartYAxisLabel("m/beat").chartXSelection(value: $selectedDate)
                if let selectedDate, let picked = points.min(by: { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }) {
                    Text(picked.date.formatted(.dateTime.month().day()) + String(format: " · %.3f m/beat", picked.efficiency.value!)).font(.caption).monospacedDigit()
                }
                Text("只显示条件足够的记录；天气等因素仍可能影响比较。").font(.caption2).foregroundStyle(.secondary)
            }.nativeCard()
        }
        runRows(points.sorted { $0.date > $1.date }) { run in
            VStack(alignment: .leading, spacing: 8) {
                Text(AnalysisReading.metric(run.efficiency)).font(.subheadline)
                if run.drift.usable { Text(AnalysisReading.metric(run.drift)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        let exclusions = AnalysisInsights.aerobicExclusions(records)
        if !exclusions.isEmpty {
            DisclosureGroup("未纳入的\(records.count - points.count)次跑步") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("这些跑步保留在记录中；不适合本次对比，不代表训练没有效果。")
                    ForEach(exclusions, id: \.reason) { item in Text("\(item.count)次：\(item.reason)") }
                }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }.nativeCard()
        }
    }
    private var structureBody: some View {
        let weeks = TrainingAnalysisMath.weeks(runs, analyses: records, now: .now, calendar: analytics.calendar)
        return VStack(alignment: .leading, spacing: 18) {
            if let week = weeks.max(by: { $0.start < $1.start }) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("最近一周实际跑量").font(.headline)
                    Text(String(format: "这一周已跑%d次，共%.1f公里；最长一次%.1f公里。", week.count, week.kilometers, week.longestKm)).font(.subheadline)
                    Text("周一开始统计；未结束的一周为累计值，不直接与完整周比较。最长一次的占比用于观察跑量是否集中，不是达标分数。")
                        .font(.caption).foregroundStyle(.secondary)
                }.nativeCard()
            }
            appleZoneOverview
            VStack(alignment: .leading, spacing: 14) {
                Text("周跑量").font(.headline)
                if weeks.isEmpty { Text("当前范围没有记录").font(.subheadline).foregroundStyle(.secondary) }
                else {
                    Chart(weeks) { week in
                        BarMark(x: .value("周", week.start), y: .value("公里", week.kilometers)).foregroundStyle(RunTheme.route)
                    }.frame(height: 180).chartYAxisLabel("km").chartXSelection(value: $selectedDate)
                    if let selectedDate, let picked = weeks.min(by: { abs($0.start.timeIntervalSince(selectedDate)) < abs($1.start.timeIntervalSince(selectedDate)) }) {
                        Text(picked.start.formatted(.dateTime.month().day()) + String(format: " 起 · %.1f km", picked.kilometers)).font(.caption).monospacedDigit()
                    }
                }
                Text("按周一开始分组 · km").font(.caption).foregroundStyle(.secondary)
            }.nativeCard()
            ForEach(weeks.reversed()) { week in
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(week.start.formatted(.dateTime.month().day())) 起的一周").font(.headline)
                    LabeledContent("跑量 / 次数", value: String(format: "%.1f km · %d 次", week.kilometers, week.count))
                    LabeledContent("累计运动时间", value: "\(Int(week.seconds / 60)) 分钟")
                    LabeledContent("最长一次", value: String(format: "%.1f km · 占周跑量 %.0f%%", week.longestKm, (week.longestShare ?? 0) * 100))
                    let coverage = week.expectedSeconds > 0 ? week.classifiedSeconds / week.expectedSeconds : 0
                    Text("已分类心率覆盖 \(Int(min(1, coverage) * 100))% 的运动时间；未覆盖部分不推算强度，边界周可能不完整。").font(.caption).foregroundStyle(.secondary)
                    if week.classifiedSeconds > 0 {
                        DisclosureGroup("查看强度分布") {
                            Text(analytics.calibration.reference(at: .now).estimated ? "Edwards参考分区 · 年龄估算" : "Edwards参考分区 · 手动最大心率").font(.caption.weight(.semibold))
                            if week.zoneSeconds[0] > 0 { LabeledContent("低于50%最大心率", value: String(format: "%.1f 分钟", week.zoneSeconds[0] / 60)).font(.caption) }
                            ForEach(1...5, id: \.self) { index in
                                HStack {
                                    Text("\(50 + (index - 1) * 10)–\(50 + index * 10)% 最大心率").font(.caption)
                                    Spacer()
                                    Text(String(format: "%.1f 分钟", week.zoneSeconds[index] / 60)).font(.caption).monospacedDigit()
                                }
                            }
                        }.font(.caption)
                    }
                }.font(.subheadline).nativeCard()
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("训练间隔").font(.headline)
                let ordered = runs.sorted { $0.date < $1.date }
                if ordered.count < 2 { Text("至少需要两次跑步").font(.caption).foregroundStyle(.secondary) }
                else {
                    ForEach(Array(ordered.suffix(8).enumerated()), id: \.element.id) { _, run in
                        if let previous = ordered.last(where: { $0.date < run.date }) {
                            LabeledContent(run.date.formatted(.dateTime.month().day()), value: String(format: "距上次 %.1f 小时", run.date.timeIntervalSince(previous.date) / 3600)).font(.subheadline)
                        }
                    }
                }
            }.nativeCard()
        }
    }
    private var performanceBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink { PersonalRecordsView() } label: { Label("我的个人纪录", systemImage: "medal") }.nativeCard()
            let performances = records.compactMap(\.performance)
            if let best = performances.max(by: { $0.index < $1.index }) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("这段时间完成过的较好表现").font(.subheadline).foregroundStyle(.secondary)
                    Text(String(format: "%.2f公里 · ", best.distanceKm) + analysisTime(best.elapsedSeconds)).font(.title2.bold())
                    Text(best.date.formatted(.dateTime.year().month().day())).font(.caption).foregroundStyle(.secondary)
                    Text(best.fullEffortConfirmed ? "你已确认这次充分发挥，可作为训练安排的参考。" : "先看这次实际完成的成绩；尚未确认是否充分发挥，不把它当成当前能力上限。")
                        .font(.subheadline)
                    Text("轻松跑慢一些不会被判定为能力下降。").font(.caption).foregroundStyle(.secondary)
                    if let activity = archive.activities.first(where: { $0.id == best.activityID }) {
                        NavigationLink("查看这次跑步") { ActivityDetailView(activity: activity) }.font(.subheadline)
                    }
                    DisclosureGroup("参考数值与其他距离换算") {
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent("经典成绩指数", value: String(format: "%.1f", best.index))
                            ForEach([5.0, 10.0, 21.0975, 42.195], id: \.self) { distance in
                                if let seconds = TrainingAnalysisMath.equivalentSeconds(index: best.index, distanceKm: distance) {
                                    LabeledContent(distance == 21.0975 ? "半马" : (distance == 42.195 ? "全马" : "\(Int(distance)) km"), value: analysisTime(seconds))
                                }
                            }
                            Text("换算不保证能在实战完成；也不是高驰跑步能力分数。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 10)
                    }.font(.caption)
                }.nativeCard()
            }
            if let trend = context.aerobic.first, trend.recent != nil, trend.baseline != nil {
                VStack(alignment: .leading, spacing: 12) {
                    Text("相似跑步中的变化").font(.headline)
                    Text(AnalysisReading.change(trend)).font(.subheadline)
                    Text("比较相近心率和速度的稳定片段，说明同样心率下跑得怎样；天气等条件仍会影响结果。")
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink("查看可比较的跑步") { TrainingAnalysisModule(section: .aerobic) }.font(.subheadline)
                }.nativeCard()
            }
            DisclosureGroup("Apple记录的体能数据") {
                NavigationLink("VO₂ max与心率恢复") { ReferenceMetricTrendsView() }.padding(.top, 10)
            }.font(.subheadline).nativeCard()
        }
    }
    private var recoveryBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("这些变化会作为AI训练建议的背景，不单独计算恢复分数。")
                .font(.subheadline).foregroundStyle(.secondary)
            if analytics.isRefreshingRecovery {
                HStack { ProgressView().controlSize(.small); Text("正在更新睡眠与心率") }.font(.caption)
            }
            let available = context.recovery.filter { AnalysisInsights.recovery($0) != nil }
            if available.isEmpty {
                analysisMessage("还不能和自己的平时水平比较", "睡眠或心率记录还不足。已有跑步分析和AI训练不受影响，这里不反复列出空数值。")
            }
            ForEach(available) { trend in
                if let insight = AnalysisInsights.recovery(trend) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(insight.headline).font(.headline)
                        Text(insight.detail).font(.subheadline)
                        Text(insight.note).font(.caption).foregroundStyle(.secondary)
                    }.nativeCard()
                }
            }
            DisclosureGroup("记录范围与可用数据") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("近期为7个完整日，此前为28日；只比较相同来源和采样时段。")
                    ForEach(context.recovery) { trend in
                        Text(analysisMetricName(trend.metric) + "：近期\(trend.recentCount)个有效日，此前\(trend.baselineCount)个。")
                        if trend.recent == nil, let reason = trend.reason { Text(reason) }
                    }
                    ForEach(analytics.recovery.notes, id: \.self) { Text($0) }
                }.font(.caption).foregroundStyle(.secondary).padding(.top, 10)
            }.font(.caption).nativeCard()
        }
    }
    private var formBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("比较近28天与此前28天；图表显示当前所选范围。只在相近速度、相同来源下比较，数值高低不等于跑姿好坏。").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                Text("稳定片段的测量变化").font(.headline)
                Picker("跑姿指标", selection: $selectedFormMetric) {
                    Text("步频").tag(ExportMetric.steps); Text("步幅").tag(ExportMetric.stride)
                    Text("触地").tag(ExportMetric.contact); Text("振幅").tag(ExportMetric.oscillation); Text("功率").tag(ExportMetric.power)
                }.pickerStyle(.segmented)
                Text(AnalysisReading.guide(selectedFormMetric.rawValue).meaning).font(.caption).foregroundStyle(.secondary)
                let points = records.compactMap { run -> (RunTrainingAnalysis, AnalysisFormValue)? in
                    guard run.efficiency.value != nil,
                          let form = run.stableForm.first(where: { $0.metric == selectedFormMetric.rawValue && $0.value.usable && !$0.sourceGroup.isEmpty }) else { return nil }
                    return (run, form)
                }
                let keys = Array(Set(points.map { $0.1.sourceGroup })).sorted()
                if points.isEmpty { Text("尚无符合稳定片段与覆盖条件的记录").font(.caption).foregroundStyle(.secondary) }
                else {
                    Chart(Array(points.enumerated()), id: \.offset) { _, pair in
                        PointMark(x: .value("日期", pair.0.date), y: .value(selectedFormMetric.unit, pair.1.value.value!))
                            .foregroundStyle(by: .value("来源", "来源组\((keys.firstIndex(of: pair.1.sourceGroup) ?? 0) + 1)"))
                    }.frame(height: 180).chartYScale(domain: analysisChartDomain(points.compactMap { $0.1.value.value }, minimumSpan: selectedFormMetric == .stride ? 0.1 : (selectedFormMetric == .oscillation ? 1 : 10)))
                        .chartYAxisLabel(selectedFormMetric.unit).chartXSelection(value: $selectedDate)
                    if let selectedDate, let p = points.min(by: { abs($0.0.date.timeIntervalSince(selectedDate)) < abs($1.0.date.timeIntervalSince(selectedDate)) }) {
                        Text(p.0.date.formatted(.dateTime.month().day()) + String(format: " · %.2f %@", p.1.value.value!, selectedFormMetric.unit)).font(.caption).monospacedDigit()
                    }
                }
                Text("图中不同来源分组着色；相近配速的严格比较见下方。").font(.caption2).foregroundStyle(.secondary)
            }.nativeCard()
            ForEach(context.form) { trend in
                VStack(alignment: .leading, spacing: 12) {
                    Text(analysisMetricName(trend.metric)).font(.headline)
                    AnalysisTrendRow(title: "近期水平", trend: trend)
                }.nativeCard()
            }
            runRows(records.sorted { $0.date > $1.date }) { run in
                VStack(spacing: 10) {
                    ForEach(run.form) { value in AnalysisMetricRow(title: analysisMetricName(value.metric), value: value.value, metric: value.metric) }
                }
            }
        }
    }
    private func runRows<Content: View>(_ runs: [RunTrainingAnalysis], @ViewBuilder content: @escaping (RunTrainingAnalysis) -> Content) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(runs) { run in
                if let activity = archive.activities.first(where: { $0.id == run.id }) {
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink { RunTrainingAnalysisView(activity: activity) } label: {
                            HStack {
                                Text(run.date.formatted(.dateTime.month().day()))
                                Text(String(format: "%.2f km", run.distanceKm)).foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }.font(.subheadline.weight(.semibold))
                        }
                        content(run)
                    }.nativeCard()
                }
            }
        }
    }
}

struct TrainingAnalysisSettingsView: View {
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    @EnvironmentObject private var archive: ArchiveStore
    @State private var maximum = ""
    @State private var source = ""
    @State private var selectedPerformance = ""
    @State private var useManualMaximum = false
    @State private var error: String?
    @State private var saved = false
    @State private var isSaving = false
    @AppStorage("trainingOverview.showWeek") private var showWeek = true
    @AppStorage("trainingOverview.showLoad") private var showLoad = true
    @FocusState private var editing: Bool
    var body: some View {
        Form {
            Section("首页显示") {
                Toggle("本周训练", isOn: $showWeek)
                Toggle("近期负荷", isOn: $showLoad)
                Text("今天的安排始终显示；隐藏的指标仍可从详细指标进入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section { NavigationLink("计算依据与数据规则") { TrainingAnalysisMethodsView() } }
            Section("自动读取与估算") {
                let reference = analytics.calibration.reference(at: .now)
                LabeledContent(reference.estimated ? "自动估算最大心率" : "当前最大心率参考", value: reference.bpm.map { String(format: "%.1f bpm", $0) } ?? "暂不可用")
                Text(reference.estimated ? "根据健康中的年龄估算，可能与个人实际值有差异。" : "优先采用有效的手动参考；未设置时自动按年龄估算。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("最大心率计算依据") { Text(reference.explanation).font(.caption).foregroundStyle(.secondary) }
                Text(analytics.heartRateProfile?.zoneStatus ?? "正在读取Apple心率区间…").font(.caption).foregroundStyle(.secondary)
                Button("重新读取健康资料") { Task { await analytics.prepareHeartRateProfile(archive: archive, authorize: true, force: true); analytics.start(archive: archive) } }
                Text("年龄来自健康出生日期；只保存计算所需年龄，原始出生日期不保存、不发送给AI。").font(.caption).foregroundStyle(.secondary)
            }
            Section("可选 · 手动覆盖") {
                Toggle("使用手动最大心率", isOn: $useManualMaximum)
                if useManualMaximum {
                    HStack { TextField("已知可靠参考", text: $maximum).keyboardType(.decimalPad).focused($editing); Text("bpm").foregroundStyle(.secondary) }
                    TextField("来源，例如已有测试或设备设置", text: $source).focused($editing)
                }
                Text("默认自动估算，关闭手动覆盖并保存即可恢复自动。手动设置不改变Apple区间，也不要求额外进行极限测试。").font(.caption).foregroundStyle(.secondary)
            }
            Section("可选 · 近期比赛或充分发挥的测试") {
                Picker("成绩依据", selection: $selectedPerformance) {
                    Text("尚未确认").tag("")
                    ForEach(analytics.validRecords.compactMap(\.performance).filter { $0.date >= Date.now.addingTimeInterval(-90 * 86400) }) { p in
                        Text(p.date.formatted(.dateTime.month().day()) + String(format: " · %.2f km", p.distanceKm)).tag(p.activityID)
                    }
                }
                Text("选择即确认这次记录可作为近期能力标定。未选择时，成绩指数只表示已完成表现，AI不输出未经标定的精确训练配速。无需逐条分类或打标签。").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("保存分析设置") { Task { await save() } }.disabled(isSaving)
                if saved { Label("已保存，过程数据将按同一口径重新计算", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary) }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("分析缓存") {
                Text("仅缓存可重算的派生指标；更改校准会使旧计算失效。原始运动与AI历史计划保留。").font(.caption)
                Button("重建分析缓存") {
                    Task {
                        isSaving = true
                        defer { isSaving = false }
                        do { try await analytics.rebuild(); analytics.start(archive: archive, recoveryAccess: true) }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(isSaving)
            }
            Section { NavigationLink("计算方法与来源") { TrainingAnalysisMethodsView() } }
        }
        .navigationTitle("分析设置").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } } }
        .onAppear {
            useManualMaximum = analytics.calibration.maximumHeartRate != nil
            maximum = analytics.calibration.maximumHeartRate.map { String(format: "%g", $0) } ?? ""
            source = analytics.calibration.source; selectedPerformance = analytics.calibration.performanceActivityID ?? ""
        }
        .task { await analytics.prepareHeartRateProfile(archive: archive, authorize: true) }
    }
    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        editing = false; saved = false; error = nil
        let text = maximum.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = useManualMaximum ? Double(text.replacingOccurrences(of: ",", with: ".")) : nil
        guard !useManualMaximum || value != nil else { error = "请输入有效的手动最大心率，或关闭手动覆盖。"; return }
        do {
            try await analytics.saveCalibration(maximum: value, source: useManualMaximum ? source : "", performanceID: selectedPerformance.isEmpty ? nil : selectedPerformance)
            saved = true; analytics.start(archive: archive)
        } catch { self.error = error.localizedDescription }
    }
}

struct TrainingAnalysisMethodsView: View {
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    var body: some View {
        List {
            Section("当前数据覆盖") {
                LabeledContent("跑步摘要", value: "\(analytics.summaries.count) 次")
                LabeledContent("已整理过程数据", value: "\(analytics.validRecords.count) 次")
                LabeledContent("最大心率依据", value: analytics.calibration.reference(at: .now).estimated ? "年龄公式估算" : (analytics.calibration.validMaximum(at: .now) == nil ? "暂无适用年龄" : "手动参考"))
            }
            ForEach(Array(AnalysisMethod.sources.enumerated()), id: \.offset) { _, method in
                Section {
                    DisclosureGroup(method.0) {
                        Text(method.1).font(.subheadline)
                        Link("公开依据", destination: URL(string: method.2)!)
                    }
                }
            }
            Section {
                DisclosureGroup("公式与版本") {
                    Text("Edwards负荷 = Σ(有效分钟 × 最大心率百分比分区权重)。低于50%最大心率权重0；高于参考最大心率时本次不计算，保留矛盾提示，不把缺失填0。最大心率默认按Tanaka成人年龄回归208−0.7×年龄估算；可选手动覆盖。18–100岁为本App的应用范围，不代表公式对每个人准确。")
                    Text("Apple区间优先使用运动保存的区间与系统时长。缺失时，按当前Apple区间对有效运动心率重新分类，明确标注不代表历史设置；不同配置不混合。区间边界不用于反推最大心率，区间序号不用于Edwards权重。")
                    Text("短期/长期：yₜ = yₜ₋₁ + (1−exp(−1/N)) × (Lₜ−yₜ₋₁)，N为7/42。起点0预热126日；缺失时仅为已观测下限。负荷差为当日长期减短期。")
                    Text("效率 = 共同有效区间的平均速度(m/min) / 平均心率(bpm)。漂移 = (前半效率−后半效率) / 前半效率 × 100%，按等时分半。")
                    Text("成绩指数：v=d/t，C=−4.6+0.182253v+0.000104v²；F=0.8+0.1894393e^(−0.012778t)+0.2989558e^(−0.1932605t)；指数=C/F。d单位米，t单位分钟。")
                    Text(AnalysisMethod.version).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                DisclosureGroup("数据筛选与比较条件") {
                    Text(AnalysisMethod.eligibility)
                    Text("GPS地形筛选还要求有效精度元数据：垂直误差0–10米、水平误差0–30米；缺失或无效时不确认平路。心率或速度采样区间超过30秒时，不视为足够的过程分辨率。")
                    Text("有氧强度筛选为稳定片段内心率均不高于当前参考最大心率80%；年龄估计时同时标注估算，不能当成实测强度分区。成绩候选为5–42.3 km、≤4小时的完整户外记录，GPS与记录距离误差≤3%，暂停差≤0.5%或2秒。它不能自动证明全力程度。")
                    Text("效率趋势按5 bpm心率带、0.5 m/s速度带及同来源分组；跑姿按0.25 m/s速度带及来源分组。每组前后28天各至少3次，每次跑步等权取中位数。边界附近可能被分到相邻组，不作跨组推断。")
                }
            }
            Section("解释边界") {
                Text("不生成未经验证的恢复百分比、伤病风险或跑姿评分。训练结构是实际过程的描述，不把计划当作实际完成。天气、补给、路况及佩戴可能影响比较，无法由单一数值确定原因。")
                Text("统计与AI使用相同的计算结果。AI接收指标、覆盖、方法、限制和依据记录，不接收这些分析涉及的GPS坐标或设备标识。")
            }
        }.font(.subheadline).navigationTitle("计算依据").navigationBarTitleDisplayMode(.inline)
    }
}

struct AnalysisMetricRow: View {
    let title: String
    let value: AnalysisValue
    var metric: String? = nil
    var showMeaning = false
    var compact = false
    private var guide: AnalysisMetricGuide { AnalysisReading.guide(metric ?? value.method) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline)
                Spacer(minLength: 12)
                Text(value.value.map { analysisFormatted($0, unit: value.unit) } ?? "暂无结果")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            if compact {
                if !compactStatus.isEmpty {
                    Text(compactStatus).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                if showMeaning { Text(guide.meaning).font(.caption).foregroundStyle(.secondary) }
                Text(AnalysisReading.metric(value)).font(.caption).foregroundStyle(.secondary)
                if value.value == nil || !value.complete, let reason = value.reason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
                if showMeaning { Text(guide.caution).font(.caption).foregroundStyle(.secondary) }
                DisclosureGroup("数据说明") {
                    VStack(alignment: .leading, spacing: 8) {
                        if !showMeaning { Text(guide.meaning); Text(guide.caution) }
                        Text("有效数据覆盖 \(Int(min(1, max(0, value.coverage)) * 100))%" + (value.estimated == true ? " · 使用估算依据" : ""))
                        if value.complete, let reason = value.reason { Text(reason) }
                    }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }.font(.caption)
            }
        }
    }

    private var compactStatus: String {
        guard value.value != nil else { return "数据不足，暂时无法分析" }
        var parts: [String] = []
        if value.estimated == true { parts.append("估算值") }
        if !value.complete { parts.append("记录不完整，仅供参考") }
        if value.coverage.isFinite, value.coverage >= 0, value.coverage < 1 {
            parts.append("记录覆盖 \(Int(value.coverage * 100))%")
        }
        return parts.joined(separator: " · ")
    }
}
private struct AnalysisTrendRow: View {
    let title: String
    let trend: AnalysisTrend
    var showGuide = true
    private var guide: AnalysisMetricGuide { AnalysisReading.guide(trend.metric) }
    private var isRecovery: Bool { ["hrv_sdnn", "resting_heart_rate", "sleep_minutes"].contains(trend.metric) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showGuide { Text(guide.meaning).font(.caption).foregroundStyle(.secondary) }
            if let recent = trend.recent, let baseline = trend.baseline {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isRecovery ? "近7日" : "近28日").font(.caption).foregroundStyle(.secondary)
                        Text(analysisFormatted(recent, unit: trend.unit)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("此前28日").font(.caption).foregroundStyle(.secondary)
                        Text(analysisFormatted(baseline, unit: trend.unit)).font(.subheadline).monospacedDigit()
                    }
                }.accessibilityElement(children: .combine).accessibilityLabel(title)
            }
            Text(AnalysisReading.change(trend)).font(.subheadline)
            if trend.recent == nil || trend.baseline == nil, let reason = trend.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            if showGuide { Text(guide.caution).font(.caption).foregroundStyle(.secondary) }
            DisclosureGroup("比较依据") {
                VStack(alignment: .leading, spacing: 8) {
                    if !showGuide { Text(guide.meaning); Text(guide.caution) }
                    Text("近期 \(trend.recentCount) 个有效\(isRecovery ? "日" : "记录") · 此前 \(trend.baselineCount) 个")
                    if trend.recent != nil && trend.baseline != nil, let reason = trend.reason { Text(reason) }
                    Text("上升或下降只描述测量变化，不单独判定训练效果。")
                }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }.font(.caption)
        }
    }
}
// Keep measurement noise from filling the plot when the observed range is tiny.
private func analysisChartDomain(_ values: [Double], minimumSpan: Double) -> ClosedRange<Double> {
    let values = values.filter(\.isFinite)
    guard let lo = values.min(), let hi = values.max() else { return 0...max(1, minimumSpan) }
    let center = (lo + hi) / 2
    let span = max(hi - lo, minimumSpan, abs(center) * 0.1) * 1.2
    return max(0, center - span / 2)...(center + span / 2)
}
private func analysisFormatted(_ value: Double, unit: String) -> String {
    let decimals = unit == "m/beat" ? 3.0 : (unit == "m" ? 2 : 1)
    let displayed = abs(value) < 0.5 * pow(10, -decimals) ? 0 : value
    let label = ["m/beat": "米/次心跳", "min": "分钟", "steps/min": "步/分"][unit] ?? unit
    return String(format: unit == "m/beat" ? "%.3f %@" : (unit == "m" ? "%.2f %@" : "%.1f %@"), displayed, label)
}
private func analysisMessage(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 10) { Text(title).font(.headline); Text(text).font(.subheadline).foregroundStyle(.secondary) }.nativeCard()
}
private func analysisNumber(_ title: String, _ value: Double, unit: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Text(String(format: "%.1f", value)).font(.system(size: 28, weight: .semibold, design: .rounded))
        if !unit.isEmpty { Text(unit).font(.caption2).foregroundStyle(.secondary) }
    }
}
private func analysisMetricName(_ metric: String) -> String {
    switch metric {
    case "hrv_sdnn": "HRV · SDNN"
    case "resting_heart_rate": "静息心率"
    case "sleep_minutes": "累计入睡时长"
    default: ExportMetric(rawValue: metric)?.name ?? metric
    }
}
private func analysisTime(_ seconds: Double) -> String {
    let value = Int(max(0, seconds).rounded())
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
}
private func analysisPace(_ seconds: Double) -> String { analysisTime(seconds) + " /km" }

struct AIAnalysisEvidenceView: View {
    @EnvironmentObject private var archive: ArchiveStore
    let context: TrainingAnalysisContext
    var selectedIDs: Set<String> = []
    private var evidence: [AnalysisEvidence] { context.evidence.filter { selectedIDs.isEmpty || selectedIDs.contains($0.id) } }
    var body: some View {
        List {
            Section("生成时的本机分析快照") {
                Text(context.as_of.formatted(date: .abbreviated, time: .shortened))
                Text(context.version).font(.caption).foregroundStyle(.secondary)
                Text("此处保留当时发送的结果；之后修改校准或补齐采样不会改写这份计划依据。打开来源记录会显示当前记录。").font(.caption).foregroundStyle(.secondary)
                if let reference = context.heart_rate_reference {
                    Text(reference.bpm == nil ? "最大心率参考不可用" : (reference.estimated ? "最大心率采用年龄公式估算" : "最大心率采用手动参考")).font(.subheadline)
                    Text(reference.explanation).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(evidence) { item in
                Section(evidenceTitle(item.metric)) {
                    AnalysisMetricRow(title: "计算结果", value: item.value)
                    Text("方法：\(item.value.method)").font(.caption).foregroundStyle(.secondary)
                    Text(item.start.formatted(date: .abbreviated, time: .omitted) + " – " + item.end.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    if item.metric == "apple_heart_rate_zone_seconds", let zones = context.apple_heart_rate_zones?.first(where: { item.activity_ids.contains($0.activity_id) })?.zones {
                        AppleHeartRateZonesContent(zones: zones)
                    }
                    let runs = archive.activities.filter { item.activity_ids.contains($0.id) }
                    if runs.count > 4 {
                        DisclosureGroup("\(runs.count) 条来源记录") { evidenceLinks(runs) }
                    } else { evidenceLinks(runs) }
                }
            }
            Section("数据限制") {
                ForEach(context.limitations, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
            Section { NavigationLink("公开公式与数据规则") { TrainingAnalysisMethodsView() } }
        }.navigationTitle("本次分析依据").navigationBarTitleDisplayMode(.inline)
    }
    private func evidenceLinks(_ runs: [ArchiveActivity]) -> some View {
        ForEach(runs) { run in
            NavigationLink { ActivityDetailView(activity: run) } label: {
                Text(run.date.formatted(.dateTime.month().day()) + String(format: " · %.2f km", run.distanceKm)).font(.subheadline)
            }
        }
    }
    private func evidenceTitle(_ metric: String) -> String {
        switch metric {
        case "edwards_load": "心率负荷"
        case "efficiency", "speed_heart_efficiency": "速度 / 心率效率"
        case "drift": "前后半程漂移"
        case "speed_cv": "候选片段速度变异"
        case "short_long_load_balance": "短长期负荷差"
        case "apple_heart_rate_zone_seconds": "Apple区间已覆盖时间"
        default: analysisMetricName(metric)
        }
    }
}
