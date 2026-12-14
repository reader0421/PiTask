import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TemporarySessionInspector: View {
    let appState: PiTaskAppState
    let brief: TaskBrief
    let output: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if output {
                    let results = (appState.timelineByTask[brief.task.id] ?? []).reversed().filter {
                        if case .toolActivity = $0 { return true }
                        return false
                    }
                    Text(L10n.t("工具输出 · 最新优先", "Tool output · newest first")).font(.headline)
                    if results.isEmpty {
                        Text(L10n.t("暂无工具输出", "No tool output yet")).foregroundStyle(.secondary)
                    }
                    ForEach(results) { entry in
                        if case let .toolActivity(_, _, tool, summary, _, failed, _, _) = entry {
                            StandardToolActivityRow(toolName: tool, summary: summary, isError: failed)
                        }
                    }
                } else {
                    Text(brief.task.title.isEmpty ? L10n.catalog("Temporary Session") : brief.task.title).font(.headline)
                    Text(brief.task.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(brief.taskDir).font(.caption).textSelection(.enabled)
                    Divider()
                    Text(L10n.t("引用项目", "Referenced projects")).font(.headline)
                    if appState.referencedProjectIds.isEmpty {
                        Text(L10n.t("提及项目名称即可按需查找仓库。", "Mention a project to discover its repositories.")).foregroundStyle(.secondary)
                    }
                    ForEach(appState.referencedProjectIds, id: \.self) { id in
                        if let project = appState.projects.first(where: { $0.id == id && !$0.archived }) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("\(project.name) · \(project.slug)").font(.subheadline.bold())
                                ForEach(project.repositories) { repo in
                                    Label(repo.name, systemImage: "folder")
                                    Text(repo.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }.pitaskCard(padding: 10)
                        } else {
                            Text(L10n.t("引用不可用：", "Unavailable reference: ") + id).foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(14)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
