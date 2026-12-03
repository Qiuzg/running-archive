import SwiftUI

struct YearTrainingCalendarView: View {
    let year: Int
    let activities: [ArchiveActivity]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var metric: YearHeatmapMetric = .distance

    private var model: TrainingYearHeatmap {
        TrainingYearHeatmap(year: year, records: activities.map { YearHeatmapRecord(id: $0.id, date: $0.date, kilometers: $0.distanceKm) })
    }

    var body: some View {
        let data = model
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(format: "%.1f km", data.kilometers)).font(.largeTitle.bold()).monospacedDigit()
                    Text("\(data.count) 次跑步 · \(data.activeDays) 个活跃日").foregroundStyle(.secondary)
                }
                Picker("日历着色指标", selection: $metric) {
                    ForEach(YearHeatmapMetric.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                HStack(spacing: 5) {
                    Text("少")
                    ForEach(0...4, id: \.self) { level in RoundedRectangle(cornerRadius: 3).fill(heatmapColor(level)).frame(width: 14, height: 14) }
                    Text("多")
                    Spacer()
                    Text("点月份查看每天的记录")
                }.font(.caption2).foregroundStyle(.secondary).accessibilityElement(children: .combine)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 14) {
                    ForEach(data.months) { month in
                        NavigationLink {
                            YearHeatmapMonthView(data: data, month: month, activities: activities, metric: metric)
                        } label: {
                            monthThumbnail(month, data: data)
                        }.buttonStyle(.plain)
                        .accessibilityLabel("\(month.number)月，\(month.count)次跑步，\(String(format: "%.1f", month.kilometers))公里，查看每天记录")
                    }
                }
                Text("按跑步开始日归入当地日期；只统计已纳入跑量统计的记录。颜色深浅仅表示跑量或次数，不判断训练质量。").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }.background(RunTheme.page).navigationTitle("\(String(year)) 年跑步日历").navigationBarTitleDisplayMode(.inline)
    }

    private func monthThumbnail(_ month: YearHeatmapMonth, data: TrainingYearHeatmap) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(month.number)月").font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
                ForEach(0..<42, id: \.self) { position in
                    let index = position - month.leadingDays
                    if month.days.indices.contains(index) {
                        RoundedRectangle(cornerRadius: 3).fill(heatmapColor(data.level(for: month.days[index], metric: metric))).aspectRatio(1, contentMode: .fit)
                    } else { Color.clear.aspectRatio(1, contentMode: .fit) }
                }
            }.accessibilityHidden(true)
            Text(metric == .distance ? String(format: "%.1f km", month.kilometers) : "\(month.count) 次")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }.padding(14).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct YearHeatmapMonthView: View {
    let data: TrainingYearHeatmap
    let month: YearHeatmapMonth
    let activities: [ArchiveActivity]
    let metric: YearHeatmapMetric
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selected: Date?
    private var selectedDay: YearHeatmapDay? { month.days.first { $0.date == selected } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(String(format: "%.1f km · %d 次 · %d 个活跃日", month.kilometers, month.count, month.activeDays)).font(.headline)
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 0) {
                        ForEach(month.days) { day in
                            Button { selected = day.date } label: {
                                HStack {
                                    Text(day.date.formatted(.dateTime.day().weekday()))
                                    Spacer()
                                    Text(day.count == 0 ? "无记录" : "\(day.count) 次")
                                    Image(systemName: selected == day.date ? "checkmark.circle.fill" : "circle")
                                }.padding(.vertical, 12)
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        ForEach(0..<(month.leadingDays + month.days.count), id: \.self) { position in
                            let index = position - month.leadingDays
                            if month.days.indices.contains(index) {
                                dayButton(month.days[index])
                            } else { Color.clear.frame(height: 46) }
                        }
                    }
                }
                Divider()
                if let day = selectedDay {
                    Text(day.date.formatted(.dateTime.month().day().weekday())).font(.title3.bold())
                    if day.count == 0 {
                        ContentUnavailableView("当天暂无跑步记录", systemImage: "calendar", description: Text("仅展示已读取且纳入统计的跑步；没有记录不等于计划休息。"))
                    } else {
                        ForEach(activities.filter { day.activityIDs.contains($0.id) }.sorted { $0.date < $1.date }) { activity in
                            NavigationLink { ActivityDetailView(activity: activity) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(activity.date.formatted(.dateTime.hour().minute())).foregroundStyle(.secondary)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption)
                                    }
                                    Text(String(format: "%.2f km", activity.distanceKm)).font(.title3.bold())
                                    Text("\(activity.duration) · \(activity.pace) /km").font(.subheadline).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).nativeCard()
                            }.buttonStyle(.plain)
                        }
                    }
                } else { Text("选择日期查看当天跑步").foregroundStyle(.secondary) }
            }.padding(16)
        }.background(RunTheme.page).navigationTitle("\(String(data.year))年\(month.number)月").navigationBarTitleDisplayMode(.inline)
            .onAppear { if selected == nil { selected = month.days.last(where: { $0.count > 0 })?.date ?? month.days.first?.date } }
    }

    private func dayButton(_ day: YearHeatmapDay) -> some View {
        Button { selected = day.date } label: {
            VStack(spacing: 3) {
                Text("\(data.calendar.component(.day, from: day.date))").font(.subheadline.weight(.medium))
                Text(day.count == 0 ? "" : metric == .distance ? String(format: "%.1f", day.kilometers) : "\(day.count)次").font(.system(size: 9)).monospacedDigit()
            }.frame(maxWidth: .infinity, minHeight: 46)
                .foregroundStyle(.primary)
                .background(heatmapColor(data.level(for: day, metric: metric)), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected == day.date ? RunTheme.accent : .clear, lineWidth: 2))
        }.buttonStyle(.plain)
        .accessibilityLabel(day.date.formatted(.dateTime.month().day().weekday()) + "，\(day.count)次，\(String(format: "%.1f", day.kilometers))公里")
        .accessibilityAddTraits(selected == day.date ? .isSelected : [])
    }
}

private func heatmapColor(_ level: Int) -> Color {
    level == 0 ? Color.secondary.opacity(0.08) : RunTheme.route.opacity([0.0, 0.15, 0.3, 0.5, 0.72][min(4, max(0, level))])
}
