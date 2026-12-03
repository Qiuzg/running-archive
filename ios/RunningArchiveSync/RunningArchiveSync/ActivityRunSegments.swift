import SwiftUI

struct ActivityRunSegments: View {
    let activityID: String
    let metrics: WorkoutMetricPresentation?
    var isLoading = false
    var onRetry: (() -> Void)? = nil
    var selectedIndex: Int? = nil
    var onSelect: ((ActivityKilometerInterval) -> Void)? = nil
    @State private var expanded = false
    @State private var showingDeviceSegments = false
    private var splits: [AnalysisSplit] { metrics?.kilometerSplits?.rows ?? [] }
    private var intervals: [WorkoutIntervalPayload] { metrics?.deviceIntervals ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("每公里").font(.headline)
                if metrics?.kilometerSplits?.source == .gps || metrics?.kilometerSplits?.source == .runningSpeed || metrics?.kilometerSplits?.source == .distanceSamples {
                    Text("估算").font(.caption).foregroundStyle(.secondary)
                } else if metrics?.kilometerSplits?.source == .nativeLaps {
                    Text("设备记录").font(.caption).foregroundStyle(.secondary)
                }
                if splits.contains(where: { $0.activeSeconds == nil }) {
                    Text("配速含暂停").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !splits.isEmpty { Text("\(splits.count) 段").font(.caption).foregroundStyle(.secondary) }
            }
            if isLoading && splits.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text("正在加载分段…") }
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if splits.isEmpty {
                Text(metrics?.kilometerSplits?.unavailableReason ?? "暂时没有可用的公里分段。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let onRetry { Button("重新读取", action: onRetry).font(.subheadline).frame(minHeight: 44) }
            } else {
                kilometerRows
                if metrics?.kilometerSplits?.isPartial == true {
                    Text("仅显示路线中断前可还原的完整公里。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if splits.count > 6 {
                    Button(expanded ? "收起" : "查看全部 \(splits.count) 段") { expanded.toggle() }
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
            if !intervals.isEmpty {
                Divider()
                DisclosureGroup("设备分段", isExpanded: $showingDeviceSegments) {
                    deviceRows.padding(.top, 12)
                }.font(.subheadline).tint(.secondary)
            }
        }
        .onChange(of: activityID) { _, _ in expanded = false; showingDeviceSegments = false }
    }

    private var kilometerRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("公里")
                Spacer()
                Text("配速 /km").frame(width: 80, alignment: .trailing)
                Text("心率 bpm").frame(width: 68, alignment: .trailing)
            }.font(.caption2).foregroundStyle(.secondary)
            ForEach(Array(splits.prefix(expanded ? splits.count : 6))) { split in
                let interval = metrics?.kilometerSplits?.intervals?.first { $0.index == split.index && $0.range != nil }
                Button {
                    if let interval { onSelect?(interval) }
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 5) {
                            Text(split.kilometers >= 0.999 ? "\(split.index)" : String(format: "末段 %.2f km", split.kilometers))
                            if interval != nil, onSelect != nil {
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(split.kilometers > 0 ? segmentTime((split.activeSeconds ?? split.elapsedSeconds) / split.kilometers) : "—")
                            .frame(width: 80, alignment: .trailing)
                        Text(split.heartRate.map { String(format: "%.0f", $0) } ?? "—")
                            .frame(width: 68, alignment: .trailing)
                    }.font(.subheadline).monospacedDigit().frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .background(selectedIndex == split.index ? RunTheme.accent.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).disabled(interval == nil || onSelect == nil)
                    .accessibilityAddTraits(selectedIndex == split.index ? .isSelected : [])
                    .accessibilityHint(interval != nil && onSelect != nil ? "查看这一公里的过程曲线" : "")
                    .accessibilityIdentifier("activity.kilometer.\(split.index)")
            }
        }
    }

    private var deviceRows: some View {
        let presentation = ActivityDeviceSegments(intervals)
        return VStack(alignment: .leading, spacing: 18) {
            if presentation.hasOverlappingRanges {
                Text("部分分段时间重叠").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(presentation.groups) { group in
                ActivityDeviceSegmentGroup(group: group, showsHeading: presentation.groups.count > 1)
                    .id(activityID + ":" + String(group.kind.rawValue))
            }
        }
    }
}

private struct ActivityDeviceSegmentGroup: View {
    let group: ActivityDeviceSegments.Group
    let showsHeading: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsHeading {
                Text(group.kind.title).font(.subheadline.weight(.semibold))
            }
            ForEach(Array(group.rows.prefix(expanded ? group.rows.count : 6))) { row in
                if row.number > 1 { Divider() }
                if row.hasDetails {
                    DisclosureGroup {
                        details(row.interval).padding(.top, 8)
                    } label: { label(row) }.tint(.primary)
                } else {
                    label(row)
                }
            }
            if group.rows.count > 6 {
                Button(expanded ? "收起" : "查看全部 \(group.rows.count) 条" + (showsHeading ? group.kind.title : "")) {
                    expanded.toggle()
                }.font(.subheadline).frame(minHeight: 44)
            }
        }
    }

    private func label(_ row: ActivityDeviceSegments.Row) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).font(.subheadline.weight(.medium))
                Text(segmentTime(row.interval.startElapsedSeconds)
                    + (row.isMarker ? " · 标记" : "–" + segmentTime(row.interval.endElapsedSeconds)))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 4)
            if !row.isMarker {
                VStack(alignment: .trailing, spacing: 5) {
                    Text(segmentTime(row.interval.durationSeconds)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text(row.kind == .activity ? "运动用时" : "时长").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.accessibilityElement(children: .combine)
    }

    private func details(_ interval: WorkoutIntervalPayload) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let distance = interval.distanceKm { LabeledContent("距离", value: String(format: "%.2f km", distance)) }
            if let pace = interval.paceSecondsPerKm { LabeledContent("平均配速", value: segmentTime(pace) + " /km") }
            if let heart = interval.avgHeartRate { LabeledContent("平均心率", value: "\(heart) bpm") }
            if let heart = interval.maxHeartRate { LabeledContent("最高心率", value: "\(heart) bpm") }
            if let cadence = interval.avgCadence { LabeledContent("平均步频", value: String(format: "%.0f 步/分", cadence)) }
            if let power = interval.avgPower { LabeledContent("平均功率", value: String(format: "%.0f W", power)) }
        }.font(.caption)
    }
}

private func segmentTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2 else { return "—" }
    let value = Int(seconds.rounded())
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
}
