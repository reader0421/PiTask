import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Standalone Global Inbox Window

struct GlobalInboxWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("收件箱", "Inbox"),
                subtitle: L10n.t("跨任务未读回执与定时告警汇总", "Cross-task unread reports & scheduled alerts"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    if appState.totalUnreadInboxCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("未读 \(appState.totalUnreadInboxCount)", "Unread \(appState.totalUnreadInboxCount)"),
                            tone: .warn,
                            showDot: true
                        )
                    }
                    Button {
                        appState.reloadAll()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            GlobalInboxSummaryView(appState: appState) { taskId in
                appState.selectedTaskId = taskId
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 880, minHeight: 580)
    }
}

// MARK: - Standalone Global Todos Pool Window

struct GlobalTodosWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("待办池", "Todos"),
                subtitle: L10n.t("跨任务与独立待办事项排期管理", "Cross-task & standalone todos by due bucket"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    if appState.urgentTodosCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("紧急 \(appState.urgentTodosCount)", "Urgent \(appState.urgentTodosCount)"),
                            tone: .warn,
                            showDot: true
                        )
                    }
                    PiTaskStatusBadge(
                        L10n.t("未完成 \(appState.openTodosCount)", "Open \(appState.openTodosCount)"),
                        tone: .neutral
                    )
                    Button {
                        appState.reloadAll()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            GlobalTodosPoolView(appState: appState) { taskId in
                appState.selectedTaskId = taskId
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 860, minHeight: 580)
    }
}

// MARK: - Standalone Global Structured Lists Window

struct GlobalListsWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("结构化清单", "Structured Lists"),
                subtitle: L10n.t("跨任务强类型宽表与分组统计", "Cross-task typed wide tables & group-by stats"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    PiTaskStatusBadge(
                        L10n.t("活跃 \(appState.activeListsCount)", "Active \(appState.activeListsCount)"),
                        tone: .neutral
                    )
                    Button {
                        appState.reloadAll()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            GlobalStructuredListsView(appState: appState) { taskId in
                appState.selectedTaskId = taskId
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 900, minHeight: 600)
    }
}

// MARK: - Standalone Pop-Out Task Detail Window

struct TaskDetailWindowView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var taskTitle: String {
        appState.allTasks.first(where: { $0.id == taskId })?.title ?? taskId
    }

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: taskTitle,
                subtitle: L10n.t("任务详情 · \(taskId)", "Task Detail · \(taskId)"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    Button {
                        appState.selectedTaskId = taskId
                        openWindow(id: "task-workspace")
                        NSApp.activate(ignoringOtherApps: true)
                        dismiss()
                    } label: {
                        Label(L10n.t("切回会话", "Return to Stream"), systemImage: "bubble.left.and.bubble.right")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        appState.reloadAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L10n.t("刷新", "Refresh"))
                }
            }

            TaskInspectorPaneView(
                appState: appState,
                pinnedTaskId: taskId,
                isStandaloneWindow: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 720, minHeight: 600)
    }
}

// MARK: - Standalone Global Live Logs Window

struct GlobalLogsWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("实时输出", "Live Output"),
                subtitle: L10n.t("跨任务托管输出端口 · 流式跟随与暂停抽查", "Managed stdout ports across tasks · Live stream & pause-to-copy"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    if appState.activeLogStreamsCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("活跃 \(appState.activeLogStreamsCount)", "Active \(appState.activeLogStreamsCount)"),
                            tone: .ok,
                            showDot: true
                        )
                    }
                    let finishedCount = appState.allLogStreams.filter { $0.status != .active }.count
                    if finishedCount > 0 {
                        Button {
                            appState.purgeFinishedLogStreams()
                        } label: {
                            Label(L10n.t("清理已结束 (\(finishedCount))", "Clean Finished (\(finishedCount))"), systemImage: "trash")
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    Button {
                        appState.cleanExpiredLogStreams()
                        appState.reloadAll()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            GlobalLiveLogsView(appState: appState) { taskId in
                appState.selectedTaskId = taskId
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 900, minHeight: 580)
    }
}

struct GlobalSubscriptionsWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("订阅通道", "Subscription Channels"),
                subtitle: L10n.t("跨任务主动订阅通道 · 收到投递立即唤醒（不占被动日预算）", "Active subscription channels across tasks · Instant wake without passive budget caps"),
                module: .task
            ) {
                HStack(spacing: 6) {
                    if appState.activeSubscriptionsCount > 0 {
                        PiTaskStatusBadge(
                            L10n.t("等待中 \(appState.activeSubscriptionsCount)", "Active \(appState.activeSubscriptionsCount)"),
                            tone: .info,
                            showDot: true
                        )
                    }
                    Button {
                        appState.reloadAll()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            GlobalSubscriptionsView(appState: appState) { taskId in
                appState.selectedTaskId = taskId
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 900, minHeight: 580)
    }
}
