import SwiftUI

private struct AtlasRouteSelection: Hashable { var anchorID: String }

/// The expensive archive explorer exists only while explicitly opened, never on the dashboard.
struct RouteAtlasExplorerView: View {
    @EnvironmentObject private var store: ArchiveStore
    @EnvironmentObject private var journal: TrainingJournal
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @StateObject private var explorer = RouteAtlasStore()

    var body: some View {
        NavigationStack {
            RouteAtlasMap(snapshot: explorer.snapshot, selectedActivityID: explorer.selectedActivityID,
                colorScheme: colorScheme, focusRequest: 0,
                onPick: { explorer.pick(point: $0, radius: $1) }, onLimit: { explorer.visibleLimitReached = $0 })
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 6) {
                        if explorer.isBuilding { ProgressView("正在整理路线档案…") }
                        else { Text("轻点轨迹，选择路线查看跑步历史").font(.subheadline) }
                        if explorer.visibleLimitReached {
                            Text("放大地图或从全部路线中查找").font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = explorer.message { Text(error).font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(14).frame(maxWidth: .infinity)
                    .background(.regularMaterial)
                }
                .navigationTitle("路线档案").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { explorer.unbind(); dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("全部路线") { explorer.showAll() } }
                }
                .sheet(isPresented: $explorer.showingCandidates) { RouteAtlasCandidatesView(explorer: explorer) }
        }
        .task {
            explorer.bind(routes: store.$routes.eraseToAnyPublisher(), activities: store.$activities.eraseToAnyPublisher(),
                overrides: journal.$data.map(\.routeOverrides).eraseToAnyPublisher())
        }
        .onDisappear { explorer.unbind() }
    }
}

