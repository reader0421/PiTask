import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskWorkspaceWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow
    @State private var showInspector = true

    var body: some View {
        VStack(spacing: 0) {
            if let err = appState.errorBanner {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                    Spacer()
                    Button(L10n.t("关闭", "Dismiss")) { appState.errorBanner = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
            }

            HSplitView {
                TaskTreeSidebarView(appState: appState)
                    .frame(minWidth: 240, idealWidth: 270, maxWidth: 340, maxHeight: .infinity)

                TaskStreamCenterView(appState: appState)
                    .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)

                if showInspector {
                    TaskInspectorPaneView(appState: appState)
                        .frame(minWidth: 300, idealWidth: 350, maxWidth: 460, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    appState.reloadAll()
                } label: {
                    Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }

                Button {
                    openWindow(id: "code-workspace")
                } label: {
                    Label(L10n.t("代码检视", "Code"), systemImage: "chevron.left.forwardslash.chevron.right")
                }

                Button {
                    openWindow(id: "project-manager")
                } label: {
                    Label(L10n.t("项目管理", "Projects"), systemImage: "folder.badge.gearshape")
                }

                Button {
                    openWindow(id: "scheduler")
                } label: {
                    Label(L10n.t("定时调度", "Scheduler"), systemImage: "clock.arrow.2.circlepath")
                }

                Button {
                    openWindow(id: "ephemeral-secrets")
                } label: {
                    Label(L10n.t("临时凭据 (\(appState.allSecretSlots.count))", "Secrets (\(appState.allSecretSlots.count))"), systemImage: "lock.shield")
                }

                Button {
                    showInspector.toggle()
                } label: {
                    Label(L10n.t("详情栏", "Inspector"), systemImage: "sidebar.right")
                }
            }
        }
        .onOpenURL { url in
            guard let route = PiTaskURLRoute.parse(url) else { return }
            switch route {
            case let .task(taskId, _):
                appState.selectedTaskId = taskId
                NSApp.activate(ignoringOtherApps: true)
            case .project:
                openWindow(id: "project-manager")
                NSApp.activate(ignoringOtherApps: true)
            case .code:
                openWindow(id: "code-workspace")
                NSApp.activate(ignoringOtherApps: true)
            case .secret:
                openWindow(id: "ephemeral-secrets")
                NSApp.activate(ignoringOtherApps: true)
            case .scheduler:
                openWindow(id: "scheduler")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
