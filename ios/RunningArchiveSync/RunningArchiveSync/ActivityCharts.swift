import SwiftUI
import Charts

enum ActivityChartInteraction {
    static func plotX(at location: CGPoint, in frame: CGRect) -> CGFloat? {
        guard !frame.isInfinite, !frame.isNull, location.x.isFinite, location.y.isFinite, frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite, frame.width > 0, frame.height > 0,
              location.x >= frame.minX, location.x <= frame.maxX,
              location.y >= frame.minY, location.y <= frame.maxY else { return nil }
        return location.x - frame.minX
    }

    static func applyingGestureTime(_ seconds: Double?, in visibleRange: ClosedRange<Double>,
                                    to current: ActivityChartSelection) -> ActivityChartSelection {
        guard let seconds, seconds.isFinite, seconds >= 0, visibleRange.contains(seconds) else { return current }
        var next = current
        next.selectTime(seconds)
        return next
    }
}

final class ActivityChartSelectionStore: ObservableObject {
    @Published private(set) var value = ActivityChartSelection()

    func select(_ interval: ActivityKilometerInterval) {
        value.selectInterval(index: interval.index, start: interval.startElapsedSeconds,
            end: interval.endElapsedSeconds, distanceKm: interval.distanceKm)
    }
    func selectTime(_ seconds: Double?) { value.selectTime(seconds) }
    func selectGestureTime(_ seconds: Double?, in visibleRange: ClosedRange<Double>) {
        // Native charts can clear their transient gesture binding independently.
        // Keep the shared point until the user clears it or selects another point.
        let next = ActivityChartInteraction.applyingGestureTime(seconds, in: visibleRange, to: value)
        if next != value { value = next }
    }
    func clearTime() { value.clearTime() }
    func clear() { value.clear() }
    func reconcile(_ intervals: [ActivityKilometerInterval]?) {
        guard let index = value.intervalIndex else { return }
        guard let interval = intervals?.first(where: { $0.index == index }),
              interval.range == value.interval, interval.distanceKm == value.intervalDistanceKm else { clear(); return }
    }
}

struct ChartPoint: Identifiable {
    var id: Int
    var seconds: Double
    var value: Double
    var segment = 0
}

enum ActivityMetric: String, CaseIterable, Identifiable {
    case pace = "配速", heart = "心率", power = "功率", cadence = "步频", elevation = "海拔"
    var id: Self { self }
    var unit: String {
        switch self { case .pace: "/km"; case .heart: "bpm"; case .elevation: "m"; case .power: "W"; case .cadence: "步/分" }
    }
    func color(in scheme: ColorScheme) -> Color {
        // Three quiet color families distinguish the curves while readings
        // and titles retain the page's neutral foreground colors.
        let dark = scheme == .dark
        switch self {
        case .pace:
            return dark ? Color(red: 132 / 255.0, green: 179 / 255.0, blue: 212 / 255.0)
                : Color(red: 69 / 255.0, green: 116 / 255.0, blue: 158 / 255.0)
        case .heart:
            return dark ? Color(red: 210 / 255.0, green: 147 / 255.0, blue: 152 / 255.0)
                : Color(red: 174 / 255.0, green: 104 / 255.0, blue: 111 / 255.0)
        case .power:
            return dark ? Color(red: 134 / 255.0, green: 184 / 255.0, blue: 170 / 255.0)
                : Color(red: 75 / 255.0, green: 135 / 255.0, blue: 124 / 255.0)
        case .cadence:
            return dark ? Color(red: 155 / 255.0, green: 170 / 255.0, blue: 198 / 255.0)
                : Color(red: 103 / 255.0, green: 126 / 255.0, blue: 156 / 255.0)
        case .elevation:
            return dark ? Color(red: 161 / 255.0, green: 186 / 255.0, blue: 164 / 255.0)
                : Color(red: 102 / 255.0, green: 136 / 255.0, blue: 117 / 255.0)
        }
    }
    func formatted(_ value: Double) -> String {
        if self == .pace {
            let seconds = max(0, Int((value * 60).rounded()))
            return String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
        return String(format: "%.0f", value)
    }
    func ordinate(_ value: Double) -> Double { self == .pace ? -value : value }
}

/// The original chart projection: statistics precede display-only downsampling.
/// Preprocessing stays in initialization; shared selection never rebuilds these datasets.
struct ActivityTrendData {
    var points: [ChartPoint]
    var mean: Double
    var minimum: Double
    var maximum: Double
    var timeRange: ClosedRange<Double>
    var valueRange: ClosedRange<Double>