struct RouteAtlasCandidatesView: View {
    @ObservedObject var explorer: RouteAtlasStore
    @EnvironmentObject private var journal: TrainingJournal
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var limit = 40
    @State private var path = NavigationPath()
    private var groups: [RouteAtlasGroup] {
        explorer.candidateIDs.compactMap { explorer.snapshot.groupsByID[$0] }.filter { group in
            search.isEmpty || group.members.contains { id in
                guard let run = explorer.snapshot.entries[id]?.activity else { return false }
                return journal.routeName(run).localizedCaseInsensitiveContains(search) || DateFormatter.archiveDay.string(from: run.date).contains(search)
            }
        }
    }
    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Text(explorer.showsAll ? "已整理路线按最近跑步排序，选择一条查看历史。" : "这里可能经过多条路线，请根据缩略图、方向和距离选择。点击位置不会自动关联记录。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if explorer.isBuilding { ProgressView("正在更新路线归组…") }
                    if explorer.isPicking { ProgressView("正在查找附近路线…") }
                    if let message = explorer.message { Text(message).foregroundStyle(.secondary) }
                    if explorer.snapshot.unavailableCount > 0 {
                        Text("另有 \(explorer.snapshot.unavailableCount) 次跑步尚无可用轨迹；原始记录仍在记录页，路线读取后会补入。").font(.caption).foregroundStyle(.secondary)
                    }
                    if explorer.snapshot.conflictingCorrections > 0 {
                        Text("部分历史校正互相冲突，已优先保留排除关系。可进入校正恢复自动后重新调整。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if groups.isEmpty && !explorer.isPicking {
                    ContentUnavailableView("没有匹配的路线", systemImage: "map", description: Text(explorer.showsAll ? "等待路线整理完成，或调整搜索内容。" : "可以放大地图后点选轨迹，也可以查看全部已整理路线。"))
                    if !explorer.showsAll { Button("查看全部路线") { explorer.showAll() } }
                }
                Section("\(groups.count) 条候选路线") {
                    ForEach(Array(groups.prefix(limit))) { group in
                        NavigationLink(value: AtlasRouteSelection(anchorID: group.id)) {
                            RouteAtlasCandidateRow(group: group, snapshot: explorer.snapshot)
                        }
                    }
                    if groups.count > limit { Button("显示更多路线") { limit += 40 } }
                }
                if groups.count > 40 && !explorer.showsAll {
                    Text("附近路线较多，放大地图后点选可缩小范围。").font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(explorer.showsAll ? "路线档案" : "选择路线").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "路线名称或跑步日期")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onChange(of: search) { _, _ in limit = 40 }
            .navigationDestination(for: AtlasRouteSelection.self) { RouteAtlasHistoryView(explorer: explorer, anchorID: $0.anchorID) }
            .navigationDestination(for: ArchiveActivity.self) { ActivityDetailView(activity: $0) }
            .onChange(of: explorer.navigationReset) { _, _ in path = NavigationPath(); search = ""; limit = 40 }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }
}

private struct RouteAtlasCandidateRow: View {
    let group: RouteAtlasGroup
    let snapshot: RouteAtlasSnapshot
    @EnvironmentObject private var journal: TrainingJournal
    var body: some View {
        if let reference = snapshot.entries[group.id], let recent = snapshot.entries[group.members[0]]?.activity {
            HStack(spacing: 12) {
                RouteAtlasThumbnail(geometry: reference.geometry).frame(width: 86,height: 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text(journal.routeName(recent)).font(.headline)
                    Text(String(format: "参考 %.2f km · %d 次跑步", reference.activity.distanceKm,group.members.count)).font(.subheadline)
                    Text("最近 " + recent.date.formatted(date: .abbreviated,time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    Text(group.manual ? "含人工校正" : group.members.count > 1 ? "高置信度近似路线" : "单次路线").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical,4)
        }
    }
}

struct RouteAtlasHistoryView: View {
    @ObservedObject var explorer: RouteAtlasStore
    @EnvironmentObject private var journal: TrainingJournal
    let anchorID: String
    @State private var correcting = false
    private var group: RouteAtlasGroup? { explorer.snapshot.group(containing: anchorID) }
    private var runs: [ArchiveActivity] { group?.members.compactMap { explorer.snapshot.entries[$0]?.activity } ?? [] }
    var body: some View {
        List {
            if let reference = explorer.snapshot.entries[anchorID], let group {
                Section {
                    RouteAtlasThumbnail(geometry: reference.geometry).frame(height: 160)
                    Text(journal.routeName(reference.activity)).font(.title3.bold())
                    LabeledContent("跑过", value: "\(runs.count) 次")
                    LabeledContent("累计距离", value: String(format: "%.2f km",runs.reduce(0) { $0 + $1.distanceKm }))
                    if let first = runs.last, let latest = runs.first {
                        LabeledContent("首次", value: first.date.formatted(date: .abbreviated,time: .omitted))
                        LabeledContent("最近", value: latest.date.formatted(date: .abbreviated,time: .omitted))
                    }
                    Text(group.manual ? "这组使用了人工加入或排除校正。手动关联的记录可能有距离或走向差异，可在校正页恢复自动匹配。" : "自动归组综合距离、起终点和整条轨迹的行进顺序；局部重叠不会自动合并。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("缩略图箭头表示行进方向；绿色为起点、橙色为终点。原始跑步与统计不受归组影响。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("跑步历史") {
                    ForEach(runs) { run in
                        NavigationLink(value: run) {
                            VStack(alignment: .leading,spacing: 5) {
                                Text(run.date.formatted(date: .abbreviated,time: .shortened)).font(.headline)
                                Text(String(format: "%.2f km · ",run.distanceKm) + run.duration + " · " + run.pace + "/km").font(.subheadline)
                                if run.id == anchorID { Text("当前基准记录").font(.caption).foregroundStyle(.secondary) }
                            }.padding(.vertical,4)
                        }
                    }
                }
            } else { ContentUnavailableView("这条路线暂不可用", systemImage: "map", description: Text("健康记录或路线缓存可能正在更新，请返回候选列表重试。")) }
        }
        .navigationTitle("路线历史").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("校正") { correcting = true }.disabled(group == nil || explorer.isBuilding) } }
        .onAppear { explorer.selectedActivityID = anchorID }
        .sheet(isPresented: $correcting) { RouteAtlasCorrectionView(explorer: explorer, anchorID: anchorID) }
    }
}

private struct RouteAtlasCorrectionView: View {
    @ObservedObject var explorer: RouteAtlasStore
    @EnvironmentObject private var journal: TrainingJournal
    @Environment(\.dismiss) private var dismiss
    let anchorID: String
    @State private var search = ""
    @State private var scope = 0
    @State private var limit = 50
    @State private var resetting: ArchiveActivity?
    private var group: RouteAtlasGroup? { explorer.snapshot.group(containing: anchorID) }
    private var candidates: [RouteAtlasEntry] {
        let members = Set(group?.members ?? [])
        return explorer.snapshot.entries.values.filter { entry in
            (scope == 0 ? members.contains(entry.id) : !members.contains(entry.id)) &&
            (search.isEmpty || journal.routeName(entry.activity).localizedCaseInsensitiveContains(search) || DateFormatter.archiveDay.string(from: entry.activity.date).contains(search))
        }.sorted { $0.activity.date == $1.activity.date ? $0.id < $1.id : $0.activity.date > $1.activity.date }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("加入会把这次跑步移到当前组；移出会排除它与当前组的关联。校正与详情页的同路线对比共用，原始健康记录不会改动。")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("记录范围",selection: $scope) { Text("当前组").tag(0); Text("添加跑步").tag(1) }.pickerStyle(.segmented)
                    if explorer.isBuilding { ProgressView("正在更新归组…") }
                    if let error = journal.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
                }
                ForEach(Array(candidates.prefix(limit))) { entry in
                    VStack(alignment: .leading,spacing: 10) {
                        HStack(spacing: 12) {
                            RouteAtlasThumbnail(geometry: entry.geometry).frame(width: 76,height: 65)
                            VStack(alignment: .leading,spacing: 5) {
                                Text(journal.routeName(entry.activity)).font(.subheadline.bold())
                                Text(entry.activity.date.formatted(date: .abbreviated,time: .shortened)).font(.caption)
                                Text(String(format: "%.2f km · ",entry.activity.distanceKm) + entry.activity.duration).font(.caption)
                            }
                        }
                        HStack {
                            if entry.id == anchorID { Text("基准记录").font(.caption).foregroundStyle(.secondary) }
                            else {
                                Button(scope == 0 ? "移出此组" : "加入此组") {
                                    guard let group else { return }
                                    journal.correctRouteGroup(activityID: entry.id,members: group.members,
                                        previous: explorer.snapshot.group(containing: entry.id)?.members ?? [],mode: scope == 0 ? 2 : 1)
                                }.buttonStyle(.bordered)
                            }
                            Spacer()
                            if journal.data.routeOverrides.keys.contains(where: { $0.split(separator: "|").contains(Substring(entry.id)) }) {
                                Button("恢复自动") { resetting = entry.activity }.font(.caption).buttonStyle(.borderless)
                            }
                        }.disabled(explorer.isBuilding)
                    }.padding(.vertical,5)
                }
                if candidates.count > limit { Button("显示更多跑步") { limit += 50 } }
                if candidates.isEmpty { Text("没有匹配的已整理路线").foregroundStyle(.secondary) }
            }
            .searchable(text: $search,prompt: "路线名称或日期")
            .navigationTitle("校正路线归组").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onChange(of: scope) { _, _ in limit = 50 }
            .onChange(of: search) { _, _ in limit = 50 }
            .confirmationDialog("恢复这次跑步与所有记录的自动匹配？",isPresented: Binding(get: { resetting != nil },set: { if !$0 { resetting = nil } })) {
                Button("恢复自动匹配") {
                    if let resetting { journal.correctRouteGroup(activityID: resetting.id,members: [],previous: [],mode: 0) }
                    resetting = nil
                }
            } message: { Text("将清除这次跑步已有的加入和排除校正，包括详情页的同路线对比校正。") }
        }
    }
}

struct RouteAtlasThumbnail: View {
    let geometry: AtlasGeometry
    var body: some View {
        Canvas { context, size in
            let bounds = geometry.bounds, inset = 9.0
            let scale = min((size.width-2*inset)/max(1,bounds.maxX-bounds.minX),(size.height-2*inset)/max(1,bounds.maxY-bounds.minY))
            func screen(_ point: AtlasPoint) -> CGPoint {
                CGPoint(x: size.width/2+(point.x-(bounds.minX+bounds.maxX)/2)*scale,
                    y: size.height/2+(point.y-(bounds.minY+bounds.maxY)/2)*scale)
            }
            for line in geometry.lines {
                let points = line.map(screen)
                var path = Path(); path.addLines(points)
                context.stroke(path,with: .color(RunTheme.route),style: StrokeStyle(lineWidth: 2,lineCap: .round,lineJoin: .round))
                if points.count > 2 {
                    let i = max(1,points.count/3), a = points[i-1], b = points[i]
                    let angle = atan2(b.y-a.y,b.x-a.x), length = 6.0
                    var arrow = Path(); arrow.move(to: CGPoint(x:b.x-length*cos(angle-0.6),y:b.y-length*sin(angle-0.6)))
                    arrow.addLine(to:b); arrow.addLine(to: CGPoint(x:b.x-length*cos(angle+0.6),y:b.y-length*sin(angle+0.6)))
                    context.stroke(arrow,with: .color(.primary),lineWidth: 2)
                }
            }
            if let start = geometry.lines.first?.first {
                let p = screen(start); context.fill(Path(ellipseIn: CGRect(x:p.x-3,y:p.y-3,width:6,height:6)),with: .color(.green))
            }
            if let end = geometry.lines.last?.last {
                let p = screen(end); context.fill(Path(ellipseIn: CGRect(x:p.x-3,y:p.y-3,width:6,height:6)),with: .color(.orange))
            }
        }.background(RunTheme.page,in: RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
    }
}
