import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

@main
struct PiTaskApp: App {
    @State private var appState = PiTaskAppState()

    var body: some Scene {
        WindowGroup("PiTask", id: "task-workspace") {
            TaskWorkspaceWindowView(appState: appState)
        }
        .defaultSize(width: 1360, height: 860)

        WindowGroup("Code Workspace", id: "code-workspace") {
            CodeWorkspaceWindowView(appState: appState)
        }
        .defaultSize(width: 1280, height: 820)

        Window("Ephemeral Secrets", id: "ephemeral-secrets") {
            EphemeralSecretWindowView(appState: appState)
        }
        .defaultSize(width: 780, height: 540)

        Window("Projects", id: "project-manager") {
            ProjectManagerWindowView(appState: appState)
        }
        .defaultSize(width: 820, height: 580)

        Window("Scheduler", id: "scheduler") {
            SchedulerWindowView(appState: appState)
        }
        .defaultSize(width: 860, height: 560)

        MenuBarExtra {
            MenuBarContentView(appState: appState)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.waitingInputCount > 0 ? "exclamationmark.bubble.fill" : "bolt.circle.fill")
                if appState.runningTaskCount > 0 {
                    Text("\(appState.runningTaskCount)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
