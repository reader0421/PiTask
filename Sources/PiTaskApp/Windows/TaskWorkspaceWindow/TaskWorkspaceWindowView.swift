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
    @State private var promotion: TemporarySessionRecord?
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
                        headerStatusPill(
                            L10n.t("运行中 \(appState.runningTaskCount)", "Running \(appState.runningTaskCount)"),
                            color: PiTaskTheme.okColor
                        )
                    }
                    if appState.waitingInputCount > 0 {
                        headerStatusPill(
                            L10n.t("待确认 \(appState.waitingInputCount)", "Waiting \(appState.waitingInputCount)"),
                            color: PiTaskTheme.errorColor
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
                        openWindow(id: "global-logs")
                    } label: {
                        Label(
                            appState.activeLogStreamsCount > 0
                                ? L10n.t("输出 (\(appState.activeLogStreamsCount))", "Output (\(appState.activeLogStreamsCount))")
                                : L10n.t("输出", "Output"),
                            systemImage: "terminal"
                        )
                        .foregroundStyle(appState.activeLogStreamsCount > 0 ? PiTaskTheme.okColor : .primary)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "global-subscriptions")
                    } label: {
                        Label(
                            appState.activeSubscriptionsCount > 0
                                ? L10n.t("订阅 (\(appState.activeSubscriptionsCount))", "Subs (\(appState.activeSubscriptionsCount))")
                                : L10n.t("订阅", "Subs"),
                            systemImage: "antenna.radiowaves.left.and.right"
                        )
                        .foregroundStyle(appState.activeSubscriptionsCount > 0 ? PiTaskTheme.accent : .primary)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        openWindow(id: "global-usage")
                    } label: {
                        Label(L10n.t("活跃度", "Activity"), systemImage: "chart.bar.xaxis")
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
                    .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L10n.t("刷新 (⌘R)", "Refresh (⌘R)"))

                    Button {
                        openWindow(id: "settings")
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                    .help(L10n.t("设置 (⌘,)", "Settings (⌘,)"))

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(showInspector ? PiTaskTheme.accent : .secondary)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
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

            if let info = appState.infoNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(PiTaskTheme.okColor)
                    Text(info)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Spacer()
                    Button(L10n.t("关闭", "Dismiss")) { appState.infoNotice = nil }
                        .buttonStyle(PiTaskGhostButtonStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(PiTaskTheme.okColor.opacity(0.10))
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
        .background(MainWindowCloseGuard(appState: appState))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: appState.outputRequest) { _, request in
            if request != nil { showInspector = true }
        }
        .onChange(of: appState.promotionRequestId, initial: true) { _, id in
            guard let id else { return }
            promotion = appState.temporarySessions.first { $0.id == id }
            appState.promotionRequestId = nil
        }
        .sheet(item: $promotion) { session in
            SessionPromotionSheet(appState: appState, session: session)
        }
        .sheet(item: $appState.pendingTaskCloseTriage) { pending in
            TaskCloseTodoTriageSheet(appState: appState, pending: pending)
        }
        .onChange(of: appState.requestedInspectorFileURL) { _, newURL in
            if newURL != nil, !showInspector {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showInspector = true
                }
            }
        }
        .onChange(of: appState.subscriptionRequest) { _, req in
            if req != nil, !showInspector {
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

    private func headerStatusPill(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(color.opacity(0.26), lineWidth: 1)
        )
    }
}

// MARK: - Main Workspace Window Close Guard

private struct MainWindowCloseGuard: NSViewRepresentable {
    let appState: PiTaskAppState

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.appState = appState
        DispatchQueue.main.async {
            context.coordinator.attach(to: nsView.window)
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        nonisolated(unsafe) var appState: PiTaskAppState
        private weak var attachedWindow: NSWindow?
        nonisolated(unsafe) private weak var originalDelegate: (any NSWindowDelegate)?

        init(appState: PiTaskAppState) {
            self.appState = appState
        }

        @MainActor
        func attach(to window: NSWindow?) {
            guard let window else { return }
            if attachedWindow === window, window.delegate === self { return }
            if window.delegate !== self {
                originalDelegate = window.delegate
            }
            attachedWindow = window
            window.delegate = self
        }

        nonisolated override func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
                return true
            }
            if super.responds(to: aSelector) {
                return true
            }
            return originalDelegate?.responds(to: aSelector) ?? false
        }

        nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if aSelector != #selector(NSWindowDelegate.windowShouldClose(_:)),
               let delegate = originalDelegate,
               delegate.responds(to: aSelector)
            {
                return delegate
            }
            return super.forwardingTarget(for: aSelector)
        }

        @MainActor
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            let active = appState.liveActiveTasks
            guard !active.isEmpty else {
                return originalDelegate?.windowShouldClose?(sender) ?? true
            }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t(
                "当前有 \(active.count) 个任务正在运行",
                "\(active.count) Task(s) Currently Running"
            )

            let previewLimit = 5
            var lines = active.prefix(previewLimit).map { item -> String in
                let tag: String
                switch item.status {
                case .waitingInput: tag = L10n.t("待确认", "Waiting")
                case .relaying: tag = L10n.t("接力中", "Relaying")
                default: tag = L10n.t("运行中", "Running")
                }
                return "• \(item.title)（\(tag)）"
            }
            if active.count > previewLimit {
                lines.append(L10n.t("… 等共 \(active.count) 个任务", "… and \(active.count - previewLimit) more"))
            }
            let detail = lines.joined(separator: "\n")
            let hint = L10n.t(
                "\n\n关闭主窗口后，后台会话仍会继续运行，但你会暂时看不到实时输出。随时可从顶部菜单栏重新打开主窗口。",
                "\n\nClosing the main window keeps background sessions running, but hides live output until you reopen PiTask from the menu bar."
            )
            alert.informativeText = detail + hint

            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            alert.addButton(withTitle: L10n.t("仍要关闭窗口", "Close Window"))

            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                return originalDelegate?.windowShouldClose?(sender) ?? true
            }
            return false
        }
    }
}
