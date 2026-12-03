import Charts
import SwiftUI

struct RouteComparisonPickerView: View {
    let activity: ArchiveActivity
    let candidates: [ArchiveActivity]
    private var choices: [ArchiveActivity] {
        candidates.filter { $0.id != activity.id }.sorted { $0.date > $1.date }
    }
    private var comparisonTitle: String {
        let date = activity.date.formatted(.dateTime.month().day())
        let distance = String(format: "%.2f", activity.distanceKm)
        return "与 \(date) 的 \(distance) km 跑步比较"
    }
    var body: some View {
        List {
            Section {
                Text(comparisonTitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Section {
                ForEach(choices) { run in
                    NavigationLink { RouteRunComparisonView(activity: activity, comparison: run) } label: {
                        RouteComparisonCandidateRow(activity: run)
                    }
                }
            } header: {
                Text("选择一条同路线历史")
            } footer: { Text("只读取选中的两次过程数据；路线归组可返回上页通过“校正”调整。") }
        }.navigationTitle("选择对照记录").navigationBarTitleDisplayMode(.inline)
    }
}

private struct RouteComparisonCandidateRow: View {
    let activity: ArchiveActivity
    private var summary: String {
        let distance = String(format: "%.2f", activity.distanceKm)
        return "\(distance) km · \(activity.duration) · \(activity.pace) /km"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(activity.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
            Text(summary).font(.subheadline).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
}

struct RouteRunComparisonView: View {
    @EnvironmentObject private var store: ArchiveStore
    let activity: ArchiveActivity
    let comparison: ArchiveActivity
    @State private var first: RouteRunComparisonData?
    @State private var second: RouteRunComparisonData?
    @State private var loading = true
    @State private var errors: [String] = []
    @State private var metric: RouteComparisonMetric = .pace
    @State private var selectedKm: Double?
    @State private var showAllSplits = false
    @State private var loadGeneration = UUID()
    private var commonDistance: Double { min(first?.kilometers ?? 0, second?.kilometers ?? 0) }
    private var firstPoints: [RouteComparisonSample] { first?.samples(metric, through: commonDistance) ?? [] }
    private var secondPoints: [RouteComparisonSample] { second?.samples(metric, through: commonDistance) ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    summary(activity, label: "本次", color: RunTheme.accent)
                    summary(comparison, label: "对照", color: RunTheme.route)
                }.nativeCard()
                if loading { HStack { ProgressView(); Text("正在读取所选两次记录…").font(.subheadline) }.nativeCard() }
                Picker("对比指标", selection: $metric) {
                    ForEach(RouteComparisonMetric.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if !firstPoints.isEmpty && !secondPoints.isEmpty {
                    chartCard
                    splitCard
                } else if !loading {
                    ContentUnavailableView("暂不能比较\(metric.rawValue)过程", systemImage: "chart.xyaxis.line",
                        description: Text("两次都需要连续GPS和对应过程数据。缺失部分不补零，仍可对照上方摘要。"))
                    if let first, !first.status.isEmpty { Text("本次：" + first.status).font(.caption).foregroundStyle(.secondary) }
                    if let second, !second.status.isEmpty { Text("对照：" + second.status).font(.caption).foregroundStyle(.secondary) }
                }
                if !errors.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(errors, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        Button("重试读取过程") { Task { await load() } }.disabled(loading)
                    }.nativeCard()
                }
                DisclosureGroup("对齐方式与数据限制") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("从各自首个GPS点起累计距离对齐，每100米一段，仅显示共同距离；未按地图位置校正起点偏移。起点不同或绕圈方式不同会影响对应关系。")
                        Text("GPS中断或跳点时不生成过程对比。心率按时间加权，单段采样覆盖不足90%时留空；空白处不连线。")
                        if let first { Text("本次：" + first.status) }
                        if let second { Text("对照：" + second.status) }
                        if let first, !first.heartRateSource.isEmpty { Text("本次心率来源：" + first.heartRateSource) }
                        if let second, !second.heartRateSource.isEmpty { Text("对照心率来源：" + second.heartRateSource) }
                        Text("天气、路况、训练目的和设备来源均会影响表现，不据此单独判断体能进退。")
                    }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }.nativeCard()
            }.padding(16)
        }.background(RunTheme.page).navigationTitle("两次跑步对照").navigationBarTitleDisplayMode(.inline)
            .task(id: activity.id + "|" + comparison.id) { await load() }
            .onChange(of: metric) { _, _ in selectedKm = nil }
    }

