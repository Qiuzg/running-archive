import SwiftUI

struct CourseLibraryView: View {
    @EnvironmentObject private var training: AITrainingStore
    var initialDate: String? = nil
    @State private var creating = false
    @State private var deleting: CourseTemplate?
    @State private var error: String?
    private var templates: [CourseTemplate] { (training.state.courseTemplates ?? []).sorted { $0.updatedAt > $1.updatedAt } }

    var body: some View {
        List {
            if templates.isEmpty {
                ContentUnavailableView("保存常练的课程", systemImage: "books.vertical", description: Text("创建自己的分段课程，或在现有课程中选择“存为常练课程”。之后可直接排入日历。"))
                Button("创建课程", systemImage: "plus") { creating = true }
            }
            ForEach(templates) { template in
                NavigationLink { CourseTemplateDetailView(id: template.id, initialDate: initialDate) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(template.name).font(.headline)
                        Text(template.session.kind.title + " · " + template.session.plannedDurationText).font(.subheadline).foregroundStyle(.secondary)
                        Text(template.session.purpose).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }.padding(.vertical, 4)
                }
                .swipeActions { Button("删除", role: .destructive) { deleting = template } }
                .contextMenu {
                    Button("复制课程", systemImage: "doc.on.doc") {
                        do { try training.saveCourse(name: String((template.name + " 副本").prefix(60)), session: template.session) }
                        catch { self.error = error.localizedDescription }
                    }
                    Button("删除课程", systemImage: "trash", role: .destructive) { deleting = template }
                }
            }
            Section { Text("课程保存在本机。排入日历后独立保存，修改或删除模板不会改动已安排的课程。").font(.caption).foregroundStyle(.secondary) }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .navigationTitle("常练课程").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("创建课程", systemImage: "plus") { creating = true } } }
        .sheet(isPresented: $creating) { CourseSaveView(session: Self.newSession) }
        .confirmationDialog("删除这份常练课程？已排入日历的安排会保留。", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("删除课程", role: .destructive) {
                do { if let deleting { try training.deleteCourse(id: deleting.id) }; deleting = nil }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    static var newSession: AITrainingSession {
        let workout = RunWorkoutStructure(warmup: .init(value: 300, instructions: "轻松热身"),
            blocks: [.init(steps: [.init(step: .init(value: 1800, instructions: "按自己可交谈的强度轻松跑"))])],
            cooldown: .init(value: 300, instructions: "轻松放松"))
        return AITrainingSession(date: AIDate.key(.now, calendar: AIDate.localCalendar), kind: .easy,
            duration_minutes: workout.seconds / 60, intensity: "轻松、可交谈", purpose: "保持规律跑步", steps: [], evidence_ids: [], workout: workout)
    }
}

struct CourseSaveView: View {
    @EnvironmentObject private var training: AITrainingStore
    @Environment(\.dismiss) private var dismiss
    private let templateID: String?
    @State private var name: String
    @State private var draft: AITrainingSession
    @State private var editing = false
    @State private var error: String?

    init(session: AITrainingSession, template: CourseTemplate? = nil) {
        templateID = template?.id
        _name = State(initialValue: template?.name ?? session.kind.title)
        _draft = State(initialValue: session)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("课程名称") { TextField("例如：六组两分钟间歇", text: $name) }
                Section {
                    LabeledContent("类型", value: draft.kind.title)
                    LabeledContent("总用时", value: draft.plannedDurationText)
                    Text(draft.purpose).font(.subheadline)
                    Text(draft.intensity).font(.subheadline).foregroundStyle(.secondary)
                    Button("修改类型、强度与分段", systemImage: "pencil") { editing = true }
                }
                if let workout = draft.workout { RunWorkoutSections(workout: workout) }
                else { Text("请先检查并保存可执行分段。").foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(templateID == nil ? "存为常练课程" : "修改常练课程").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try training.saveCourse(name: name, session: draft, replacing: templateID); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            .sheet(isPresented: $editing) {
                AITrainingSessionEditor(session: draft, saveDraft: { draft = $0 }, onSaved: { _ in })
            }
        }
    }
}

private struct CourseTemplateDetailView: View {
    @EnvironmentObject private var training: AITrainingStore
    let id: String
    let initialDate: String?
    @State private var editing = false
    @State private var scheduling = false
    private var template: CourseTemplate? { training.state.courseTemplates?.first { $0.id == id } }
    var body: some View {
        Group {
            if let template {
                List {
                    Section {
                        Text(template.name).font(.title2.bold())
                        Text(template.session.kind.title + " · " + template.session.plannedDurationText)
                        Text(template.session.purpose).font(.subheadline)
                        Text(template.session.intensity).font(.subheadline).foregroundStyle(.secondary)
                        Button { scheduling = true } label: {
                            Label("排入日历", systemImage: "calendar.badge.plus")
                                .font(.subheadline).frame(maxWidth: .infinity)
                                .fixedSize(horizontal: false, vertical: true)
                        }.buttonStyle(.borderedProminent)
                    }
                    if let workout = template.session.workout { RunWorkoutSections(workout: workout) }
                }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("修改") { editing = true } } }
                .sheet(isPresented: $editing) { CourseSaveView(session: template.session, template: template) }
                .sheet(isPresented: $scheduling) { CourseScheduleView(template: template, initialDate: initialDate) }
            } else { ContentUnavailableView("课程已移除", systemImage: "books.vertical") }
        }.navigationTitle("课程详情").navigationBarTitleDisplayMode(.inline)
    }
}