    init(_ raw: [ChartPoint], metric: ActivityMetric) {
        let ordered = raw.filter { $0.seconds.isFinite && $0.value.isFinite }.sorted { $0.seconds < $1.seconds }
        mean = ordered.reduce(0) { $0 + $1.value } / Double(max(ordered.count, 1))
        minimum = ordered.map(\.value).min() ?? 0
        maximum = ordered.map(\.value).max() ?? 1
        timeRange = 0...max(1, ordered.last?.seconds ?? 1)
        let span = max(maximum - minimum, max(abs(maximum), 1) * 0.04)
        let low = minimum - span * 0.12
        let high = maximum + span * 0.12
        valueRange = metric == .pace ? (-high)...(-low) : low...high
        let gaps = zip(ordered, ordered.dropFirst()).map { $1.seconds - $0.seconds }.filter { $0 > 0 }.sorted()
        let limit = max(30, (gaps.isEmpty ? 10 : gaps[gaps.count / 2]) * 4)
        var segment = 0
        var segmented: [ChartPoint] = []
        for (index, var point) in ordered.enumerated() {
            if index > 0 && point.seconds - ordered[index - 1].seconds > limit { segment += 1 }
            point.segment = segment
            segmented.append(point)
        }
        if segmented.count > 400 {
            points = ActivityChartSampling.indices(values: segmented.map(\.value), segments: segmented.map(\.segment))
                .map { segmented[$0] }
        } else { points = segmented }
    }
}

struct ActivityChartSnapshot {
    let dataSets: [ActivityMetric: ActivityTrendData]
    let displayTimeRange: ClosedRange<Double>
}

/// Preprocess once when detail data arrives, not on every tab switch or body update.
enum ActivityChartBuilder {
    static func make(series: ArchiveTimeSeries?, auxiliary: WorkoutMetricPresentation?,
                     activity: ArchiveActivity?) -> ActivityChartSnapshot {
        var result: [ActivityMetric: ActivityTrendData] = [:]
        for metric in ActivityMetric.allCases {
            let points: [ChartPoint]
            if metric == .power || metric == .cadence {
                points = (auxiliary?.series[metric == .power ? .power : .steps] ?? []).enumerated().map {
                    ChartPoint(id: $0.offset, seconds: $0.element.seconds, value: $0.element.value)
                }
            } else {
                points = series.map { chartPoints(for: metric, series: $0) } ?? []
            }
            if points.count > 1 { result[metric] = ActivityTrendData(points, metric: metric) }
        }
        let displayTimeRange = ActivityChartTimeline.displayRange(
            seriesElapsed: series?.elapsed ?? [],
            dataEnds: result.values.map { $0.timeRange.upperBound },
            workoutElapsed: activity.flatMap { $0.workoutEndDate?.timeIntervalSince($0.date) },
            presentationElapsed: auxiliary?.elapsedSeconds
        )
        return ActivityChartSnapshot(dataSets: result, displayTimeRange: displayTimeRange)
    }

    private static func chartPoints(for metric: ActivityMetric, series: ArchiveTimeSeries) -> [ChartPoint] {
        switch metric {
        case .pace: return paired(series.pace, elapsed: series.elapsed).filter { (2...30).contains($0.value) }
        case .elevation: return paired(series.elevation.map(Optional.some), elapsed: series.elapsed)
        case .heart:
            guard series.heartRateElapsed != nil || series.heartRate.count == series.elapsed.count else { return [] }
            let times = series.heartRateElapsed ?? series.elapsed
            return paired(series.heartRate.map(Optional.some), elapsed: times).filter { $0.value > 0 }
        case .power, .cadence: return []
        }
    }

