import SwiftUI

struct ActivityRecordToolsView: View {
    let activity: ArchiveActivity
    var body: some View {
        ScrollView { ActivityJournalSection(activity: activity).padding(16) }
            .background(RunTheme.page).navigationTitle("备注与路线").navigationBarTitleDisplayMode(.inline)
    }
}

struct ActivityParticipationView: View {
    @EnvironmentObject private var journal: TrainingJournal
    let activity: ArchiveActivity
    private var annotation: RunAnnotation { journal.annotation(activity.id) }
    var body: some View {
        Form {
            Section {
                Text(activity.date.formatted(date: .abbreviated, time: .shortened))
                Text(String(format: "%.2f km · %@", activity.distanceKm, activity.duration)).font(.headline)
            }
            Section("参与范围") {
                ForEach(ActivityParticipation.allCases) { scope in
                    Button {
                        var next = annotation; next.participation = scope
                        journal.saveAnnotation(next, id: activity.id)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(scope.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                                Text(scopeDescription(scope)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: annotation.scope == scope ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(annotation.scope == scope ? RunTheme.accent : .secondary)
                        }.padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
            }
            if annotation.scope == .all {
                Section {
                    Toggle("参与个人纪录", isOn: Binding(get: { !annotation.excludeFromRecords }, set: { value in
                        var next = annotation; next.excludeFromRecords = !value; journal.saveAnnotation(next, id: activity.id)
                    }))
                }
            }
            Section {
                Text("统计立即更新，训练计划下次更新时生效。记录仍保留，可随时恢复。")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = journal.errorMessage { Text(error).foregroundStyle(.red) }
            }
        }.navigationTitle("统计与分析范围").navigationBarTitleDisplayMode(.inline)
    }

    private func scopeDescription(_ scope: ActivityParticipation) -> String {
        switch scope {
        case .all: "计入跑量、训练分析、训练计划和个人纪录。"
        case .totalsOnly: "只计入跑量，不参与训练分析、训练计划或个人纪录。"
        case .excluded: "不计入统计、训练计划和个人纪录。"
        }
    }
}