private struct CourseScheduleView: View {
    @EnvironmentObject private var training: AITrainingStore
    @Environment(\.dismiss) private var dismiss
    let template: CourseTemplate
    @State private var date: Date
    @State private var confirming = false
    @State private var expected: AITrainingSession?
    @State private var error: String?
    init(template: CourseTemplate, initialDate: String?) {
        self.template = template
        let suggested = initialDate.flatMap { AIDate.parse($0, calendar: AIDate.localCalendar) } ?? .now
        _date = State(initialValue: max(suggested, AIDate.localCalendar.startOfDay(for: .now)))
    }
    private var day: String { AIDate.key(date, calendar: AIDate.localCalendar) }
    private var existing: AITrainingSession? { training.state.scheduledSessions.first { $0.date == day } }
    private var raceDay: Bool { day == training.state.profile.raceDayKey(calendar: AIDate.localCalendar) }
    private var completed: Bool { training.state.completed.contains { $0.id == day } }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    DatePicker("安排日期", selection: $date, in: AIDate.localCalendar.startOfDay(for: .now)..., displayedComponents: .date)
                    Text(template.name).font(.headline)
                    Text(template.session.kind.title + " · " + template.session.plannedDurationText)
                    Text(template.session.purpose).font(.subheadline)
                }
                if raceDay { Section { Label("这一天是目标比赛日，排入其他课程前请确认安排。", systemImage: "flag.checkered").foregroundStyle(.orange) } }
                if let existing {
                    Section("当天已有安排") {
                        Text(existing.kind.title + " · " + existing.plannedDurationText)
                        Text(existing.purpose).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if completed { Text("这一天已有确认完成的课程，不能覆盖。").foregroundStyle(.secondary) }
                if let workout = template.session.workout { RunWorkoutSections(workout: workout) }
                Section { Text("保存为手动安排，后续 AI 计划会保留这一天。已开启 Watch 自动同步时沿用现有同步设置。").font(.caption).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("预览并排课").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存安排") {
                        expected = existing
                        if existing != nil || raceDay { confirming = true } else { schedule() }
                    }.disabled(completed)
                }
            }
            .confirmationDialog(raceDay ? "确认在目标比赛日安排这节课程？" : "确认替换这一天已有的安排？", isPresented: $confirming, titleVisibility: .visible) {
                Button("确认保存为手动安排") { schedule() }
            }
        }
    }
    private func schedule() {
        do { try training.scheduleCourse(id: template.id, on: day, replacing: expected, allowRaceOverride: raceDay); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
