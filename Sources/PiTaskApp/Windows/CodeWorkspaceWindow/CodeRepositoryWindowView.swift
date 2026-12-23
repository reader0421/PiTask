import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

/// Optional pop-out separate window for a single repository (opened from the Code main window's pop-out button).
struct CodeRepositoryWindowView: View {
    @Environment(PiTaskAppState.self) private var appState

    let repositoryID: String

    private var resolved: (project: ProjectDefinition, repo: RepositoryDefinition)? {
        appState.findProjectAndRepo(byRepoID: repositoryID)
    }

    var body: some View {
        Group {
            if let resolved {
                VStack(spacing: 0) {
                    PiTaskWindowHeader(
                        title: "\(resolved.project.name) / \(resolved.repo.name)",
                        subtitle: resolved.repo.path,
                        module: .code
                    ) {
                        EmptyView()
                    }
                    CodeRepositoryWorkspaceView(
                        project: resolved.project,
                        repository: resolved.repo,
                        showPopOutButton: false
                    )
                }
                .navigationTitle("\(resolved.project.name) / \(resolved.repo.name)")
            } else {
                PiTaskEmptyState(
                    icon: "folder.badge.questionmark",
                    title: L10n.t("未找到该代码仓库", "Repository Not Found"),
                    accent: PiTaskModuleAccent.code.color
                )
                .background(PiTaskTheme.canvasBackground)
            }
        }
        .frame(minWidth: 1020, minHeight: 660)
    }
}
