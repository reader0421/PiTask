import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskWorkspaceWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    @AppStorage("pitask.workspace.showInspector") private var showInspector = true
    @AppStorage("pitask.workspace.sidebarWidth") private var sidebarWidth: Double = 348
    @AppStorage("pitask.workspace.inspectorWidth") private var inspectorWidth: Double = 420
    @State private var sidebarDragStart: Double?
    @State private var inspectorDragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: "PiTask",
                subtitle: headerSubtitle,
                module: .task
            ) {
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
                        openWindow(id: "global-inbox")
                    } label: {
                        Label(
                            appState.totalUnreadInboxCount > 0
                                ? L10n.t("收件箱 (\(appState.totalUnreadInboxCount))", "Inbox (\(appState.totalUnreadInboxCount))")
                                : L10n.t("收件箱", "Inbox"),
                            systemImage: "tray.full"
                        )
                        .foregroundStyle(appState.totalUnreadInboxCount > 0 ? PiTaskTheme.warnColor : .primary)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "global-todos")
                    } label: {
                        Label(
                            appState.openTodosCount > 0
                                ? L10n.t("待办池 (\(appState.openTodosCount))", "Todos (\(appState.openTodosCount))")
                                : L10n.t("待办池", "Todos"),
                            systemImage: "checklist"
                        )
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "global-lists")
                    } label: {
                        Label(L10n.t("清单", "Lists"), systemImage: "tablecells")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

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
                        Label(L10n.t("定时", "Scheduled"), systemImage: "clock.arrow.2.circlepath")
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
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L10n.t("刷新 (⌘R)", "Refresh (⌘R)"))

                    Button {
                        openWindow(id: "settings")
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("设置 (⌘,)", "Settings (⌘,)"))

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(showInspector ? PiTaskTheme.accent : .secondary)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("切换右侧任务详情快捷栏", "Toggle Task Detail Sidebar"))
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

            // Main 3-column workspace: Task Tree + Pi Stream + Task Detail Quick Sidebar
            GeometryReader { geo in
                let totalWidth = max(geo.size.width, 900)
                let minCenterWidth: CGFloat = 460
                let minSidebar: CGFloat = 230
                let minInspector: CGFloat = 300

                let maxSidebar = max(minSidebar, min(totalWidth * 0.45, totalWidth - minCenterWidth - (showInspector ? minInspector : 0)))
                let effectiveSidebar = min(max(CGFloat(sidebarWidth), minSidebar), maxSidebar)

                let maxInspector = max(minInspector, totalWidth - minCenterWidth - effectiveSidebar)
                let effectiveInspector = min(max(CGFloat(inspectorWidth), minInspector), maxInspector)

                HStack(spacing: 0) {
                    TaskTreeSidebarView(appState: appState)
                        .frame(width: effectiveSidebar)
                        .frame(maxHeight: .infinity)
                        .background(PiTaskTheme.sidebarBackground)

                    PiTaskSplitDivider(
                        leadingBackground: PiTaskTheme.sidebarBackground,
                        trailingBackground: PiTaskTheme.canvasBackground,
                        onDragBegan: { sidebarDragStart = Double(effectiveSidebar) },
                        onDragChanged: { delta in
                            let base = sidebarDragStart ?? Double(effectiveSidebar)
                            let dynamicMax = max(minSidebar, min(totalWidth * 0.45, totalWidth - minCenterWidth - (showInspector ? effectiveInspector : 0)))
                            sidebarWidth = Double(min(max(CGFloat(base) + delta, minSidebar), dynamicMax))
                        },
                        onDragEnded: { sidebarDragStart = nil }
                    )

                    TaskStreamCenterView(appState: appState)
                        .frame(minWidth: minCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
                        .background(PiTaskTheme.canvasBackground)

                    if showInspector {
                        PiTaskSplitDivider(
                            leadingBackground: PiTaskTheme.canvasBackground,
                            trailingBackground: PiTaskTheme.sidebarBackground,
                            onDragBegan: { inspectorDragStart = Double(effectiveInspector) },
                            onDragChanged: { delta in
                                let base = inspectorDragStart ?? Double(effectiveInspector)
                                let dynamicMax = max(minInspector, totalWidth - minCenterWidth - effectiveSidebar)
                                inspectorWidth = Double(min(max(CGFloat(base) - delta, minInspector), dynamicMax))
                            },
                            onDragEnded: { inspectorDragStart = nil }
                        )

                        TaskInspectorPaneView(
                            appState: appState,
                            preferSplitFilesLayout: effectiveInspector >= 660
                        )
                        .frame(width: effectiveInspector)
                        .frame(maxHeight: .infinity)
                        .background(PiTaskTheme.sidebarBackground)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: appState.requestedInspectorFileURL) { _, newURL in
            if newURL != nil, !showInspector {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showInspector = true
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

    private var headerSubtitle: String {
        L10n.t(
            "\(appState.projects.count) 个项目 · \(appState.allTasks.count) 个任务",
            "\(appState.projects.count) projects · \(appState.allTasks.count) tasks"
        )
    }
}
