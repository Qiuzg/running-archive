import Charts
import SwiftUI

enum ArchiveShareScope: String, CaseIterable {
    case run = "单次", month = "月度", year = "年度"
}

struct ShareHubView: View {
    @EnvironmentObject private var navigation: ArchiveNavigationStore
    @EnvironmentObject private var archive: ArchiveStore
    var body: some View {
        Group {
            switch navigation.shareScope {
            case .run: ShareStudioView(initialActivity: navigation.shareActivity)
            case .month:
                MonthlyReviewView(month: Calendar.current.dateInterval(of: .month, for: archive.statisticsActivities.map(\.date).max() ?? .now)!.start)
            case .year: YearlyReviewView()
            }
        }
        .navigationDestination(for: ArchiveActivity.self) { ActivityDetailView(activity: $0) }
        .navigationDestination(for: ArchiveMonthRoute.self) { MonthlyReviewView(month: $0.month) }
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("分享范围", selection: $navigation.shareScope) {
                ForEach(ArchiveShareScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 10)
                .background(RunTheme.page)
        }
    }
}

struct YearlyReviewView: View {
    @EnvironmentObject private var store: ArchiveStore
    @State var year = Calendar.current.component(.year, from: .now)
    @State private var sharing = false
    private var report: YearlyReport { YearlyReport(year: year, activities: store.statisticsActivities) }
    private var years: [Int] { Array(Set(store.statisticsActivities.map { Calendar.current.component(.year, from: $0.date) })).sorted(by: >) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("年度统计").font(.title.bold())
                    Spacer()
                    Menu {
                        ForEach(years.isEmpty ? [year] : years, id: \.self) { value in Button(String(value)) { year = value } }
                    } label: { Label(String(year), systemImage: "calendar") }
                }
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(format: "%.1f km", report.distance)).font(.system(size: 38, weight: .bold)).foregroundStyle(RunTheme.route)
                    LabeledContent("跑步次数", value: "\(report.activities.count) 次")
                    LabeledContent("累计用时", value: report.durationText)
                    LabeledContent("平均配速", value: report.paceText + " /km")
                    LabeledContent("跑步天数", value: "\(report.activeDays) 天")
                    if let longest = report.longest {
                        NavigationLink(value: longest) {
                            LabeledContent("最长一次", value: String(format: "%.2f km", longest.distanceKm))
                        }
                    }
                    Text(report.cutoffText).font(.caption).foregroundStyle(.secondary)
                }.nativeCard()
                VStack(alignment: .leading, spacing: 12) {
                    Text("月跑量").font(.headline)
                    ForEach(report.months, id: \.key) { month in
                        NavigationLink(value: ArchiveMonthRoute(month: month.start)) {
                            HStack(spacing: 14) {
                                Text("\(month.monthNumber) 月").frame(width: 40, alignment: .leading).foregroundStyle(.primary)
                                GeometryReader { geometry in
                                    Capsule().fill(RunTheme.route.opacity(0.1))
                                    Capsule().fill(RunTheme.route).frame(width: geometry.size.width * month.distance / max(report.months.map(\.distance).max() ?? 1, 1))
                                }.frame(height: 8)
                                Text(String(format: "%.1f km", month.distance)).monospacedDigit()
                                    .frame(width: 85, alignment: .trailing).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            }.font(.subheadline).padding(.vertical, 8)
                        }.buttonStyle(.plain)
                    }
                }.nativeCard()
                Button { sharing = true } label: {
                    Label("分享 \(String(year)) 年跑步数据", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(report.activities.isEmpty)
            }.padding(16)
        }
        .background(RunTheme.page).navigationTitle("年度统计").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Button { sharing = true } label: { Image(systemName: "square.and.arrow.up") }.disabled(report.activities.isEmpty)
        } }
        .onAppear { if !years.contains(year) { year = years.first ?? year } }
        .sheet(isPresented: $sharing) { YearlyShareView(report: report) }
    }
}

