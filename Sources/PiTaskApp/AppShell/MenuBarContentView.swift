import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct MenuBarContentView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("PiTask")
                    .font(.headline)
                Spacer()
                Text("v0.1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Label(L10n.t("运行中任务流：\(appState.runningTaskCount)", "Running Streams: \(appState.runningTaskCount)"), systemImage: "play.circle.fill")
                    .foregroundStyle(appState.runningTaskCount > 0 ? Color.green : Color.secondary)
                Label(L10n.t("等待人工确认：\(appState.waitingInputCount)", "Waiting Input: \(appState.waitingInputCount)"), systemImage: "hand.raised.fill")
                    .foregroundStyle(appState.waitingInputCount > 0 ? Color.red : Color.secondary)
                Label(L10n.t("未读收件箱：\(appState.totalUnreadInboxCount)", "Unread Inbox: \(appState.totalUnreadInboxCount)"), systemImage: "tray.full.fill")
                    .foregroundStyle(appState.totalUnreadInboxCount > 0 ? Color.orange : Color.secondary)
                Label(L10n.t("生效中临时凭据槽：\(appState.allSecretSlots.count)", "Active Secret Slots: \(appState.allSecretSlots.count)"), systemImage: "lock.shield.fill")
                    .foregroundStyle(appState.allSecretSlots.isEmpty ? Color.secondary : Color.blue)
            }
            .font(.subheadline)

            Divider()

            Button {
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开任务主工作台", "Open Task Workspace"), systemImage: "rectangle.split.3x1")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "global-inbox")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开收件箱", "Open Inbox"), systemImage: "tray.full")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "global-todos")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开待办池", "Open Todos"), systemImage: "checklist")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "global-lists")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开结构化清单", "Open Structured Lists"), systemImage: "tablecells")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "code-workspace")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开代码", "Open Code"), systemImage: "chevron.left.forwardslash.chevron.right")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "project-manager")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开项目管理", "Open Projects"), systemImage: "folder.badge.gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "scheduler")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开定时", "Open Scheduled"), systemImage: "clock.arrow.2.circlepath")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "ephemeral-secrets")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开临时环境变量", "Open Ephemeral Secrets"), systemImage: "key.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(L10n.t("打开设置…", "Open Settings…"), systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Divider()

            Button(L10n.t("退出 PiTask", "Quit PiTask")) {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 240)
    }
}
