import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct MenuBarContentView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    @State private var hoveredKey: String?

    private var activeTasks: [TaskRecord] {
        appState.allTasks
            .filter { $0.status == .active }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 1. Brand Header
            HStack(spacing: 9) {
                PiTaskModuleIconBadge(.task, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("PiTask")
                            .font(.system(size: 13.5, weight: .bold))
                        Text("v0.1")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    Text(L10n.t(
                        "\(activeTasks.count) 进行中 · \(appState.projects.count) 个项目",
                        "\(activeTasks.count) active · \(appState.projects.count) projects"
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if appState.runningTaskCount > 0 {
                    PiTaskStatusBadge(L10n.t("运行中 \(appState.runningTaskCount)", "Running \(appState.runningTaskCount)"), tone: .ok, showDot: true)
                } else if appState.waitingInputCount > 0 {
                    PiTaskStatusBadge(L10n.t("待确认 \(appState.waitingInputCount)", "Waiting \(appState.waitingInputCount)"), tone: .error, showDot: true)
                } else {
                    PiTaskStatusBadge(L10n.t("就绪", "Ready"), tone: .neutral, showDot: true)
                }
                Button {
                    appState.reloadAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(PiTaskTheme.inputBackground, in: Circle())
                        .overlay(Circle().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(L10n.t("刷新状态", "Refresh"))
            }

            // 2. 2×2 Interactive Live Status Tiles
            let statColumns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
            LazyVGrid(columns: statColumns, spacing: 6) {
                statTile(
                    key: "stat-running",
                    title: L10n.t("运行中流", "Running"),
                    value: "\(appState.runningTaskCount)",
                    icon: "play.circle.fill",
                    accent: appState.runningTaskCount > 0 ? PiTaskTheme.okColor : .secondary,
                    highlight: appState.runningTaskCount > 0
                ) {
                    openAndActivate("task-workspace")
                }

                statTile(
                    key: "stat-waiting",
                    title: L10n.t("等待确认", "Waiting"),
                    value: "\(appState.waitingInputCount)",
                    icon: "hand.raised.fill",
                    accent: appState.waitingInputCount > 0 ? PiTaskTheme.errorColor : .secondary,
                    highlight: appState.waitingInputCount > 0
                ) {
                    openAndActivate("task-workspace")
                }

                statTile(
                    key: "stat-inbox",
                    title: L10n.t("未读收件箱", "Unread Inbox"),
                    value: "\(appState.totalUnreadInboxCount)",
                    icon: "tray.full.fill",
                    accent: appState.totalUnreadInboxCount > 0 ? PiTaskTheme.warnColor : .secondary,
                    highlight: appState.totalUnreadInboxCount > 0
                ) {
                    openAndActivate("global-inbox")
                }

                statTile(
                    key: "stat-secrets",
                    title: L10n.t("临时凭据槽", "Secrets"),
                    value: "\(appState.allSecretSlots.count)",
                    icon: "lock.shield.fill",
                    accent: appState.allSecretSlots.isEmpty ? .secondary : PiTaskModuleAccent.secret.color,
                    highlight: !appState.allSecretSlots.isEmpty
                ) {
                    openAndActivate("ephemeral-secrets")
                }
            }

            // 3. Quick-Jump Active Tasks
            if !activeTasks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("进行中任务", "Active Tasks"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 2)

                    VStack(spacing: 3) {
                        ForEach(activeTasks.prefix(3)) { task in
                            let status = appState.streamStatusByTask[task.id] ?? .stopped
                            let unread = appState.allInboxItems.filter { $0.toTaskId == task.id && $0.state == .unread }.count
                            let isHovered = hoveredKey == "task-\(task.id)"
                            Button {
                                appState.selectedTaskId = task.id
                                openAndActivate("task-workspace")
                            } label: {
                                HStack(spacing: 7) {
                                    StreamStatusDot(status: status)
                                    Text(task.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if unread > 0 {
                                        PiTaskStatusBadge("\(unread)", tone: .warn)
                                    }
                                    Text(task.id)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isHovered ? PiTaskTheme.surfaceElevated : PiTaskTheme.inputBackground.opacity(0.65))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(isHovered ? PiTaskTheme.strongBorder : PiTaskTheme.subtleBorder, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveredKey = $0 ? "task-\(task.id)" : (hoveredKey == "task-\(task.id)" ? nil : hoveredKey) }
                        }
                    }
                }
            }

            // 4. 2-Column Module Launcher Grid
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("工作台窗口", "Workspaces"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)

                let navColumns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
                LazyVGrid(columns: navColumns, spacing: 6) {
                    launcherTile(
                        key: "nav-main",
                        title: L10n.t("任务工作台", "Tasks"),
                        icon: "rectangle.split.3x1",
                        accent: PiTaskModuleAccent.task.color
                    ) { openAndActivate("task-workspace") }

                    launcherTile(
                        key: "nav-inbox",
                        title: L10n.t("收件箱", "Inbox"),
                        icon: "tray.full",
                        accent: PiTaskTheme.warnColor,
                        badge: appState.totalUnreadInboxCount > 0 ? "\(appState.totalUnreadInboxCount)" : nil
                    ) { openAndActivate("global-inbox") }

                    launcherTile(
                        key: "nav-todos",
                        title: L10n.t("待办池", "Todos"),
                        icon: "checklist",
                        accent: PiTaskTheme.infoColor,
                        badge: appState.openTodosCount > 0 ? "\(appState.openTodosCount)" : nil
                    ) { openAndActivate("global-todos") }

                    launcherTile(
                        key: "nav-lists",
                        title: L10n.t("结构化清单", "Lists"),
                        icon: "tablecells",
                        accent: PiTaskModuleAccent.task.color,
                        badge: appState.activeListsCount > 0 ? "\(appState.activeListsCount)" : nil
                    ) { openAndActivate("global-lists") }

                    launcherTile(
                        key: "nav-code",
                        title: L10n.t("代码", "Code"),
                        icon: "chevron.left.forwardslash.chevron.right",
                        accent: PiTaskModuleAccent.code.color
                    ) { openAndActivate("code-workspace") }

                    launcherTile(
                        key: "nav-projects",
                        title: L10n.t("项目管理", "Projects"),
                        icon: "folder.badge.gearshape",
                        accent: PiTaskModuleAccent.project.color
                    ) { openAndActivate("project-manager") }

                    launcherTile(
                        key: "nav-scheduler",
                        title: L10n.t("定时", "Scheduled"),
                        icon: "clock.arrow.2.circlepath",
                        accent: PiTaskModuleAccent.scheduler.color
                    ) { openAndActivate("scheduler") }

                    launcherTile(
                        key: "nav-secrets",
                        title: L10n.t("凭据槽", "Secrets"),
                        icon: "lock.shield",
                        accent: PiTaskModuleAccent.secret.color,
                        badge: appState.allSecretSlots.isEmpty ? nil : "\(appState.allSecretSlots.count)"
                    ) { openAndActivate("ephemeral-secrets") }
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            // 5. Footer Actions (Settings + Quit)
            HStack(spacing: 8) {
                footerActionButton(
                    key: "footer-settings",
                    title: L10n.t("设置…", "Settings…"),
                    icon: "gearshape",
                    tint: .primary
                ) {
                    openAndActivate("settings")
                }

                Spacer()

                footerActionButton(
                    key: "footer-quit",
                    title: L10n.t("退出 PiTask", "Quit"),
                    icon: "power",
                    tint: PiTaskTheme.errorColor
                ) {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(12)
        .frame(width: 312)
        .background(PiTaskTheme.cardBackground)
    }

    private func openAndActivate(_ windowID: String) {
        openWindow(id: windowID)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func statTile(
        key: String,
        title: String,
        value: String,
        icon: String,
        accent: Color,
        highlight: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredKey == key
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(highlight ? accent : .primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? PiTaskTheme.surfaceElevated : (highlight ? accent.opacity(0.09) : PiTaskTheme.inputBackground.opacity(0.7)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isHovered ? accent.opacity(0.45) : (highlight ? accent.opacity(0.28) : PiTaskTheme.subtleBorder), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredKey = $0 ? key : (hoveredKey == key ? nil : hoveredKey) }
    }

    private func launcherTile(
        key: String,
        title: String,
        icon: String,
        accent: Color,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredKey == key
        return Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 22, height: 22)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(accent.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? PiTaskTheme.surfaceElevated : PiTaskTheme.inputBackground.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isHovered ? PiTaskTheme.strongBorder : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredKey = $0 ? key : (hoveredKey == key ? nil : hoveredKey) }
    }

    private func footerActionButton(
        key: String,
        title: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredKey == key
        return Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(isHovered ? tint : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? PiTaskTheme.surfaceElevated : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredKey = $0 ? key : (hoveredKey == key ? nil : hoveredKey) }
    }
}