    private static func paired(_ values: [Double?], elapsed: [Double]) -> [ChartPoint] {
        values.enumerated().compactMap { index, value in
            guard let value, index < elapsed.count, value.isFinite, elapsed[index].isFinite else { return nil }
            return ChartPoint(id: index, seconds: elapsed[index], value: value)
        }
    }
}

struct ActivityCharts: View {
    @ObservedObject private var selection: ActivityChartSelectionStore
    private let snapshot: ActivityChartSnapshot?
    private let activity: ArchiveActivity?
    private let auxiliary: WorkoutMetricPresentation?
    private let isLoading: Bool

    init(snapshot: ActivityChartSnapshot?, auxiliary: WorkoutMetricPresentation? = nil, activity: ArchiveActivity? = nil,
         isLoading: Bool = false, selection: ActivityChartSelectionStore? = nil) {
        _selection = ObservedObject(wrappedValue: selection ?? ActivityChartSelectionStore())
        self.isLoading = isLoading
        self.activity = activity
        self.auxiliary = auxiliary
        self.snapshot = snapshot
    }

    private var dataSets: [ActivityMetric: ActivityTrendData] { snapshot?.dataSets ?? [:] }
    private var displayTimeRange: ClosedRange<Double> { snapshot?.displayTimeRange ?? 0...1 }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            selectionControls
            if isLoading && dataSets.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取过程数据…").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 12)
            } else {
                ForEach(ActivityMetric.allCases) { metric in
                    ActivityMetricChart(metric: metric, data: dataSets[metric], displayTimeRange: displayTimeRange,
                                        summary: summaryValue(metric), isLoading: isLoading, selection: selection)
                        .padding(.vertical, 12)
                    if metric != ActivityMetric.allCases.last { Divider() }
                }
            }
        }
        .accessibilityIdentifier("activity.stackedCharts")
    }

    @ViewBuilder private var selectionControls: some View {
        if let interval = selection.value.interval, let index = selection.value.intervalIndex {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text((selection.value.intervalDistanceKm ?? 1) >= 0.999 ? "第 \(index) 公里"
                        : String(format: "末段 %.2f km", selection.value.intervalDistanceKm ?? 0))
                        .font(.subheadline.weight(.semibold))
                    Text(elapsed(interval.lowerBound) + "–" + elapsed(interval.upperBound))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                Button("查看全程") { selection.clear() }.font(.subheadline).frame(minHeight: 44)
                    .accessibilityIdentifier("activity.clearKilometer")
            }.padding(.bottom, 6)
        }
        if let seconds = selection.value.selectedSeconds {
            HStack {
                Text("经过 " + elapsed(seconds)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 4)
                Button("清除选点") { selection.clearTime() }.font(.caption).frame(minHeight: 44)
                    .accessibilityIdentifier("activity.clearChartPoint")
            }
        }
    }

    private func elapsed(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.rounded()))
        return displayTimeRange.upperBound >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    private func summaryValue(_ metric: ActivityMetric) -> Double? {
        switch metric {
        case .pace:
            guard let activity, activity.distanceKm > 0, let seconds = MonthlyReport.seconds(activity.duration) else { return nil }
            return seconds / activity.distanceKm / 60
        case .heart: return activity?.avgHeartRate.map(Double.init)
        case .power: return activity?.avgPower ?? auxiliary?.averages[.power]
        case .cadence: return activity?.avgCadence ?? auxiliary?.averages[.steps]
        case .elevation: return nil
        }
    }

}

