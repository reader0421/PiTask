import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum TaskWorkspaceTab: String, CaseIterable, Identifiable {
    case tree
    case inbox
    case todos
    case lists

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tree: return L10n.t("任务树", "Tasks")
        case .inbox: return L10n.t("收件箱", "Inbox")
        case .todos: return L10n.t("待办池", "Todos")
        case .lists: return L10n.t("结构化清单", "Lists")
        }
    }
}

struct TaskWorkspaceWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    @State private var activeTab: TaskWorkspaceTab = .tree
    @State private var showInspector = true
    @State private var sidebarWidth: CGFloat = 296
    @State private var inspectorWidth: CGFloat = 380
    @State private var sidebarDragStart: CGFloat?
    @State private var inspectorDragStart: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: "PiTask",
                module: .task
            ) {
                PiTaskSegmentedBar(
                    selection: $activeTab,
                    items: TaskWorkspaceTab.allCases.map { tab in
                        PiTaskSegmentedItem(tab, title: tab.label, badge: tabBadge(tab))
                    },
                    compact: true
                )
            } trailing: {
                HStack(spacing: 6) {
                    if appState.runningTaskCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("运行中 \(appState.runningTaskCount)", "Running \(appState.runningTaskCount)"),
                            tone: .ok,
                            showDot: true
                        )
                    }
                    if appState.waitingInputCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("待确认 \(appState.waitingInputCount)", "Waiting \(appState.waitingInputCount)"),
                            tone: .error,
                            showDot: true
                        )
                    }

                    Button {
                        openWindow(id: "code-workspace")
                    } label: {
                        Label(L10n.t("代码", "Code"), systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "project-manager")
                    } label: {
                        Label(L10n.t("项目", "Projects"), systemImage: "folder.badge.gearshape")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "scheduler")
                    } label: {
                        Label(L10n.t("调度", "Scheduler"), systemImage: "clock.arrow.2.circlepath")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "ephemeral-secrets")
                    } label: {
                        Label(
                            appState.allSecretSlots.isEmpty
                                ? L10n.t("凭据槽", "Secrets")
                                : L10n.t("凭据槽 (\(appState.allSecretSlots.count))", "Secrets (\(appState.allSecretSlots.count))"),
                            systemImage: "lock.shield"
                        )
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        appState.reloadAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("刷新", "Refresh"))

                    if activeTab == .tree {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showInspector.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .foregroundStyle(showInspector ? PiTaskTheme.accent : .secondary)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .help(L10n.t("切换右侧详情栏", "Toggle Inspector"))
                    }
                }
            }

            if let err = appState.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PiTaskTheme.warnColor)
                    Text(err)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Spacer()
                    Button(L10n.t("关闭", "Dismiss")) { appState.errorBanner = nil }
                        .buttonStyle(PiTaskGhostButtonStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(PiTaskTheme.warnColor.opacity(0.12))
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            }

            switch activeTab {
            case .tree:
                // Full-height 3-column layout using custom PiTaskSplitDivider
                HStack(spacing: 0) {
                    TaskTreeSidebarView(appState: appState)
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .background(PiTaskTheme.sidebarBackground)

                    PiTaskSplitDivider(
                        leadingBackground: PiTaskTheme.sidebarBackground,
                        trailingBackground: PiTaskTheme.canvasBackground,
                        onDragBegan: { sidebarDragStart = sidebarWidth },
                        onDragChanged: { delta in
                            let base = sidebarDragStart ?? sidebarWidth
                            sidebarWidth = min(max(base + delta, 230), 440)
                        },
                        onDragEnded: { sidebarDragStart = nil }
                    )

                    TaskStreamCenterView(appState: appState)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(PiTaskTheme.canvasBackground)

                    if showInspector {
                        PiTaskSplitDivider(
                            leadingBackground: PiTaskTheme.canvasBackground,
                            trailingBackground: PiTaskTheme.sidebarBackground,
                            onDragBegan: { inspectorDragStart = inspectorWidth },
                            onDragChanged: { delta in
                                let base = inspectorDragStart ?? inspectorWidth
                                inspectorWidth = min(max(base - delta, 300), 560)
                            },
                            onDragEnded: { inspectorDragStart = nil }
                        )

                        TaskInspectorPaneView(appState: appState)
                            .frame(width: inspectorWidth)
                            .frame(maxHeight: .infinity)
                            .background(PiTaskTheme.sidebarBackground)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .inbox:
                GlobalInboxSummaryView(appState: appState) { taskId in
                    jumpToTask(taskId)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .todos:
                GlobalTodosPoolView(appState: appState) { taskId in
                    jumpToTask(taskId)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .lists:
                GlobalStructuredListsView(appState: appState) { taskId in
                    jumpToTask(taskId)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onOpenURL { url in
            guard let route = PiTaskURLRoute.parse(url) else { return }
            switch route {
            case let .task(taskId, _):
                jumpToTask(taskId)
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

    private func jumpToTask(_ taskId: String) {
        appState.selectedTaskId = taskId
        activeTab = .tree
    }

    private func tabBadge(_ tab: TaskWorkspaceTab) -> String? {
        switch tab {
        case .tree:
            return appState.allTasks.isEmpty ? nil : "\(appState.allTasks.count)"
        case .inbox:
            return appState.totalUnreadInboxCount > 0 ? "\(appState.totalUnreadInboxCount)" : nil
        case .todos:
            return appState.openTodosCount > 0 ? "\(appState.openTodosCount)" : nil
        case .lists:
            return appState.activeListsCount > 0 ? "\(appState.activeListsCount)" : nil
        }
    }
}