struct YearlyPoster: View {
    let report: YearlyReport
    let dark: Bool
    var content = PeriodShareContent.standard
    private var theme: SharePosterTheme { SharePosterTheme(dark: dark) }
    private var ink: Color { theme.ink }
    private var paper: Color { theme.paper }
    private var accent: Color { theme.accent }
    private var peak: MonthlyReport? { report.months.filter { $0.distance > 0 }.max { $0.distance < $1.distance } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 14) {
                    Circle().fill(accent).frame(width: 9, height: 9)
                    Text("RUNNING ARCHIVE").font(.system(size: 17, weight: .semibold)).tracking(3.3)
                }
                Spacer()
                Text(String(report.year)).font(.system(size: 20, weight: .medium).monospacedDigit()).opacity(0.6)
            }.padding(.bottom, 51)
            if content.summary {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("这一年，跑过的四季").font(.system(size: 43, weight: .medium))
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(String(format: "%.1f", report.distance))
                            .font(.system(size: 120, weight: .medium, design: .rounded)).tracking(-4.5)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text("km").font(.system(size: 33)).foregroundStyle(accent)
                    }
                }
                Spacer(minLength: 24)
                VStack(alignment: .trailing, spacing: 12) {
                    Text("年度记录").font(.system(size: 20)).opacity(0.55)
                    Text("\(report.activities.count) 次跑步").font(.system(size: 31, weight: .medium))
                    Text("\(report.activeDays) 个跑步日").font(.system(size: 21)).opacity(0.6)
                }.padding(.top, 14)
            }.padding(.bottom, 42)
            } else {
                Text("\(String(report.year)) 年跑步手记").font(.system(size: 43, weight: .medium)).padding(.bottom, 42)
            }
            if content.trend {
            Rectangle().fill(theme.divider).frame(height: 1)
            HStack {
                Text("每月跑量").font(.system(size: 24, weight: .medium))
                Text("/ km").font(.system(size: 18)).opacity(0.5)
                Spacer()
                if let peak {
                    Circle().fill(accent).frame(width: 9, height: 9)
                    Text("\(peak.monthNumber) 月跑量最多").font(.system(size: 17)).opacity(0.6)
                }
            }.padding(.top, 39)
            monthlyBars.frame(height: 470).padding(.top, 24)
            HStack {
                Text("01—12 月").font(.system(size: 17).monospacedDigit())
                Spacer()
                Text(report.cutoffText).font(.system(size: 17))
            }.opacity(0.48).padding(.top, 15).padding(.bottom, 45)
            }
            if content.metrics {
            HStack(alignment: .top, spacing: 30) {
                posterMetric("累计用时", report.durationText)
                posterMetric("平均配速", report.paceText, unit: "/km")
                posterMetric("最长单次", report.longest.map { String(format: "%.2f", $0.distanceKm) } ?? "—", unit: "km")
            }
            .padding(.top, 36)
            .overlay(alignment: .top) { Rectangle().fill(theme.divider).frame(height: 1) }
            }
            if content.details { monthlyDetails.padding(.top, 36) }
            if content == .standard { Spacer(minLength: 30) }
            else { Color.clear.frame(height: 36) }
            HStack(alignment: .lastTextBaseline) {
                Text("YEARLY JOURNAL").font(.system(size: 15, weight: .medium)).tracking(3)
                Spacer()
                Text("\(String(report.year)) 年跑步手记").font(.system(size: 17))
            }.opacity(0.45)
        }
        .padding(66).frame(width: 1080, height: content == .standard ? 1440 : nil)
        .foregroundStyle(ink).background(paper)
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private var monthlyDetails: some View {
        VStack(alignment: .leading, spacing: 18) {
            Rectangle().fill(theme.divider).frame(height: 1)
            Text("月份明细").font(.system(size: 24, weight: .medium)).padding(.top, 12)
            HStack {
                Text("月份").frame(width: 110, alignment: .leading)
                Text("次数").frame(width: 120, alignment: .trailing)
                Text("用时").frame(maxWidth: .infinity, alignment: .trailing)
                Text("距离 / km").frame(width: 180, alignment: .trailing)
            }.font(.system(size: 18)).opacity(0.5)
            ForEach(report.months.filter { $0.start <= report.cutoff }, id: \.key) { month in
                HStack {
                    Text("\(month.monthNumber) 月").frame(width: 110, alignment: .leading)
                    Text("\(month.activities.count)").frame(width: 120, alignment: .trailing)
                    Text(periodShareDuration(month.activities)).frame(maxWidth: .infinity, alignment: .trailing)
                    Text(String(format: "%.1f", month.distance)).frame(width: 180, alignment: .trailing)
                }.font(.system(size: 23).monospacedDigit()).padding(.vertical, 5)
            }
            Text(report.cutoffText).font(.system(size: 17)).opacity(0.5)
        }
    }

    private var monthlyBars: some View {
        Canvas { context, size in
            let maximum = report.months.map(\.distance).max() ?? 0
            let step = max(25, ceil(maximum / 4 / 25) * 25)
            let ceiling = max(step, ceil(maximum / step) * step)
            let plot = CGRect(x: 58, y: 42, width: size.width - 64, height: size.height - 84)
            let slot = plot.width / 12
            for tick in stride(from: 0.0, through: ceiling, by: step) {
                let y = plot.maxY - tick / ceiling * plot.height
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(line, with: .color(ink.opacity(tick == 0 ? 0.18 : 0.07)), lineWidth: 1)
                context.draw(Text(String(format: "%.0f", tick)).font(.system(size: 15)).foregroundStyle(ink.opacity(0.45)),
                             at: CGPoint(x: plot.minX - 12, y: y), anchor: .trailing)
            }
            for month in report.months {
                let x = plot.minX + (Double(month.monthNumber) - 0.5) * slot
                let future = month.start > report.cutoff
                let color = month.distance == maximum && maximum > 0 ? accent : theme.bar
                if month.distance > 0 {
                    let height = month.distance / ceiling * plot.height
                    let rect = CGRect(x: x - 15, y: plot.maxY - height, width: 30, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(color))
                    context.draw(Text(String(format: "%.0f", month.distance)).font(.system(size: 17, weight: .medium)).foregroundStyle(ink.opacity(0.8)),
                                 at: CGPoint(x: x, y: rect.minY - 19))
                } else {
                    context.draw(Text(future ? "—" : "0").font(.system(size: 16)).foregroundStyle(ink.opacity(0.35)),
                                 at: CGPoint(x: x, y: plot.maxY - 18))
                }
                context.draw(Text(String(format: "%02d", month.monthNumber)).font(.system(size: 16).monospacedDigit()).foregroundStyle(ink.opacity(future ? 0.28 : 0.6)),
                             at: CGPoint(x: x, y: plot.maxY + 27))
            }
        }
    }

    private func posterMetric(_ title: String, _ value: String, unit: String = "") -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.system(size: 18)).opacity(0.55)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 43, weight: .medium, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.65)
                if !unit.isEmpty { Text(unit).font(.system(size: 18)).opacity(0.55) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shared shell for the auto-rendered monthly and yearly posters.
struct PeriodShareSheet<Poster: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let alertTitle: String
    let period: PeriodShareContentPicker.Period
    let saveSuccess: String
    let caption: (PeriodShareContent) -> String
    let poster: (Bool, PeriodShareContent) -> Poster

    @State private var dark = false
    @State private var content = PeriodShareContent.standard
    @State private var image: UIImage?
    @State private var sharing = false
    @State private var saving = false
    @State private var message: String?

    init(title: String, alertTitle: String, period: PeriodShareContentPicker.Period,
         saveSuccess: String, caption: @escaping (PeriodShareContent) -> String,
         poster: @escaping (Bool, PeriodShareContent) -> Poster) {
        self.title = title
        self.alertTitle = alertTitle
        self.period = period
        self.saveSuccess = saveSuccess
        self.caption = caption
        self.poster = poster
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    SharePalettePicker(dark: Binding(get: { dark }, set: { image = nil; dark = $0 }))
                    PeriodShareContentPicker(content: Binding(get: { content }, set: { image = nil; content = $0 }), period: period)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.1), radius: 15, y: 5)
                    } else { ProgressView().frame(height: 300) }
                    Text(caption(content))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button { save() } label: {
                            Label(saving ? "保存中" : "保存相册", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).disabled(image == nil || saving)
                        Button { sharing = true } label: {
                            Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).tint(RunTheme.accent).disabled(image == nil)
                    }
                }.padding(20)
            }
            .background(RunTheme.page).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task(id: PeriodShareRenderKey(dark: dark, content: content)) {
                image = nil
                await Task.yield()
                guard !Task.isCancelled else { return }
                let renderer = ImageRenderer(content: poster(dark, content))
                renderer.scale = 1.5
                image = renderer.uiImage
                if image == nil { message = "海报生成失败，请重试。" }
            }
            .sheet(isPresented: $sharing) { if let image { ShareSheet(items: [image]) } }
            .alert(alertTitle, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func save() {
        guard let image else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await SharePhotoSaver.save(image)
                message = saveSuccess
            } catch { message = "保存失败：\(error.localizedDescription)" }
        }
    }
}