/// The shared cursor belongs to this chart subtree, so dragging never invalidates
/// the map or repeats the dataset preprocessing in the detail page.
private struct ActivityMetricChart: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let metric: ActivityMetric
    let data: ActivityTrendData?
    let displayTimeRange: ClosedRange<Double>
    let summary: Double?
    let isLoading: Bool
    @ObservedObject var selection: ActivityChartSelectionStore

    private var selectedSeconds: Double? { selection.value.selectedSeconds }
    private var visibleTimeRange: ClosedRange<Double> {
        ActivityChartTimeline.focusRange(interval: selection.value.interval, fullRange: displayTimeRange)
    }

    private var color: Color { metric.color(in: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let data {
                let selected = selectedSeconds.flatMap { seconds in
                    ActivityChartTimeline.selectionIndex(at: seconds, in: data.points,
                                                         time: { $0.seconds }, segment: { $0.segment })
                        .map { data.points[$0] }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        metricTitle
                        range(data, includesUnit: false)
                        Spacer(minLength: 4)
                        reading(data, selected: selected)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                metricTitle
                                range(data)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                metricTitle
                                range(data, wraps: true)
                            }
                        }
                        reading(data, selected: selected, wraps: true)
                    }
                }
                plot(data, selected: selected)
            } else {
                metricTitle
                Text(isLoading ? "正在读取\(metric.rawValue)数据…" : "暂无\(metric.rawValue)记录")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(metric.rawValue + "过程曲线")
    }

    private var metricTitle: some View {
        Text(metric.rawValue)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: true, vertical: true)
    }

    private func reading(_ data: ActivityTrendData, selected: ChartPoint?, wraps: Bool = false) -> some View {
        let value = selected?.value ?? summary ?? data.mean
        let full = selection.value.interval == nil ? "" : "全程"
        let prefix = selected == nil ? (summary == nil ? full + "曲线均值 " : full + "平均 ") : "所选 "
        return Text(selectedSeconds != nil && selected == nil ? "此时段暂无记录" : prefix + metric.formatted(value) + " " + metric.unit)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary).monospacedDigit()
            .fixedSize(horizontal: !wraps, vertical: true)
    }

    private func range(_ data: ActivityTrendData, includesUnit: Bool = true, wraps: Bool = false) -> some View {
        Text((selection.value.interval == nil ? "" : "全程 ") + metric.formatted(data.minimum) + "–" + metric.formatted(data.maximum) + (includesUnit ? " " + metric.unit : ""))
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            .fixedSize(horizontal: !wraps, vertical: true)
            .accessibilityLabel("全程\(metric == .pace ? "最快" : "最低") \(metric.formatted(data.minimum))，\(metric == .pace ? "最慢" : "最高") \(metric.formatted(data.maximum)) \(metric.unit)")
    }

    private func plot(_ data: ActivityTrendData, selected: ChartPoint?) -> some View {
        Chart {
            if let interval = selection.value.interval {
                RectangleMark(xStart: .value("公里开始", interval.lowerBound), xEnd: .value("公里结束", interval.upperBound),
                    yStart: .value("下限", data.valueRange.lowerBound), yEnd: .value("上限", data.valueRange.upperBound))
                    .foregroundStyle(color.opacity(0.12))
                    .accessibilityHidden(true)
            }
            ForEach(data.points) { point in
                LineMark(x: .value("经过时间", point.seconds), y: .value(metric.rawValue, metric.ordinate(point.value)), series: .value("连续采样区间", point.segment))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
            }
            if let selectionTime = selectedSeconds {
                RuleMark(x: .value("选中时间", selectionTime))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if let selected {
                PointMark(x: .value("经过时间", selected.seconds), y: .value(metric.rawValue, metric.ordinate(selected.value)))
                    .foregroundStyle(color).symbolSize(30)
            }
        }
        .chartXScale(domain: visibleTimeRange).chartYScale(domain: data.valueRange)
        .chartXSelection(value: Binding(get: { selection.value.selectedSeconds },
                                      set: { selection.selectGestureTime($0, in: visibleTimeRange) }))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .simultaneousGesture(SpatialTapGesture().onEnded { event in
                        guard let anchor = proxy.plotFrame,
                              let x = ActivityChartInteraction.plotX(at: event.location, in: geometry[anchor]),
                              let seconds = proxy.value(atX: x, as: Double.self) else { return }
                        selection.selectGestureTime(seconds, in: visibleTimeRange)
                    })
                    .accessibilityHidden(true)
            }
        }
        .chartPlotStyle { $0.clipped() }
        .chartXAxis {
            AxisMarks(values: ActivityChartTimeline.axisTicks(in: visibleTimeRange)) { value in
                AxisValueLabel {
                    if let seconds = value.as(Double.self) {
                        Text(elapsed(seconds, hours: displayTimeRange.upperBound >= 3600))
                            .font(.system(size: 10)).monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 100 : 78)
        .accessibilityLabel("\(metric.rawValue)随经过时间变化，单位\(metric.unit)")
        .accessibilityHint("轻点或左右拖动查看数值")
        .accessibilityIdentifier("activity.chart.\(metric.id)")
    }

    private func elapsed(_ seconds: Double, hours: Bool) -> String {
        let value = max(0, Int(seconds.rounded()))
        return hours ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}
