import SwiftUI

struct RunTrainingAnalysisView: View {
    let activity: ArchiveActivity
    var body: some View { ActivityDetailView(activity: activity, initialSection: .analysis) }
}

struct ActivityTrainingPanel: View {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var analytics: TrainingAnalysisStore
    let activity: ArchiveActivity
    var metrics: WorkoutMetricPresentation?
    @State private var loading = false
    @State private var error: String?
    private var record: RunTrainingAnalysis? { analytics.record(id: activity.id) }
    private var summaryFormMetrics: [ExportMetric] {
        [ExportMetric.stride, .contact, .oscillation].filter { metric in
            metrics?.averages[metric] != nil && !(record?.form.contains { $0.metric == metric.rawValue } ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if loading { HStack { ProgressView(); Text("正在加载分析…") }.font(.subheadline).nativeCard() }
            if let record {
                SessionLoadComparisonView(record: record, history: analytics.validRecords).nativeCard()
                if let zones = record.appleHeartRateZones {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("心率分布").font(.headline)
                        AppleHeartRateZonesContent(zones: zones)
                    }.nativeCard()
                }
                if !summaryFormMetrics.isEmpty || !record.form.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 14) {
                            if !record.form.isEmpty {
                                ForEach(record.form) { form in
                                    AnalysisMetricRow(title: analysisMetricName(form.metric), value: form.value,
                                                      metric: form.metric, compact: true)
                                }
                            }
                            if !summaryFormMetrics.isEmpty {
                                Text("健康记录平均值").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(summaryFormMetrics, id: \.self) { metric in
                                if let value = metrics?.averages[metric] {
                                    LabeledContent(metric.name, value: String(format: metric == .stride ? "%.2f %@" : "%.1f %@", value, metric.unit))
                                }
                            }
                        }.padding(.top, 12)
                    } label: {
                        Text("跑姿与功率").font(.headline).foregroundStyle(.primary)
                    }.tint(.secondary).nativeCard()
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("重试") { Task { await load(force: true) } }
            }
        }
        .task(id: analytics.calibration.key + ":" + TrainingAnalysisMath.signature(activity)) { await load() }
    }

    private func load(force: Bool = false) async {
        loading = force || record == nil; error = nil
        defer { loading = false; analytics.flush() }
        analytics.updateSummaries(archive.activities)
        await analytics.prepareHeartRateProfile(archive: archive, authorize: true)
        do { _ = try await analytics.analyze(activity: activity, archive: archive, force: force) }
        catch is CancellationError {} catch { self.error = "部分运动数据暂时无法读取，请重试。" }
    }
}

private struct SessionLoadComparisonView: View {
    let record: RunTrainingAnalysis
    let history: [RunTrainingAnalysis]

    var body: some View {
        let comparison = SessionLoadComparison(run: record, history: history)
        VStack(alignment: .leading, spacing: 14) {
            Text("训练负荷").font(.headline)
            Text(comparison.headline).font(.title3.bold())
            if let current = comparison.currentLoad {
                loadRow("本次", value: current, fraction: comparison.currentFraction, color: .orange)
                if let typical = comparison.typicalLoad {
                    loadRow("近期典型", value: typical, fraction: comparison.typicalFraction, color: .secondary)
                }
            }
            Text(context(comparison)).font(.caption).foregroundStyle(.secondary)
            if comparison.currentLoad != nil {
                Text(comparison.estimated ? "心率上限采用年龄估算 · 负荷不代表恢复程度" : "负荷不代表恢复程度")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if record.efficiency.usable || record.drift.usable {
                Divider()
                DisclosureGroup {
                    VStack(spacing: 12) {
                        if record.efficiency.usable { AnalysisMetricRow(title: "稳态效率", value: record.efficiency, compact: true) }
                        if record.drift.usable { AnalysisMetricRow(title: "稳态片段前后变化", value: record.drift, compact: true) }
                    }.padding(.top, 12)
                } label: {
                    Text("稳态片段表现").font(.subheadline).foregroundStyle(.primary)
                }.tint(.secondary)
            }
        }
    }

    private func context(_ comparison: SessionLoadComparison) -> String {
        guard comparison.currentLoad != nil else { return "数据不足，暂时无法计算。" }
        if comparison.sampleCount < 6 { return "近 42 天需至少 6 次有效记录，才能查看对比。" }
        guard comparison.ratio != nil else { return "暂时无法对比近期记录。" }
        return "参考近 42 天的 \(comparison.sampleCount) 次跑步"
    }

    private func loadRow(_ title: String, value: Double, fraction: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline)
                Spacer()
                Text(value.formatted(.number.precision(.fractionLength(0...1))))
                    .font(.title3.weight(.semibold)).monospacedDigit()
                Text("AU").font(.caption).foregroundStyle(.secondary)
            }
            if let fraction {
                GeometryReader { geometry in
                    Capsule().fill(Color.secondary.opacity(0.1))
                    Capsule().fill(color).frame(width: geometry.size.width * fraction)
                }.frame(height: 7).accessibilityHidden(true)
            }
        }.accessibilityElement(children: .combine)
    }
}

