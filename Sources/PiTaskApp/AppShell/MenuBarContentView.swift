import PiTaskCore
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
                Label("Running Streams: \(appState.runningTaskCount)", systemImage: "play.circle.fill")
                    .foregroundStyle(appState.runningTaskCount > 0 ? .green : .secondary)
                Label("Waiting Input: \(appState.waitingInputCount)", systemImage: "hand.raised.fill")
                    .foregroundStyle(appState.waitingInputCount > 0 ? .red : .secondary)
                Label("Unread Inbox: \(appState.totalUnreadInboxCount)", systemImage: "tray.full.fill")
                    .foregroundStyle(appState.totalUnreadInboxCount > 0 ? .orange : .secondary)
                Label("Active Secret Slots: \(appState.allSecretSlots.count)", systemImage: "lock.shield.fill")
                    .foregroundStyle(appState.allSecretSlots.isEmpty ? Color.secondary : Color.blue)
            }
            .font(.subheadline)

            Divider()

            Button {
                openWindow(id: "task-workspace")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Task Workspace", systemImage: "rectangle.split.3x1")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "code-workspace")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Code Workspace", systemImage: "chevron.left.forwardslash.chevron.right")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "project-manager")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Projects", systemImage: "folder.badge.gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "scheduler")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Scheduler", systemImage: "clock.arrow.2.circlepath")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Button {
                openWindow(id: "ephemeral-secrets")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Ephemeral Secrets", systemImage: "key.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Divider()

            Button("Quit PiTask") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 240)
    }
}