    private func summary(_ run: ArchiveActivity, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(label, systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(color)
            Text(run.date.formatted(.dateTime.month().day())).font(.headline)
            Text(String(format: "%.2f km", run.distanceKm)).font(.title3.bold()).monospacedDigit()
            Text(run.duration).font(.subheadline).monospacedDigit()
            Text(run.pace + " /km").font(.caption).foregroundStyle(.secondary)
            Text(run.avgHeartRate.map { "\($0) bpm" } ?? "无平均心率").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("按距离对照\(metric.rawValue)").font(.headline)
            Text(String(format: "共同距离 %.2f km", commonDistance)).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(firstPoints) { point in
                    LineMark(x: .value("距离", point.kilometer), y: .value(metric.rawValue, point.value), series: .value("记录片段", "first-\(point.segment)"))
                        .foregroundStyle(RunTheme.accent).lineStyle(StrokeStyle(lineWidth: 2))
                }
                ForEach(secondPoints) { point in
                    LineMark(x: .value("距离", point.kilometer), y: .value(metric.rawValue, point.value), series: .value("记录片段", "second-\(point.segment)"))
                        .foregroundStyle(RunTheme.route).lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 2]))
                }
                if firstPoints.count == 1, let point = firstPoints.first {
                    PointMark(x: .value("距离", point.kilometer), y: .value(metric.rawValue, point.value)).foregroundStyle(RunTheme.accent)
                }
                if secondPoints.count == 1, let point = secondPoints.first {
                    PointMark(x: .value("距离", point.kilometer), y: .value(metric.rawValue, point.value)).foregroundStyle(RunTheme.route)
                }
                if let selectedKm {
                    RuleMark(x: .value("选中距离", selectedKm)).foregroundStyle(.secondary.opacity(0.4))
                }
            }
            .chartXScale(domain: 0...max(0.1, commonDistance))
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let value = value.as(Double.self) { Text(metric.format(value)) } }
                }
            }.chartXAxisLabel("km").chartXSelection(value: $selectedKm).frame(height: 210)
            if let selectedKm {
                Text(String(format: "%.2f km", selectedKm)).font(.caption.bold())
                HStack {
                    Text("本次 " + selectedValue(firstPoints, at: selectedKm)).foregroundStyle(RunTheme.accent)
                    Spacer()
                    Text("对照 " + selectedValue(secondPoints, at: selectedKm)).foregroundStyle(RunTheme.route)
                }.font(.subheadline).monospacedDigit()
            }
            Text("橙色实线为本次，蓝绿色虚线为对照；拖动查看对应距离。").font(.caption).foregroundStyle(.secondary)
            if metric == .pace, first?.activeTiming != second?.activeTiming {
                Text("两次暂停计时口径不同，其中一次配速包含暂停，请结合时长解释。").font(.caption).foregroundStyle(.secondary)
            }
        }.nativeCard()
    }

    private func selectedValue(_ points: [RouteComparisonSample], at km: Double) -> String {
        guard let point = points.first(where: { $0.startKm <= km && km <= $0.endKm }) else { return "—" }
        return metric.format(point.value) + " " + metric.unit
    }

    private var splitCard: some View {
        let a = first?.splits ?? [], b = second?.splits ?? []
        let indices = Array(Set(a.filter(\.isFull).map(\.index)).union(b.filter(\.isFull).map(\.index))).sorted()
        return VStack(alignment: .leading, spacing: 12) {
            Text("公里分段").font(.headline)
            HStack {
                Text(metric == .pace ? "配速 /km" : "心率 bpm").foregroundStyle(.secondary)
                Spacer()
                Text("本次").foregroundStyle(RunTheme.accent).frame(width: 72, alignment: .trailing)
                Text("对照").foregroundStyle(RunTheme.route).frame(width: 72, alignment: .trailing)
            }.font(.caption)
            ForEach(Array(indices.prefix(showAllSplits ? indices.count : 6)), id: \.self) { index in
                HStack {
                    Text("\(index) km")
                    Spacer()
                    Text(splitValue(a.first { $0.index == index && $0.isFull })).frame(width: 72, alignment: .trailing)
                    Text(splitValue(b.first { $0.index == index && $0.isFull })).frame(width: 72, alignment: .trailing)
                }.font(.subheadline).monospacedDigit()
            }
            if indices.count > 6 { Button(showAllSplits ? "收起" : "查看全部 \(indices.count) 个完整公里") { showAllSplits.toggle() }.font(.subheadline) }
            if let remainder = a.last, !remainder.isFull {
                Text(String(format: "本次末段 %.2f km：", remainder.kilometers) + splitValue(remainder) + " " + metric.unit).font(.caption).foregroundStyle(.secondary)
            }
            if let remainder = b.last, !remainder.isFull {
                Text(String(format: "对照末段 %.2f km：", remainder.kilometers) + splitValue(remainder) + " " + metric.unit).font(.caption).foregroundStyle(.secondary)
            }
            Text("末段距离可能不同，单独列出；缺失或未跑到的公里显示“—”。").font(.caption2).foregroundStyle(.secondary)
        }.nativeCard()
    }

    private func splitValue(_ split: RouteComparisonKilometer?) -> String {
        split?.value(metric).map(metric.format) ?? "—"
    }

    @MainActor private func load() async {
        let generation = UUID()
        loadGeneration = generation
        loading = true; errors = []; first = nil; second = nil; selectedKm = nil
        defer { if loadGeneration == generation { loading = false } }
        for (index, run) in [activity, comparison].enumerated() {
            guard !Task.isCancelled else { return }
            do {
                let workout = try await store.exportWorkout(id: run.id)
                let data = await Task.detached(priority: .userInitiated) { RouteRunComparisonData(workout: workout) }.value
                try Task.checkCancellation()
                guard loadGeneration == generation else { return }
                if index == 0 { first = data } else { second = data }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, loadGeneration == generation else { return }
                errors.append((index == 0 ? "本次" : "对照") + "的过程数据暂时不可读取，仍保留摘要。")
            }
        }
    }
}