struct AppleHeartRateZonesContent: View {
    let zones: AnalysisAppleHeartRateZones
    var compact = false
    private var distribution: HeartRateZoneDistribution {
        HeartRateZoneDistribution(seconds: zones.zones.map(\.seconds), coverage: zones.coverage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if (distribution.knownSeconds ?? 0) > 0 {
                Text(dominantZoneSummary).font(.subheadline)
                if zones.scope == "current_preference_reclassified" {
                    Text("按当前心率区间统计").font(.caption).foregroundStyle(.secondary)
                }
                if compact {
                    DisclosureGroup("查看区间分布") { zoneRows.padding(.top, 10) }.font(.caption)
                } else { zoneRows }
                coverageSummary
            } else {
                Text("暂无心率区间记录").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var zoneRows: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(zones.zones.enumerated()), id: \.offset) { order, zone in
                let seconds = distribution.seconds[order]
                let fraction = distribution.fraction(at: order)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("区间 \(order + 1)").font(.caption.weight(.semibold))
                        Text(bounds(zone)).font(.caption2).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(seconds.map(analysisTime) ?? "未记录")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                    HStack(spacing: 12) {
                        GeometryReader { geometry in
                            Capsule().fill(Color.secondary.opacity(0.1))
                            Capsule().fill(zoneColor(order))
                                .frame(width: geometry.size.width * (fraction ?? 0))
                        }.frame(height: 7).accessibilityHidden(true)
                        Text(fraction.map { String(format: "%.1f%%", $0 * 100) } ?? "—")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 48, alignment: .trailing)
                    }
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private var dominantZoneSummary: String {
        guard let most = distribution.seconds.enumerated().compactMap({ index, seconds -> (Int, Double)? in
            guard let seconds, seconds > 0 else { return nil }
            return (index + 1, seconds)
        }).max(by: { $0.1 < $1.1 }) else {
            return "暂无可用的区间时长"
        }
        return "区间 \(most.0) 停留最久 · \(analysisTime(most.1))"
    }

    private var coverageSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let total = distribution.knownSeconds, total > 0 {
                if let coverage = distribution.coverage {
                    if coverage < 1 {
                        Text("记录 \(analysisTime(total)) · 覆盖\(coverageBasis) \(String(format: "%.1f%%", coverage * 100))")
                        Text("占比按已记录的时间计算。")
                    } else {
                        Text("记录 \(analysisTime(total))")
                    }
                } else {
                    Text("记录 \(analysisTime(total)) · 记录完整度未知")
                    Text("占比按已记录的时间计算。")
                }
                if distribution.hasMissingDurations { Text("部分区间时长缺失。") }
            } else {
                Text("暂无可显示的心率分布。")
            }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var coverageBasis: String {
        switch zones.scope {
        case "recorded_workout": "全程"
        case "current_preference_reclassified": "运动时间"
        default: "参考时间"
        }
    }
    private func zoneColor(_ index: Int) -> Color {
        let colors: [Color] = [.blue, .teal, .green, .orange, .red]
        return colors[min(index, colors.count - 1)]
    }
    private func bounds(_ zone: AnalysisAppleHeartRateZone) -> String {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
        let reclassified = zones.scope == "current_preference_reclassified"
        if let lower = zone.lowerBPM, let upper = zone.upperBPM { return number(lower) + (reclassified ? "–<" : "–") + number(upper) + " bpm" }
        if let upper = zone.upperBPM { return reclassified ? "<" + number(upper) + " bpm" : number(upper) + " bpm以下" }
        if let lower = zone.lowerBPM { return reclassified ? "≥" + number(lower) + " bpm" : number(lower) + " bpm以上" }
        return "全部心率"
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
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2 else { return "—" }
    let value = Int(seconds.rounded())
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
}