struct YearlyShareView: View {
    let report: YearlyReport

    var body: some View {
        PeriodShareSheet(
            title: "分享年度数据",
            alertTitle: "年度分享",
            period: .year,
            saveSuccess: "年度海报已保存到相册。",
            caption: { content in
                (content == .standard ? "3:4 年度海报" : "按所选内容调整海报高度") + " · " + report.cutoffText
            }
        ) { dark, content in
            YearlyPoster(report: report, dark: dark, content: content)
        }
    }
}

struct PeriodShareRenderKey: Hashable {
    let dark: Bool
    let content: PeriodShareContent
}

struct PeriodShareContentPicker: View {
    enum Period { case month, year }
    @Binding var content: PeriodShareContent
    let period: Period
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 14) {
                option("跑量、次数与活跃天数", key: \.summary)
                option(period == .month ? "每日跑量图" : "每月跑量图", key: \.trend)
                option("用时、配速与最长记录", key: \.metrics)
                option(period == .month ? "每日明细" : "月份明细", key: \.details)
                Text("至少保留一项。关闭内容后海报自动收紧，不保留空白区域。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("恢复默认内容") { content = .standard }.font(.caption)
            }.padding(.top, 14)
        } label: {
            HStack {
                Text("显示内容")
                Spacer()
                Text("\(content.enabledCount) / 4 项").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).background(RunTheme.panel, in: RoundedRectangle(cornerRadius: 16))
    }
    private func option(_ title: String, key: WritableKeyPath<PeriodShareContent, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { content[keyPath: key] }, set: { value in
            guard value || content.canDisable(content[keyPath: key]) else { return }
            content[keyPath: key] = value
        })).disabled(!content.canDisable(content[keyPath: key])).font(.subheadline).tint(RunTheme.accent)
    }
}


private func periodShareDurationSeconds(_ values: [Double]) -> String {
    let seconds = values.reduce(0, +)
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2 else { return "—" }
    return "\(Int(seconds) / 3600)h \(Int(seconds) / 60 % 60)m"
}

func periodShareDuration(_ activities: [ArchiveActivity]) -> String {
    guard !activities.isEmpty else { return "0h 0m" }
    let values = activities.compactMap { MonthlyReport.seconds($0.duration) }
    guard !values.isEmpty else { return "未记录" }
    return periodShareDurationSeconds(values) + (values.count < activities.count ? " · 部分" : "")
}
